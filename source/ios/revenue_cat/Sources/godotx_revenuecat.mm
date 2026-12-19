#import "godotx_revenuecat.h"
#import "godotx_revenuecat_ads_bridge.h"
#import "godotx_revenuecat_paywall_delegate.h"
#import <Foundation/Foundation.h>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>

@import RevenueCat;
@import RevenueCatUI;

GodotxRevenueCat *GodotxRevenueCat::instance = nullptr;

static void godotx_revenuecat_add_primary_entitlement_fields(Dictionary &d, RCCustomerInfo *info, NSString *product_id);

static Dictionary godotx_customer_info_dict(RCCustomerInfo *info) {
    Dictionary d;
    d["active_entitlements"] = info ? (int)info.entitlements.active.count : 0;
    PackedStringArray ids;
    if (info) {
        for (NSString *key in info.entitlements.active.allKeys) {
            ids.push_back(String::utf8(key.UTF8String));
        }
    }
    d["active_ids"] = ids;
    if (info) {
        godotx_revenuecat_add_primary_entitlement_fields(d, info, nil);
    }
    return d;
}

static void godotx_revenuecat_emit_signal(const char *signal, const Variant &arg) {
    GodotxRevenueCat *plugin = GodotxRevenueCat::get_singleton();
    if (plugin) {
        plugin->emit_signal(StringName(signal), arg);
    }
}

static void godotx_revenuecat_emit_signal(const char *signal, const Variant &arg1, const Variant &arg2) {
    GodotxRevenueCat *plugin = GodotxRevenueCat::get_singleton();
    if (plugin) {
        plugin->emit_signal(StringName(signal), arg1, arg2);
    }
}

static void godotx_revenuecat_emit_signal(const char *signal, const Variant &arg1, const Variant &arg2, const Variant &arg3) {
    GodotxRevenueCat *plugin = GodotxRevenueCat::get_singleton();
    if (plugin) {
        plugin->emit_signal(StringName(signal), arg1, arg2, arg3);
    }
}

static String godotx_revenuecat_verification_string(RCVerificationResult verification) {
    switch (verification) {
        case RCVerificationResultVerified:
            return "verified";
        case RCVerificationResultVerifiedOnDevice:
            return "verified_on_device";
        case RCVerificationResultFailed:
            return "failed";
        case RCVerificationResultNotRequested:
        default:
            return "not_requested";
    }
}

static bool godotx_revenuecat_entitlement_is_verified(RCVerificationResult verification) {
    return verification == RCVerificationResultVerified || verification == RCVerificationResultVerifiedOnDevice;
}

static bool godotx_revenuecat_active_for_verification(RCEntitlementInfo *ent) {
    if (!ent.isActive) return false;
    return ent.verification != RCVerificationResultVerifiedOnDevice ||
           !ent.expirationDate || ent.expirationDate.timeIntervalSinceNow > 0;
}

static void godotx_revenuecat_add_primary_entitlement_fields(Dictionary &d, RCCustomerInfo *info, NSString *product_id) {
    if (!info) {
        return;
    }
    NSDictionary<NSString *, RCEntitlementInfo *> *entitlements = info.entitlements.all;
    if (entitlements.count == 0) {
        return;
    }

    NSArray<NSString *> *keys = [entitlements.allKeys sortedArrayUsingSelector:@selector(compare:)];
    RCEntitlementInfo *chosen = nil;
    if (product_id && product_id.length > 0) {
        for (NSString *key in keys) {
            RCEntitlementInfo *ent = entitlements[key];
            if (ent.productIdentifier && [ent.productIdentifier isEqualToString:product_id]) {
                chosen = ent;
                break;
            }
        }
    }
    if (!chosen) {
        for (NSString *key in keys) {
            RCEntitlementInfo *ent = entitlements[key];
            if (ent.isActive) {
                chosen = ent;
                break;
            }
        }
    }
    if (!chosen) {
        chosen = entitlements[keys.firstObject];
    }
    if (!chosen) {
        return;
    }

    d["entitlement_id"] = chosen.identifier ? String::utf8(chosen.identifier.UTF8String) : "";
    d["active"] = godotx_revenuecat_active_for_verification(chosen);
    d["verification"] = godotx_revenuecat_verification_string(chosen.verification);
}

static void godotx_revenuecat_emit_verified_entitlements(RCCustomerInfo *info) {
    if (!info) {
        return;
    }
    NSDictionary<NSString *, RCEntitlementInfo *> *entitlements = info.entitlements.all;
    NSArray<NSString *> *keys = [entitlements.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in keys) {
        RCEntitlementInfo *ent = entitlements[key];
        if (!ent) {
            continue;
        }
        godotx_revenuecat_emit_signal(
            "verified_entitlement",
            String::utf8(key.UTF8String),
            godotx_revenuecat_active_for_verification(ent),
            godotx_revenuecat_verification_string(ent.verification)
        );
    }
}

@interface GodotxRevenueCatDelegate : NSObject <RCPurchasesDelegate>
@end

@implementation GodotxRevenueCatDelegate

