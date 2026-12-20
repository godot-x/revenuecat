#import "godotx_revenuecat.h"
#import "godotx_revenuecat_paywall_delegate.h"
#import <Foundation/Foundation.h>

#include "customer_info_policy.h"

@import RevenueCat;
@import RevenueCatUI;

GodotxRevenueCat *GodotxRevenueCat::instance = nullptr;

static void godotx_revenuecat_add_entitlements(Dictionary &d, RCCustomerInfo *info, NSString *product_id);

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
        godotx_revenuecat_add_entitlements(d, info, nil);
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
    return customer_policy::active(ent.isActive, ent.verification == RCVerificationResultVerifiedOnDevice,
                                   ent.expirationDate && ent.expirationDate.timeIntervalSinceNow <= 0);
}

static void godotx_revenuecat_add_entitlements(Dictionary &d, RCCustomerInfo *info, NSString *product_id) {
    if (!info) {
        return;
    }
    NSDictionary<NSString *, RCEntitlementInfo *> *entitlements = info.entitlements.all;
    Dictionary all;
    NSString *match = nil;
    int matches = 0;
    for (NSString *key in entitlements) {
        RCEntitlementInfo *ent = entitlements[key];
        Dictionary entry;
        entry["active"] = godotx_revenuecat_active_for_verification(ent);
        entry["verification"] = godotx_revenuecat_verification_string(ent.verification);
        all[String::utf8(key.UTF8String)] = entry;
        if (!product_id || (product_id.length && [ent.productIdentifier isEqualToString:product_id])) {
            match = key;
            matches++;
        }
    }
    d["entitlements"] = all;
    if (matches == 1) {
        String key = String::utf8(match.UTF8String);
        Dictionary entry = all[key];
        d["entitlement_id"] = key;
        d["active"] = entry["active"];
        d["verification"] = entry["verification"];
    }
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
static customer_policy::SnapshotStore<RCCustomerInfo *, NSString *> snapshots;

// Capture before product lookup. A login followed by logout can return to the
// same ID, so checking only the ID at completion is insufficient.
struct CustomerRequest {
    uint64_t generation = snapshots.begin();
    RCPurchases *purchases = RCPurchases.sharedPurchases;
    NSString *userID = purchases.appUserID;

    bool current() const {
        return RCPurchases.isConfigured && snapshots.accepts(
            generation, purchases == RCPurchases.sharedPurchases,
            [userID isEqualToString:purchases.appUserID]);
    }
};

static RCCustomerInfo *customer_info_for_user(NSString *userID) {
    return snapshots.read(userID, [](NSString *a, NSString *b) { return [a isEqualToString:b]; });
}

static RCCustomerInfo *apply_customer_refresh(RCCustomerInfo *info, NSString *userID, RCCustomerInfo *atStart) {
    return snapshots.apply(info, userID, customer_info_for_user(userID), atStart,
        [](RCCustomerInfo *a, RCCustomerInfo *b) { return [a.requestDate compare:b.requestDate]; },
        [](RCCustomerInfo *value) { return value.entitlements.verification == RCVerificationResultVerifiedOnDevice; });
}

// A cancelled check carries no access decision for the new account.
static void cancel_check(const char *method, String id) {
    godotx_revenuecat_emit_signal("customer_request_cancelled", String(method), id, String("account_changed"));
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

static void purchase_account_changed(const String &product_id = "", const String &transaction_id = "") {
    godotx_revenuecat_emit_purchase_result(false, 0, "account_changed", product_id, transaction_id);
}

static void account_changed(const char *signal) {
    Dictionary result;
    result["error"] = "account_changed";
    if (String(signal) != "customer_info") result["success"] = false;
    if (String(signal) == "restore_finished") {
        result["restored"] = false;
        result["active_entitlements"] = 0;
    }
    godotx_revenuecat_emit_signal(signal, result);
}

- (void)purchases:(RCPurchases *)purchases receivedUpdatedCustomerInfo:(RCCustomerInfo *)info {
    NSString *userID = purchases.appUserID;
    CustomerRequest request;
    if (purchases != request.purchases ||
        apply_customer_refresh(info, userID, customer_info_for_user(userID)) != info) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        if (!request.current() || info != customer_info_for_user(userID)) return;
        godotx_revenuecat_emit_signal("customer_info_changed", godotx_customer_info_dict(info));
        godotx_revenuecat_emit_verified_entitlements(info);
    });
}

@end

GodotxRevenueCat *GodotxRevenueCat::get_singleton() {
    return instance;
}

