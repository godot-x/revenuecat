#ifndef GODOTX_REVENUECAT_H
#define GODOTX_REVENUECAT_H

#include "core/object/class_db.h"
#include "core/variant/variant.h"

class GodotxRevenueCat : public Object {
    GDCLASS(GodotxRevenueCat, Object);

protected:
    static void _bind_methods();

public:
    static GodotxRevenueCat *instance;
    static GodotxRevenueCat *get_singleton();

    bool is_configured() const;
    void initialize(String api_key, String user_id, bool debug);
    void initialize_with_options(String api_key, String user_id, bool debug, Dictionary options);
    void get_customer_info();
    void purchase(String product_id);
    void purchase_package(String offering_id, String package_id);
    void fetch_offerings();
    void fetch_products(Array ids);
    void login(String user_id);
    void logout();
    void is_subscriber();
    bool has_entitlement(String entitlement_id);
    bool has_verified_entitlement(String entitlement_id);
    void check_entitlement(String entitlement_id);
    void check_verified_entitlement(String entitlement_id);
    void present_paywall(String offering_id);
    void restore_purchases();
    void show_manage_subscriptions();
    void set_attributes(Dictionary attributes);
    void track_ad_loaded(Dictionary data);
    void track_ad_displayed(Dictionary data);
    void track_ad_opened(Dictionary data);
    void track_ad_revenue(Dictionary data);
    void track_ad_failed_to_load(Dictionary data);

    GodotxRevenueCat();
    ~GodotxRevenueCat();
};

#endif