static GodotxRevenueCatDelegate *s_delegate = nullptr;
static GodotxRevenueCatPaywallDelegate *pw_delegate = nullptr;
static RCCustomerInfo *currentCustomerInfo = nullptr;

static NSString *currentCustomerUserID = nil;

static RCCustomerInfo *customer_info_for_user(NSString *userID) {
    return [currentCustomerUserID isEqualToString:userID] ? currentCustomerInfo : nil;
}

static void remember_customer_info(RCCustomerInfo *info, NSString *userID) {
    currentCustomerUserID = userID;
    currentCustomerInfo = info;
}

// A refresh can also reach the SDK delegate before its completion. Reject older
// snapshots on both paths and prefer an intervening update when timestamps tie.
static RCCustomerInfo *apply_customer_refresh(RCCustomerInfo *info, NSString *userID, RCCustomerInfo *atStart) {
    RCCustomerInfo *latest = customer_info_for_user(userID);
    if (latest) {
        NSComparisonResult order = [info.requestDate compare:latest.requestDate];
        // Offline results use the device clock. A subsequent live server response
        // must be able to supersede them even if the device clock runs ahead.
        bool replacingOffline = latest.entitlements.verification == RCVerificationResultVerifiedOnDevice &&
                                info.entitlements.verification != RCVerificationResultVerifiedOnDevice;
        if (latest != atStart && order != NSOrderedDescending) return latest;
        if (!replacingOffline && order == NSOrderedAscending) return latest;
    }
    remember_customer_info(info, userID);
    return info;
}

- (void)purchases:(RCPurchases *)purchases receivedUpdatedCustomerInfo:(RCCustomerInfo *)info {
    NSString *userID = purchases.appUserID;
    if (purchases != RCPurchases.sharedPurchases ||
        apply_customer_refresh(info, userID, customer_info_for_user(userID)) != info) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (info != customer_info_for_user(purchases.appUserID)) return;
        godotx_revenuecat_emit_signal("customer_info_changed", godotx_customer_info_dict(info));
        godotx_revenuecat_emit_verified_entitlements(info);
    });
}

@end

GodotxRevenueCat *GodotxRevenueCat::get_singleton() {
    return instance;
}

static void godotx_revenuecat_emit_ad_tracking_error(const char *method, const char *field, const char *error) {
    Dictionary out;
    out["method"] = method;
    out["field"] = field;
    out["error"] = error;

    GodotxRevenueCat *plugin = GodotxRevenueCat::get_singleton();
    if (plugin) {
        plugin->emit_signal("ad_tracking_error", out);
    }
}

static NSString *godotx_revenuecat_nsstring(const String &value) {
    return @(value.utf8().get_data());
}

static bool godotx_revenuecat_optional_string(Dictionary data, const char *method, const char *key, NSString * __strong *out) {
    *out = nil;
    if (!data.has(key)) {
        return true;
    }

    Variant value = data[key];
    if (value.get_type() == Variant::NIL) {
        return true;
    }
    if (value.get_type() != Variant::STRING) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "invalid_type");
        return false;
    }

    String str = value;
    str = str.strip_edges();
    if (str.is_empty()) {
        return true;
    }

    *out = godotx_revenuecat_nsstring(str);
    return true;
}

static bool godotx_revenuecat_required_string(Dictionary data, const char *method, const char *key, NSString * __strong *out) {
    *out = nil;
    if (!data.has(key)) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "required");
        return false;
    }

    Variant value = data[key];
    if (value.get_type() == Variant::NIL) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "required");
        return false;
    }
    if (value.get_type() != Variant::STRING) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "invalid_type");
        return false;
    }

    String str = value;
    str = str.strip_edges();
    if (str.is_empty()) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "required");
        return false;
    }

    *out = godotx_revenuecat_nsstring(str);
    return true;
}

static bool godotx_revenuecat_parse_int64(Variant value, int64_t *out) {
    if (value.get_type() == Variant::INT) {
        *out = (int64_t)value;
        return true;
    }
    if (value.get_type() == Variant::FLOAT) {
        double number = (double)value;
        if (!std::isfinite(number) || std::trunc(number) != number) {
            return false;
        }
        if (number < -9223372036854775808.0 || number >= 9223372036854775808.0) {
            return false;
        }
        *out = (int64_t)number;
        return true;
    }
    if (value.get_type() == Variant::STRING) {
        String str = value;
        str = str.strip_edges();
        if (str.is_empty()) {
            return false;
        }
        CharString utf8 = str.utf8();
        const char *start = utf8.get_data();
        char *end = nullptr;
        errno = 0;
        long long parsed = std::strtoll(start, &end, 10);
        if (errno == ERANGE || end == start || *end != '\0') {
            return false;
        }
        *out = (int64_t)parsed;
        return true;
    }
    return false;
}

static bool godotx_revenuecat_required_int64(Dictionary data, const char *method, const char *key, int64_t *out) {
    if (!data.has(key) || data[key].get_type() == Variant::NIL) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "required_number");
        return false;
    }

    Variant value = data[key];
    if (!godotx_revenuecat_parse_int64(value, out)) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "invalid_number");
        return false;
    }
    return true;
}