GodotxRevenueCat::GodotxRevenueCat() {
    if (instance != nullptr) {
        ERR_FAIL_MSG("Instance already exists");
    }
    instance = this;
    snapshots.set(nil, nil);
}

GodotxRevenueCat::~GodotxRevenueCat() {
    snapshots.invalidate();
    if (instance == this) {
        instance = nullptr;
    }
    
    snapshots.set(nil, nil);
}

void GodotxRevenueCat::_bind_methods() {
    ADD_SIGNAL(MethodInfo("customer_info_changed", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("customer_info", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("purchase_result", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("offerings", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("products", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("login_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("logout_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("initialization_warning", PropertyInfo(Variant::STRING, "message")));
    ADD_SIGNAL(MethodInfo("customer_request_cancelled", PropertyInfo(Variant::STRING, "method"), PropertyInfo(Variant::STRING, "entitlement_id"), PropertyInfo(Variant::STRING, "reason")));
    ADD_SIGNAL(MethodInfo("subscriber", PropertyInfo(Variant::BOOL, "value")));
    ADD_SIGNAL(MethodInfo("entitlement", PropertyInfo(Variant::STRING, "id"), PropertyInfo(Variant::BOOL, "active")));
    ADD_SIGNAL(MethodInfo("verified_entitlement", PropertyInfo(Variant::STRING, "entitlement_id"), PropertyInfo(Variant::BOOL, "active"), PropertyInfo(Variant::STRING, "verification")));
    ADD_SIGNAL(MethodInfo("paywall_result", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("restore_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("manage_subscriptions_finished", PropertyInfo(Variant::DICTIONARY, "data")));
    ADD_SIGNAL(MethodInfo("ad_tracking_error", PropertyInfo(Variant::DICTIONARY, "data")));

    ClassDB::bind_method(D_METHOD("initialize_with_options", "api_key", "user_id", "debug", "options"), &GodotxRevenueCat::initialize_with_options);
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
    initialize_with_options(api_key, user_id, debug, Dictionary());
}

void GodotxRevenueCat::initialize_with_options(String api_key, String user_id, bool debug, Dictionary options) {
    snapshots.invalidate();
    if (debug) {
        RCPurchases.logLevel = RCLogLevelDebug;
    } else {
        RCPurchases.logLevel = RCLogLevelError;
    }
    
    NSString *api = @(api_key.utf8().get_data());
    NSString *uid = user_id.is_empty() ? nil : @(user_id.utf8().get_data());
    
    // Reset before attaching the delegate: RCPurchases delivers its cached CustomerInfo to a new delegate synchronously, so clearing afterwards would discard it.
    snapshots.set(nil, nil);
    
    RCConfigurationBuilder *builder = [[RCConfigurationBuilder alloc] initWithAPIKey:api];
    builder = [builder withAppUserID:uid];
    builder = [builder withEntitlementVerificationMode:RCEntitlementVerificationModeInformational];
    Variant manual = options.get("manual_device_identifier_collection", Variant());
    bool invalid = !options.is_empty() && (options.size() != 1 || manual.get_type() != Variant::BOOL);
    if (invalid || (manual.get_type() == Variant::BOOL && (bool)manual)) {
        builder = [builder withDeviceIdentifierCollectionMode:RCDeviceIdentifierCollectionMode.manualOnly];
    }
    [RCPurchases configureWithConfigurationBuilder:builder];
    
    if (!s_delegate) {
        s_delegate = [GodotxRevenueCatDelegate new];
    }
    
    [RCPurchases sharedPurchases].delegate = s_delegate;
    if (invalid) {
        String message = "RevenueCat expects manual_device_identifier_collection as a bool. Using manual collection.";
        ERR_PRINT(message);
        godotx_revenuecat_emit_signal("initialization_warning", message);
    }
}

void GodotxRevenueCat::get_customer_info() {
    CustomerRequest request;
    RCPurchases *purchases = request.purchases;
    NSString *userID = request.userID;
    RCCustomerInfo *atStart = customer_info_for_user(userID);
    [purchases getCustomerInfoWithCompletion:^(RCCustomerInfo *response, NSError *error) {
        if (!request.current()) return account_changed("customer_info");
        RCCustomerInfo *info = response ? apply_customer_refresh(response, userID, atStart) : nil;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!request.current()) return account_changed("customer_info");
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
    CustomerRequest request;
    RCCustomerInfo *atStart = customer_info_for_user(request.userID);
    NSString *productId = @(pid.utf8().get_data());
    
    [request.purchases getProductsWithIdentifiers:@[productId] completion:^(NSArray<RCStoreProduct *> *products) {
        if (!request.current()) return purchase_account_changed(pid);
        if (products.count == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!request.current()) return purchase_account_changed(pid);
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
        
        [request.purchases purchaseProduct:p withCompletion:^(RCStoreTransaction *tx, RCCustomerInfo *response, NSError *error, BOOL cancelled) {
            String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
            String tid = tx && tx.transactionIdentifier ? String::utf8(tx.transactionIdentifier.UTF8String) : "";
            bool success = error == nil && !cancelled;
            
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!request.current()) return purchase_account_changed(pid, tid);
                RCCustomerInfo *info = success && response ? apply_customer_refresh(response, request.userID, atStart) : nil;
                int count = (int)info.entitlements.active.count;
                Dictionary d;
                d["cancelled"] = cancelled;
                d["active_entitlements"] = count;
                d["error"] = error ? err : "";
                d["product_id"] = pid;
                d["transaction_id"] = tid;
                if (success && info) {
                    godotx_revenuecat_add_entitlements(d, info, productId);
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

void GodotxRevenueCat::login(String user_id) {
    const uint64_t generation = snapshots.invalidate();
    NSString *uid = @(user_id.utf8().get_data());
    
    [[RCPurchases sharedPurchases] logIn:uid completion:^(RCCustomerInfo *info, BOOL created, NSError *error) {
        if (generation != snapshots.begin()) return account_changed("login_finished");
        NSString *userID = RCPurchases.sharedPurchases.appUserID;
        if (info && !error) snapshots.set(info, userID);
        int count = info ? (int)info.entitlements.active.count : 0;
        bool success = error == nil;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != snapshots.begin() || ![userID isEqualToString:RCPurchases.sharedPurchases.appUserID]) return account_changed("login_finished");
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
    const uint64_t generation = snapshots.invalidate();
    [[RCPurchases sharedPurchases] logOutWithCompletion:^(RCCustomerInfo *info, NSError *error) {
        if (generation != snapshots.begin()) return account_changed("logout_finished");
        NSString *userID = RCPurchases.sharedPurchases.appUserID;
        if (info && !error) snapshots.set(info, userID);
        int count = info ? (int)info.entitlements.active.count : 0;
        bool success = error == nil;
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != snapshots.begin() || ![userID isEqualToString:RCPurchases.sharedPurchases.appUserID]) return account_changed("logout_finished");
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
    const uint64_t generation = snapshots.begin();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (generation != snapshots.begin()) return cancel_check("is_subscriber", String());
        bool active = RCPurchases.isConfigured && customer_info_for_user(RCPurchases.sharedPurchases.appUserID).entitlements.active.count > 0;
        godotx_revenuecat_emit_signal("subscriber", active);
    });
}

void GodotxRevenueCat::check_entitlement(String entitlement_id) {
    NSString *eid = @(entitlement_id.utf8().get_data());
    
    CustomerRequest request;
    RCPurchases *purchases = request.purchases;
    NSString *userID = request.userID;
    RCCustomerInfo *atStart = customer_info_for_user(userID);
    [purchases getCustomerInfoWithCompletion:^(RCCustomerInfo *response, NSError *error) {
        if (!request.current()) return cancel_check("check_entitlement", entitlement_id);
        RCCustomerInfo *info = response ? apply_customer_refresh(response, userID, atStart) : nil;
        bool active = false;
        
        if (info) {
            RCEntitlementInfo *e = info.entitlements[eid];
            if (e && e.isActive) active = true;
        }
        
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!request.current()) return cancel_check("check_entitlement", entitlement_id);
            godotx_revenuecat_emit_signal("entitlement", entitlement_id, active);
        });
    }];
}

bool GodotxRevenueCat::has_entitlement(String entitlement_id) {
    if (!RCPurchases.isConfigured) return false;
    
    NSString *eid = @(entitlement_id.utf8().get_data());
    RCEntitlementInfo *ent = customer_info_for_user(RCPurchases.sharedPurchases.appUserID).entitlements[eid];
    return ent && ent.isActive;
}

void GodotxRevenueCat::check_verified_entitlement(String entitlement_id) {
    if (![RCPurchases isConfigured]) {
        godotx_revenuecat_emit_signal("verified_entitlement", entitlement_id, false, String("not_requested"));
        return;
    }

    NSString *eid = @(entitlement_id.utf8().get_data());
    CustomerRequest request;
    RCPurchases *purchases = request.purchases;
    NSString *userID = request.userID;
    RCCustomerInfo *atStart = customer_info_for_user(userID);
    [purchases getCustomerInfoWithFetchPolicy:RCCacheFetchPolicyFetchCurrent completion:^(RCCustomerInfo *info, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // A response for a previous account must not change the current user's access.
            if (!request.current()) return cancel_check("check_verified_entitlement", entitlement_id);

            RCCustomerInfo *latest = customer_info_for_user(userID);
            RCCustomerInfo *result = nil;
            if (!error && info) {
                result = apply_customer_refresh(info, userID, atStart);
            } else {
                bool network = [error.domain isEqualToString:RCPurchasesErrorCodeDomain] &&
                    (error.code == RCNetworkError || error.code == RCOfflineConnectionError || error.code == RCAPIEndpointBlocked);
                RCCustomerInfo *cached = network ? purchases.cachedCustomerInfo : nil;
                bool onDevice = latest.entitlements[eid].verification == RCVerificationResultVerifiedOnDevice;
                switch (customer_policy::fallback(latest != atStart, network, cached != nil, onDevice)) {
                    case customer_policy::Fallback::memory:
                        result = latest;
                        break;
                    case customer_policy::Fallback::cache:
                        result = latest && [cached.requestDate compare:latest.requestDate] != NSOrderedDescending
                            ? latest : apply_customer_refresh(cached, userID, atStart);
                        break;
                    case customer_policy::Fallback::none:
                        break;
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
    CustomerRequest request;
    RCCustomerInfo *atStart = customer_info_for_user(request.userID);
    [request.purchases restorePurchasesWithCompletion:^(RCCustomerInfo *response, NSError *error) {
        String err = error ? String::utf8(error.localizedDescription.UTF8String) : "";
        bool success = error == nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!request.current()) return account_changed("restore_finished");
            RCCustomerInfo *info = success && response ? apply_customer_refresh(response, request.userID, atStart) : nil;
            int count = (int)info.entitlements.active.count;
            Dictionary d;
            d["success"] = success;
            d["restored"] = count > 0;
            d["active_entitlements"] = count;
            d["error"] = err;
            if (success && info) {
                godotx_revenuecat_add_entitlements(d, info, nil);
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

void GodotxRevenueCat::purchase_package(String offering_id, String package_id) {
    CustomerRequest request;
    RCCustomerInfo *atStart = customer_info_for_user(request.userID);
    NSString *oid = offering_id.is_empty() ? nil : @(offering_id.utf8().get_data());
    NSString *pkg_id = @(package_id.utf8().get_data());

    [request.purchases getOfferingsWithCompletion:^(RCOfferings *offers, NSError *error) {
        if (!request.current()) return purchase_account_changed();
        if (error || !offers) {
            String err = error ? String::utf8(error.localizedDescription.UTF8String) : "offering_not_found";

            dispatch_async(dispatch_get_main_queue(), ^{
                if (!request.current()) return purchase_account_changed();
                godotx_revenuecat_emit_purchase_result(false, 0, err, "", "");
            });
            return;
        }

        RCOffering *off = oid ? offers.all[oid] : offers.current;

        if (!off) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!request.current()) return purchase_account_changed();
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
                if (!request.current()) return purchase_account_changed();
                godotx_revenuecat_emit_purchase_result(false, 0, "package_not_found", "", "");
            });
            return;
        }

        String pid = pkg.storeProduct.productIdentifier ? String::utf8(pkg.storeProduct.productIdentifier.UTF8String) : "";
        NSString *pid_string = @(pid.utf8().get_data());

        // Purchasing the Package (not a re-resolved product id) is what carries the
        // store-side subscription option that purchase(String) cannot express.
        [request.purchases purchasePackage:pkg withCompletion:^(RCStoreTransaction *tx, RCCustomerInfo *response, NSError *purchase_error, BOOL cancelled) {
            String err = purchase_error ? String::utf8(purchase_error.localizedDescription.UTF8String) : "";
            String tid = tx && tx.transactionIdentifier ? String::utf8(tx.transactionIdentifier.UTF8String) : "";
            bool success = purchase_error == nil && !cancelled;

            dispatch_async(dispatch_get_main_queue(), ^{
                if (!request.current()) return purchase_account_changed(pid, tid);
                RCCustomerInfo *info = success && response ? apply_customer_refresh(response, request.userID, atStart) : nil;
                int count = (int)info.entitlements.active.count;
                Dictionary d;
                d["cancelled"] = cancelled;
                d["active_entitlements"] = count;
                d["error"] = purchase_error ? err : "";
                d["product_id"] = pid;
                d["transaction_id"] = tid;
                if (success && info) {
                    godotx_revenuecat_add_entitlements(d, info, pid_string);
                }
                godotx_revenuecat_emit_signal("purchase_result", d);
                if (success && info) {
                    godotx_revenuecat_emit_verified_entitlements(info);
                }
            });
        }];
    }];
}
