#import "godotx_revenuecat.h"
#import "godotx_revenuecat_ads_bridge.h"
#import <Foundation/Foundation.h>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <limits>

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