static bool godotx_revenuecat_optional_int(Dictionary data, const char *method, const char *key, NSNumber * __strong *out) {
    *out = nil;
    if (!data.has(key)) {
        return true;
    }

    Variant value = data[key];
    if (value.get_type() == Variant::NIL) {
        return true;
    }

    int64_t parsed = 0;
    if (!godotx_revenuecat_parse_int64(value, &parsed) ||
            parsed < std::numeric_limits<int32_t>::min() ||
            parsed > std::numeric_limits<int32_t>::max()) {
        godotx_revenuecat_emit_ad_tracking_error(method, key, "invalid_number");
        return false;
    }

    *out = @((int32_t)parsed);
    return true;
}

struct GodotxRevenueCatAdData {
    NSString *networkName;
    NSString *mediatorName;
    NSString *adFormat;
    NSString *placement;
    NSString *adUnitId;
    NSString *impressionId;
};

static bool godotx_revenuecat_common_ad_data(Dictionary data, const char *method, bool require_impression_id, GodotxRevenueCatAdData *out) {
    out->networkName = nil;
    out->mediatorName = nil;
    out->adFormat = nil;
    out->placement = nil;
    out->adUnitId = nil;
    out->impressionId = nil;

    if (!godotx_revenuecat_required_string(data, method, "mediator_name", &out->mediatorName)) {
        return false;
    }
    if (!godotx_revenuecat_required_string(data, method, "ad_format", &out->adFormat)) {
        return false;
    }
    if (!godotx_revenuecat_required_string(data, method, "ad_unit_id", &out->adUnitId)) {
        return false;
    }
    if (require_impression_id) {
        if (!godotx_revenuecat_required_string(data, method, "impression_id", &out->impressionId)) {
            return false;
        }
    } else if (!godotx_revenuecat_optional_string(data, method, "impression_id", &out->impressionId)) {
        return false;
    }
    if (!godotx_revenuecat_optional_string(data, method, "network_name", &out->networkName)) {
        return false;
    }
    if (!godotx_revenuecat_optional_string(data, method, "placement", &out->placement)) {
        return false;
    }
    return true;
}

GodotxRevenueCat::GodotxRevenueCat() {
    if (instance != nullptr) {
        ERR_FAIL_MSG("Instance already exists");
    }
    instance = this;
    currentCustomerInfo = nullptr;
    currentCustomerUserID = nil;
}

GodotxRevenueCat::~GodotxRevenueCat() {
    if (instance == this) {
        instance = nullptr;
    }
    
    currentCustomerInfo = nullptr;
    currentCustomerUserID = nil;
}

void GodotxRevenueCat::_bind_methods() {
    ADD_SIGNAL(MethodInfo("customer_info_changed", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("customer_info", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("purchase_result", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("offerings", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("products", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("login_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("logout_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("subscriber", PropertyInfo(Variant::BOOL, "value")));
    ADD_SIGNAL(MethodInfo("entitlement", PropertyInfo(Variant::STRING, "id"), PropertyInfo(Variant::BOOL, "active")));
    ADD_SIGNAL(MethodInfo("verified_entitlement", PropertyInfo(Variant::STRING, "entitlement_id"), PropertyInfo(Variant::BOOL, "active"), PropertyInfo(Variant::STRING, "verification")));
    ADD_SIGNAL(MethodInfo("paywall_result", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("restore_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("manage_subscriptions_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("ad_tracking_error", PropertyInfo(Variant::DICTIONARY, "data")));

    ClassDB::bind_method(D_METHOD("initialize", "api_key", "user_id", "debug"), &GodotxRevenueCat::initialize);
    ClassDB::bind_method(D_METHOD("get_customer_info"), &GodotxRevenueCat::get_customer_info);
    ClassDB::bind_method(D_METHOD("purchase", "product_id"), &GodotxRevenueCat::purchase);
    ClassDB::bind_method(D_METHOD("purchase_package", "offering_id", "package_id"), &GodotxRevenueCat::purchase_package);
    ClassDB::bind_method(D_METHOD("fetch_offerings"), &GodotxRevenueCat::fetch_offerings);
    ClassDB::bind_method(D_METHOD("fetch_products", "ids"), &GodotxRevenueCat::fetch_products);
    ClassDB::bind_method(D_METHOD("login", "user_id"), &GodotxRevenueCat::login);
    ClassDB::bind_method(D_METHOD("logout"), &GodotxRevenueCat::logout);
    ClassDB::bind_method(D_METHOD("is_subscriber"), &GodotxRevenueCat::is_subscriber);
    ClassDB::bind_method(D_METHOD("has_entitlement", "entitlement_id"), &GodotxRevenueCat::has_entitlement);
    ClassDB::bind_method(D_METHOD("has_verified_entitlement", "entitlement_id"), &GodotxRevenueCat::has_verified_entitlement);
    ClassDB::bind_method(D_METHOD("check_verified_entitlement", "entitlement_id"), &GodotxRevenueCat::check_verified_entitlement);
    ClassDB::bind_method(D_METHOD("present_paywall", "offering_id"), &GodotxRevenueCat::present_paywall);
    ClassDB::bind_method(D_METHOD("check_entitlement", "entitlement_id"), &GodotxRevenueCat::check_entitlement);
    ClassDB::bind_method(D_METHOD("restore_purchases"), &GodotxRevenueCat::restore_purchases);
    ClassDB::bind_method(D_METHOD("show_manage_subscriptions"), &GodotxRevenueCat::show_manage_subscriptions);
    ClassDB::bind_method(D_METHOD("set_attributes", "attributes"), &GodotxRevenueCat::set_attributes);
    ClassDB::bind_method(D_METHOD("track_ad_loaded", "data"), &GodotxRevenueCat::track_ad_loaded);
    ClassDB::bind_method(D_METHOD("track_ad_displayed", "data"), &GodotxRevenueCat::track_ad_displayed);
    ClassDB::bind_method(D_METHOD("track_ad_opened", "data"), &GodotxRevenueCat::track_ad_opened);
    ClassDB::bind_method(D_METHOD("track_ad_revenue", "data"), &GodotxRevenueCat::track_ad_revenue);
    ClassDB::bind_method(D_METHOD("track_ad_failed_to_load", "data"), &GodotxRevenueCat::track_ad_failed_to_load);
}

void GodotxRevenueCat::initialize(String api_key, String user_id, bool debug) {
    if (debug) {
        RCPurchases.logLevel = RCLogLevelDebug;
    } else {
        RCPurchases.logLevel = RCLogLevelError;
    }
    
    NSString *api = @(api_key.utf8().get_data());
    NSString *uid = user_id.is_empty() ? nil : @(user_id.utf8().get_data());
    
    // Reset before attaching the delegate: RCPurchases delivers its cached CustomerInfo to a new delegate synchronously, so clearing afterwards would discard it.
    currentCustomerInfo = nullptr;
    currentCustomerUserID = nil;
    
    RCConfigurationBuilder *builder = [[RCConfigurationBuilder alloc] initWithAPIKey:api];
    builder = [builder withAppUserID:uid];
    builder = [builder withEntitlementVerificationMode:RCEntitlementVerificationModeInformational];
    builder = [builder withDeviceIdentifierCollectionMode:RCDeviceIdentifierCollectionMode.manualOnly];
    [RCPurchases configureWithConfigurationBuilder:builder];
    
    if (!s_delegate) {
        s_delegate = [GodotxRevenueCatDelegate new];
    }
    
    [RCPurchases sharedPurchases].delegate = s_delegate;
}

void GodotxRevenueCat::get_customer_info() {
    RCPurchases *purchases = RCPurchases.sharedPurchases;
    NSString *userID = purchases.appUserID;
    RCCustomerInfo *atStart = customer_info_for_user(userID);
    [purchases getCustomerInfoWithCompletion:^(RCCustomerInfo *response, NSError *error) {
        if (purchases != RCPurchases.sharedPurchases || ![userID isEqualToString:purchases.appUserID]) return;
        RCCustomerInfo *info = response ? apply_customer_refresh(response, userID, atStart) : nil;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";

        dispatch_async(dispatch_get_main_queue(), ^{
            if (purchases != RCPurchases.sharedPurchases || ![userID isEqualToString:purchases.appUserID]) return;
            RCCustomerInfo *latest = info ? customer_info_for_user(userID) : nil;
            Dictionary d = godotx_customer_info_dict(latest);
            if (error) d["error"] = err;
            godotx_revenuecat_emit_signal("customer_info", d);
            if (!error && latest) {
                godotx_revenuecat_emit_verified_entitlements(latest);
            }
        });
    }];
}

void GodotxRevenueCat::purchase(String pid) {
    NSString *productId = @(pid.utf8().get_data());
    
    [[RCPurchases sharedPurchases] getProductsWithIdentifiers:@[productId] completion:^(NSArray<RCStoreProduct *> *products) {
        if (products.count == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary d;
                d["cancelled"] = false;
                d["active_entitlements"] = 0;
                d["error"] = "not_found";
                d["product_id"] = pid;
                d["transaction_id"] = "";
                godotx_revenuecat_emit_signal("purchase_result", d);
            });
            return;
        }
        
        RCStoreProduct *p = products.firstObject;
        
        [[RCPurchases sharedPurchases] purchaseProduct:p withCompletion:^(RCStoreTransaction *tx, RCCustomerInfo *info, NSError *error, BOOL cancelled) {
            if (info) remember_customer_info(info, RCPurchases.sharedPurchases.appUserID);
            int count = info ? (int)info.entitlements.active.count : 0;
            String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
            String tid = tx && tx.transactionIdentifier ? String::utf8(tx.transactionIdentifier.UTF8String) : "";
            bool success = error == nil && !cancelled;
            
            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary d;
                d["cancelled"] = cancelled;
                d["active_entitlements"] = count;
                d["error"] = error ? err : "";
                d["product_id"] = pid;
                d["transaction_id"] = tid;
                if (success && info) {
                    godotx_revenuecat_add_primary_entitlement_fields(d, info, productId);
                }
                godotx_revenuecat_emit_signal("purchase_result", d);
                if (success && info) {
                    godotx_revenuecat_emit_verified_entitlements(info);
                }
            });
        }];
    }];
}

// Matches PackageType.name on Android (the Kotlin enum constant name), so package_type is
// the same string on both platforms. Not RCPackage.stringFrom:, which yields "$rc_monthly".
static String godotx_revenuecat_package_type_name(RCPackageType type) {
    switch (type) {
        case RCPackageTypeCustom: return "CUSTOM";
        case RCPackageTypeLifetime: return "LIFETIME";
        case RCPackageTypeAnnual: return "ANNUAL";
        case RCPackageTypeSixMonth: return "SIX_MONTH";
        case RCPackageTypeThreeMonth: return "THREE_MONTH";
        case RCPackageTypeTwoMonth: return "TWO_MONTH";
        case RCPackageTypeMonthly: return "MONTHLY";
        case RCPackageTypeWeekly: return "WEEKLY";
        default: return "UNKNOWN";
    }
}

static Dictionary godotx_revenuecat_product_dict(RCStoreProduct *p) {
    Dictionary o;
    o["id"] = p.productIdentifier ? String::utf8(p.productIdentifier.UTF8String) : "";
    o["title"] = p.localizedTitle ? String::utf8(p.localizedTitle.UTF8String) : "";
    o["description"] = p.localizedDescription ? String::utf8(p.localizedDescription.UTF8String) : "";
    o["price"] = p.localizedPriceString ? String::utf8(p.localizedPriceString.UTF8String) : "";
    o["amount"] = (double)p.price.doubleValue;
    o["currency"] = p.currencyCode ? String::utf8(p.currencyCode.UTF8String) : "";
    return o;
}

static Array godotx_revenuecat_packages_array(NSArray<RCPackage *> *packages) {
    Array arr;
    for (RCPackage *pkg in packages) {
        Dictionary d;
        d["identifier"] = pkg.identifier ? String::utf8(pkg.identifier.UTF8String) : "";
        d["package_type"] = godotx_revenuecat_package_type_name(pkg.packageType);
        d["product"] = godotx_revenuecat_product_dict(pkg.storeProduct);
        arr.append(d);
    }
    return arr;
}

void GodotxRevenueCat::fetch_offerings() {
    [[RCPurchases sharedPurchases] getOfferingsWithCompletion:^(RCOfferings *offers, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["error"] = error ? String::utf8(error.localizedDescription.UTF8String) : "";
            d["identifier"] = "";
            d["packages"] = Array();
            d["offerings"] = Array();

            if (!error && offers) {
                Array all;
                for (NSString *key in offers.all) {
                    RCOffering *off = offers.all[key];
                    Dictionary o;
                    o["identifier"] = off.identifier ? String::utf8(off.identifier.UTF8String) : "";
                    o["packages"] = godotx_revenuecat_packages_array(off.availablePackages);
                    all.append(o);
                }
                d["offerings"] = all;

                if (offers.current) {
                    d["identifier"] = String::utf8(offers.current.identifier.UTF8String);
                    d["packages"] = godotx_revenuecat_packages_array(offers.current.availablePackages);
                }
            }

            godotx_revenuecat_emit_signal("offerings", d);
        });
    }];
}

void GodotxRevenueCat::fetch_products(Array ids) {
    NSMutableArray *native = [NSMutableArray array];
    for (int i = 0; i < ids.size(); i++) {
        String s = ids[i];
        [native addObject:@(s.utf8().get_data())];
    }
    
    [[RCPurchases sharedPurchases] getProductsWithIdentifiers:native completion:^(NSArray<RCStoreProduct *> *products) {
        dispatch_async(dispatch_get_main_queue(), ^{
            Array arr;
            for (RCStoreProduct *p in products) {
                Dictionary o;
                o["id"] = p.productIdentifier ? String::utf8(p.productIdentifier.UTF8String) : "";
                o["title"] = p.localizedTitle ? String::utf8(p.localizedTitle.UTF8String) : "";
                o["description"] = p.localizedDescription ? String::utf8(p.localizedDescription.UTF8String) : "";
                o["price"] = p.localizedPriceString ? String::utf8(p.localizedPriceString.UTF8String) : "";
                o["amount"] = (double)p.price.doubleValue;
                arr.append(o);
            }
            
            Dictionary result;
            result["products"] = arr;
            result["error"] = "";
            godotx_revenuecat_emit_signal("products", result);
        });
    }];
}

void GodotxRevenueCat::track_ad_loaded(Dictionary data) {
    GodotxRevenueCatAdData adData;
    if (!godotx_revenuecat_common_ad_data(data, "track_ad_loaded", true, &adData)) {
        return;
    }

    [GodotxRevenueCatAdsBridge trackAdLoadedWithNetworkName:adData.networkName
                                               mediatorName:adData.mediatorName
                                                   adFormat:adData.adFormat
                                                  placement:adData.placement
                                                   adUnitId:adData.adUnitId
                                               impressionId:adData.impressionId];
}

void GodotxRevenueCat::track_ad_displayed(Dictionary data) {
    GodotxRevenueCatAdData adData;
    if (!godotx_revenuecat_common_ad_data(data, "track_ad_displayed", true, &adData)) {
        return;
    }

    [GodotxRevenueCatAdsBridge trackAdDisplayedWithNetworkName:adData.networkName
                                                  mediatorName:adData.mediatorName
                                                      adFormat:adData.adFormat
                                                     placement:adData.placement
                                                      adUnitId:adData.adUnitId
                                                  impressionId:adData.impressionId];
}

void GodotxRevenueCat::track_ad_opened(Dictionary data) {
    GodotxRevenueCatAdData adData;
    if (!godotx_revenuecat_common_ad_data(data, "track_ad_opened", true, &adData)) {
        return;
    }

    [GodotxRevenueCatAdsBridge trackAdOpenedWithNetworkName:adData.networkName
                                               mediatorName:adData.mediatorName
                                                   adFormat:adData.adFormat
                                                  placement:adData.placement
                                                   adUnitId:adData.adUnitId
                                               impressionId:adData.impressionId];
}

void GodotxRevenueCat::track_ad_revenue(Dictionary data) {
    GodotxRevenueCatAdData adData;
    if (!godotx_revenuecat_common_ad_data(data, "track_ad_revenue", true, &adData)) {
        return;
    }

    int64_t revenue_micros = 0;
    if (!godotx_revenuecat_required_int64(data, "track_ad_revenue", "revenue_micros", &revenue_micros)) {
        return;
    }

    NSString *currency = nil;
    if (!godotx_revenuecat_required_string(data, "track_ad_revenue", "currency", &currency)) {
        return;
    }

    NSString *precision = nil;
    if (!godotx_revenuecat_optional_string(data, "track_ad_revenue", "precision", &precision)) {
        return;
    }
    if (!precision) {
        precision = @"unknown";
    }

    [GodotxRevenueCatAdsBridge trackAdRevenueWithNetworkName:adData.networkName
                                                mediatorName:adData.mediatorName
                                                    adFormat:adData.adFormat
                                                   placement:adData.placement
                                                    adUnitId:adData.adUnitId
                                                impressionId:adData.impressionId
                                               revenueMicros:revenue_micros
                                                    currency:currency
                                                   precision:precision];
}

void GodotxRevenueCat::track_ad_failed_to_load(Dictionary data) {
    GodotxRevenueCatAdData adData;
    if (!godotx_revenuecat_common_ad_data(data, "track_ad_failed_to_load", false, &adData)) {
        return;
    }

    NSNumber *mediator_error_code = nil;
    if (!godotx_revenuecat_optional_int(data, "track_ad_failed_to_load", "mediator_error_code", &mediator_error_code)) {
        return;
    }

    [GodotxRevenueCatAdsBridge trackAdFailedToLoadWithMediatorName:adData.mediatorName
                                                         adFormat:adData.adFormat
                                                        placement:adData.placement
                                                         adUnitId:adData.adUnitId
                                                mediatorErrorCode:mediator_error_code];
}

void GodotxRevenueCat::login(String user_id) {
    NSString *uid = @(user_id.utf8().get_data());
    
    [[RCPurchases sharedPurchases] logIn:uid completion:^(RCCustomerInfo *info, BOOL created, NSError *error) {
        if (info) remember_customer_info(info, RCPurchases.sharedPurchases.appUserID);
        int count = info ? (int)info.entitlements.active.count : 0;
        bool success = error == nil;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            d["created"] = created;
            if (error) d["error"] = err;
            d["active_entitlements"] = count;
            godotx_revenuecat_emit_signal("login_finished", d);
            if (success && info) {
                godotx_revenuecat_emit_verified_entitlements(info);
            }
        });
    }];
}

void GodotxRevenueCat::logout() {
    [[RCPurchases sharedPurchases] logOutWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        if (info) remember_customer_info(info, RCPurchases.sharedPurchases.appUserID);
        int count = info ? (int)info.entitlements.active.count : 0;
        bool success = error == nil;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            if (error) d["error"] = err;
            d["active_entitlements"] = count;
            godotx_revenuecat_emit_signal("logout_finished", d);
            if (success && info) {
                godotx_revenuecat_emit_verified_entitlements(info);
            }
        });
    }];
}

void GodotxRevenueCat::is_subscriber() {
    bool active = currentCustomerInfo && ((RCCustomerInfo *)currentCustomerInfo).entitlements.active.count > 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        godotx_revenuecat_emit_signal("subscriber", active);
    });
}

void GodotxRevenueCat::check_entitlement(String entitlement_id) {
    NSString *eid = @(entitlement_id.utf8().get_data());
    
    RCPurchases *purchases = RCPurchases.sharedPurchases;
    NSString *userID = purchases.appUserID;
    RCCustomerInfo *atStart = customer_info_for_user(userID);
    [purchases getCustomerInfoWithCompletion:^(RCCustomerInfo *response, NSError *error) {
        if (purchases != RCPurchases.sharedPurchases || ![userID isEqualToString:purchases.appUserID]) return;
        RCCustomerInfo *info = response ? apply_customer_refresh(response, userID, atStart) : nil;
        bool active = false;
        
        if (info) {
            RCEntitlementInfo *e = info.entitlements[eid];
            if (e && e.isActive) active = true;
        }
        
        dispatch_async(dispatch_get_main_queue(), ^{
            godotx_revenuecat_emit_signal("entitlement", entitlement_id, active);
        });
    }];
}

bool GodotxRevenueCat::has_entitlement(String entitlement_id) {
    if (!currentCustomerInfo) return false;
    
    NSString *eid = @(entitlement_id.utf8().get_data());
    RCEntitlementInfo *ent = ((RCCustomerInfo*)currentCustomerInfo).entitlements[eid];
    return ent && ent.isActive;
}

void GodotxRevenueCat::check_verified_entitlement(String entitlement_id) {
    if (![RCPurchases isConfigured]) {
        godotx_revenuecat_emit_signal("verified_entitlement", entitlement_id, false, String("not_requested"));
        return;
    }

    NSString *eid = @(entitlement_id.utf8().get_data());
    RCPurchases *purchases = RCPurchases.sharedPurchases;
    NSString *userID = purchases.appUserID;
    RCCustomerInfo *atStart = customer_info_for_user(userID);
    [purchases getCustomerInfoWithFetchPolicy:RCCacheFetchPolicyFetchCurrent completion:^(RCCustomerInfo *info, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // A response for a previous account must not change the current user's access.
            if (purchases != RCPurchases.sharedPurchases || ![userID isEqualToString:purchases.appUserID]) return;

            RCCustomerInfo *latest = customer_info_for_user(userID);
            RCCustomerInfo *result = nil;
            if (!error && info) {
                result = apply_customer_refresh(info, userID, atStart);
            } else if (latest != atStart) {
                result = latest;
            } else if ([error.domain isEqualToString:RCPurchasesErrorCodeDomain] &&
                       (error.code == RCNetworkError || error.code == RCOfflineConnectionError || error.code == RCAPIEndpointBlocked)) {
                RCCustomerInfo *cached = purchases.cachedCustomerInfo;
                if (cached) {
                    result = latest && [cached.requestDate compare:latest.requestDate] != NSOrderedDescending
                        ? latest : apply_customer_refresh(cached, userID, atStart);
                } else if (latest.entitlements[eid].verification == RCVerificationResultVerifiedOnDevice) {
                    // RevenueCat deliberately does not persist on-device results.
                    result = latest;
                }
            }
            RCEntitlementInfo *ent = result.entitlements[eid];
            bool active = godotx_revenuecat_active_for_verification(ent);
            String verification = ent ? godotx_revenuecat_verification_string(ent.verification) : String("not_requested");
            godotx_revenuecat_emit_signal("verified_entitlement", entitlement_id, active, verification);
        });
    }];
}

bool GodotxRevenueCat::has_verified_entitlement(String entitlement_id) {
    if (!RCPurchases.isConfigured) return false;
    RCCustomerInfo *info = customer_info_for_user(RCPurchases.sharedPurchases.appUserID);
    NSString *eid = @(entitlement_id.utf8().get_data());
    RCEntitlementInfo *ent = info.entitlements[eid];
    if (!godotx_revenuecat_active_for_verification(ent)) return false;
    return godotx_revenuecat_entitlement_is_verified(ent.verification);
}

void GodotxRevenueCat::restore_purchases() {
    [[RCPurchases sharedPurchases] restorePurchasesWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        if (info) remember_customer_info(info, RCPurchases.sharedPurchases.appUserID);

        int count = info ? (int)info.entitlements.active.count : 0;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        bool success = error == nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            d["restored"] = count > 0;
            d["active_entitlements"] = count;
            d["error"] = err;
            if (success && info) {
                godotx_revenuecat_add_primary_entitlement_fields(d, info, nil);
            }
            godotx_revenuecat_emit_signal("restore_finished", d);
            if (success && info) {
                godotx_revenuecat_emit_verified_entitlements(info);
            }
        });
    }];
}

void GodotxRevenueCat::show_manage_subscriptions() {
    if (![RCPurchases isConfigured]) {
        Dictionary d;
        d["success"] = false;
        d["error"] = "not_configured";
        godotx_revenuecat_emit_signal("manage_subscriptions_finished", d);
        return;
    }

    [[RCPurchases sharedPurchases] showManageSubscriptionsWithCompletion:^(NSError *error) {
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        bool success = error == nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            Dictionary d;
            d["success"] = success;
            if (error) d["error"] = err;
            godotx_revenuecat_emit_signal("manage_subscriptions_finished", d);
        });
    }];
}

void GodotxRevenueCat::set_attributes(Dictionary attributes) {
    if (![RCPurchases isConfigured]) {
        return;
    }

    NSMutableDictionary<NSString *, NSString *> *native = [NSMutableDictionary dictionary];
    Array keys = attributes.keys();
    for (int i = 0; i < keys.size(); i++) {
        Variant key = keys[i];
        Variant value = attributes.get(key, Variant());
        if (key.get_type() != Variant::STRING || value.get_type() != Variant::STRING) {
            continue;
        }
        String k = key;
        String v = value;
        native[@(k.utf8().get_data())] = @(v.utf8().get_data());
    }
    [[[RCPurchases sharedPurchases] attribution] setAttributes:native];
}

static UIViewController *godotx_revenuecat_get_root_view_controller() {
    UIWindow *keyWindow = nil;
    
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) if (w.isKeyWindow) keyWindow = w;
        }
    }
    
    if (!keyWindow) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                if (ws.windows.count > 0) keyWindow = ws.windows.firstObject;
            }
        }
    }
    
    UIViewController *root = keyWindow.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    return root;
}

void GodotxRevenueCat::present_paywall(String offering_id) {
    NSString *oid = offering_id.is_empty() ? nil : @(offering_id.utf8().get_data());
    
    [[RCPurchases sharedPurchases] getOfferingsWithCompletion:^(RCOfferings *offers, NSError *error) {
        if (error || !offers) {
            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary out;
                out["status"] = "error";
                out["reason"] = "fetch_error";
                godotx_revenuecat_emit_signal("paywall_result", out);
            });
            return;
        }
        
        RCOffering *off = oid ? offers.all[oid] : offers.current;
        
        if (!off) {
            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary out;
                out["status"] = "error";
                out["reason"] = "offering_not_found";
                godotx_revenuecat_emit_signal("paywall_result", out);
            });
            return;
        }
        
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *root = godotx_revenuecat_get_root_view_controller();
            
            if (!root) {
                Dictionary out;
                out["status"] = "error";
                out["reason"] = "no_root";
                godotx_revenuecat_emit_signal("paywall_result", out);
                return;
            }
            
            RCPaywallViewController *pw = [[RCPaywallViewController alloc] initWithOffering:off displayCloseButton:YES shouldBlockTouchEvents:NO dismissRequestedHandler:nil];
            
            if (pw_delegate == nullptr) {
                pw_delegate = [GodotxRevenueCatPaywallDelegate new];
            }
            
            pw.delegate = pw_delegate;
            
            [root presentViewController:pw animated:YES completion:nil];
        });
    }];
}

static void godotx_revenuecat_emit_purchase_result(bool cancelled, int entitlements, const String &error, const String &product_id, const String &transaction_id) {
    Dictionary d;
    d["cancelled"] = cancelled;
    d["active_entitlements"] = entitlements;
    d["error"] = error;
    d["product_id"] = product_id;
    d["transaction_id"] = transaction_id;
    godotx_revenuecat_emit_signal("purchase_result", d);
}

void GodotxRevenueCat::purchase_package(String offering_id, String package_id) {
    NSString *oid = offering_id.is_empty() ? nil : @(offering_id.utf8().get_data());
    NSString *pkg_id = @(package_id.utf8().get_data());

    [[RCPurchases sharedPurchases] getOfferingsWithCompletion:^(RCOfferings *offers, NSError *error) {
        if (error || !offers) {
            String err = error ? String::utf8(error.localizedDescription.UTF8String) : "offering_not_found";

            dispatch_async(dispatch_get_main_queue(), ^{
                godotx_revenuecat_emit_purchase_result(false, 0, err, "", "");
            });
            return;
        }

        RCOffering *off = oid ? offers.all[oid] : offers.current;

        if (!off) {
            dispatch_async(dispatch_get_main_queue(), ^{
                godotx_revenuecat_emit_purchase_result(false, 0, "offering_not_found", "", "");
            });
            return;
        }

        RCPackage *pkg = nil;
        for (RCPackage *p in off.availablePackages) {
            if ([p.identifier isEqualToString:pkg_id]) {
                pkg = p;
                break;
            }
        }

        if (!pkg) {
            dispatch_async(dispatch_get_main_queue(), ^{
                godotx_revenuecat_emit_purchase_result(false, 0, "package_not_found", "", "");
            });
            return;
        }

        String pid = pkg.storeProduct.productIdentifier ? String::utf8(pkg.storeProduct.productIdentifier.UTF8String) : "";
        NSString *pid_string = @(pid.utf8().get_data());

        // Purchasing the Package (not a re-resolved product id) is what carries the
        // store-side subscription option that purchase(String) cannot express.
        [[RCPurchases sharedPurchases] purchasePackage:pkg withCompletion:^(RCStoreTransaction *tx, RCCustomerInfo *info, NSError *purchase_error, BOOL cancelled) {
            if (info) remember_customer_info(info, RCPurchases.sharedPurchases.appUserID);
            int count = info ? (int)info.entitlements.active.count : 0;
            String err = purchase_error ? String::utf8(purchase_error.localizedDescription.UTF8String) : "";
            String tid = tx && tx.transactionIdentifier ? String::utf8(tx.transactionIdentifier.UTF8String) : "";
            bool success = purchase_error == nil && !cancelled;

            dispatch_async(dispatch_get_main_queue(), ^{
                Dictionary d;
                d["cancelled"] = cancelled;
                d["active_entitlements"] = count;
                d["error"] = purchase_error ? err : "";
                d["product_id"] = pid;
                d["transaction_id"] = tid;
                if (success && info) {
                    godotx_revenuecat_add_primary_entitlement_fields(d, info, pid_string);
                }
                godotx_revenuecat_emit_signal("purchase_result", d);
                if (success && info) {
                    godotx_revenuecat_emit_verified_entitlements(info);
                }
            });
        }];
    }];
}
