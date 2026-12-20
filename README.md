<p align="center">
    <a href="https://github.com/godot-x/revenuecat" target="_blank" rel="noopener noreferrer">
        <img width="300" src="extras/images/logo.png" alt="RevenueCat - Logo">
    </a>
</p>

# Godotx RevenueCat

Native RevenueCat integration for Godot Engine with full support for iOS and Android.

## Table of Contents

- [Overview](#overview)
- [Quick Start](#quick-start)
- [Usage Examples](#usage-examples)
- [Advanced Configuration](#advanced-configuration)
- [Building (For Developers)](#building-for-developers)
- [Project Structure](#project-structure)
- [Development Guide](#development-guide)
- [Troubleshooting](#troubleshooting)
- [API Reference](#api-reference)
- [FAQ](#faq)
- [Contributing](#contributing)
- [Screenshot](#screenshot)
- [License](#license)

## Overview

This project provides a native RevenueCat plugin for Godot, built as a fully integrated purchase and subscription management system using the official RevenueCat SDK. The plugin is shipped as native libraries for iOS (`.xcframework`) and Android (`.aar`) and automatically managed through the Godot Export Pipeline.

### Key Features

- 💰 **Purchases & Subscriptions** – Easily handle consumables, non‑consumables, and subscription products
- 🧩 **Entitlements & Customer Info** – Query whether a user is premium and access entitlement statuses
- 🔒 **Trusted Entitlement Verification** – Check RevenueCat verification results with `INFORMATIONAL` verification mode
- 📣 **Ad Monetization Tracking** – Report ad loads, impressions, clicks, revenue, and load failures from your ad SDK callbacks
- 📦 **Offerings & Products** – Retrieve RevenueCat products dynamically and build custom paywalls
- 🧱 **Native Paywall UI** – Show RevenueCat UI using `present_paywall` (iOS + Android)
- 🔑 **User Authentication** – Login, logout, restore purchases and support cross‑platform accounts

### Version Information

| Component | Version |
|-----------|---------|
| Godot | 4.8‑stable |
| Plugin | 2.7.0 |
| RevenueCat iOS SDK | 5.109.0 |
| RevenueCat Android SDK | 11.9.0 |
| Kotlin | 2.4.10 |
| Min iOS | 15.0 |
| Min Android SDK | 24 (Android 7.0) |

## Quick Start

### 1. Installation

#### Option A: Godot Asset Library (Recommended)

1. Open **AssetLib** in Godot Editor
2. Search for "Godotx RevenueCat"
3. Click **Download** and **Install**
4. Or download directly from: https://godotengine.org/asset-library/asset/4493

#### Option B: Manual Installation

1. **Download the ZIP** from [Releases](https://github.com/godot-x/revenuecat/releases)

2. **Extract the ZIP** - it contains 3 folders:
   ```
   godotx_revenuecat/
   ├── addons/
   ├── ios/
   └── android/
   ```

3. **Copy all 3 folders** to your Godot project root:
   ```
   your_project/
   ├── addons/
   │   └── godotx_revenue_cat/
   ├── ios/
   │   └── plugins/
   │       └── revenuecat/
   └── android/
       └── revenuecat/
   ```

4. **Enable the plugin** in Godot:
   - Open **Project → Project Settings → Plugins**
   - Enable "Godotx RevenueCat"

### 2. Configure Export Preset

#### Android

1. Install Android Build Template  
   `Project → Install Android Build Template`

2. In the export menu, set:
   - ✔ **Use Gradle Build**
   - ✔ **Enable GodotxRevenueCat** in plugins list

#### iOS

Enable plugin under export → iOS plugins list.

## Usage Examples

### Initialization

```gdscript
extends Node

var revenuecat

func _ready():
    if Engine.has_singleton("GodotxRevenueCat"):
        revenuecat = Engine.get_singleton("GodotxRevenueCat")

        # Signals
        revenuecat.customer_info_changed.connect(_on_customer_info_changed)
        revenuecat.purchase_result.connect(_on_purchase_result)

        var api_key = "appl_xxx" if OS.get_name() == "iOS" else "goog_xxx"
        revenuecat.initialize(api_key, "", true)

func _on_customer_info_changed(data):
    print("Customer info updated: ", data)

func _on_purchase_result(data):
    print("Purchase result: ", data)
```

### Device identifier collection

The existing three-argument `initialize` keeps RevenueCat's default automatic collection behavior. Manual collection is optional for apps that need to limit automatic device identification. Neither trusted entitlements nor ad tracking requires this setting. To opt in, call the following **instead of** `initialize` at startup.

```gdscript
revenuecat.initialization_warning.connect(func(message: String): push_warning(message))
revenuecat.initialize_with_options(api_key, "", OS.is_debug_build(), {
    "manual_device_identifier_collection": true
})
```

An empty dictionary or an explicit `false` keeps automatic collection. Unknown keys, extra keys and non-boolean values (including `"true"` and `1`) log an error, emit `initialization_warning` and select manual-only collection. Setting it to `true` selects RevenueCat's manual-only mode on both platforms and suppresses the iOS IDFV header. The plugin never explicitly requests device identifier collection. RevenueCat still uses an app user ID, including for anonymous users. Configure separate ad SDKs independently.

In manual-only mode, use StoreKit 2 for local iOS tests. RevenueCat needs the identifier header to validate StoreKit 1 receipts generated by an Xcode StoreKit configuration file.

### Fetching Products & Offerings

```gdscript
# Offerings
revenuecat.offerings.connect(_on_offerings_received)
revenuecat.fetch_offerings()

func _on_offerings_received(data: Dictionary):
    var error = data.get("error", "")
    if error != "":
        print("Error: ", error)
        return

    # The current offering's identifier, and its packages ready to display.
    print("Current offering: ", data["identifier"])

    for pkg in data["packages"]:
        var product = pkg["product"]
        print("Package: ", pkg["identifier"], " (", pkg["package_type"], ")")
        print("  ", product["title"], " - ", product["price"])

    # Every offering, including the current one.
    for offering in data["offerings"]:
        print(offering["identifier"], " has ", offering["packages"].size(), " packages")
```

The `offerings` signal carries the same keys and the same Godot types on iOS and Android:

| Key | Type | Notes |
|-----|------|-------|
| `error` | `String` | `""` when the fetch succeeded |
| `identifier` | `String` | The current offering's identifier, `""` if there is none |
| `packages` | `Array` | The current offering's packages, `[]` if there is none |
| `offerings` | `Array` | Every offering: `{ "identifier": String, "packages": Array }` |

Each entry of a `packages` array is a `Dictionary`:

| Key | Type | Example |
|-----|------|---------|
| `identifier` | `String` | `"$rc_monthly"` |
| `package_type` | `String` | `"MONTHLY"`, `"ANNUAL"`, `"SIX_MONTH"`, `"THREE_MONTH"`, `"TWO_MONTH"`, `"WEEKLY"`, `"LIFETIME"`, `"CUSTOM"`, `"UNKNOWN"` |
| `product` | `Dictionary` | The underlying store product |

Each `product` uses the same keys as `fetch_products`, plus `currency`:

| Key | Type | Example |
|-----|------|---------|
| `id` | `String` | `"premium_monthly"` |
| `title` | `String` | `"Premium"` |
| `description` | `String` | `"Unlock everything"` |
| `price` | `String` | `"$4.99"` (localized) |
| `amount` | `float` | `4.99` |
| `currency` | `String` | `"USD"` |

```gdscript
# Products (for custom UI)
revenuecat.products.connect(_on_products_received)
revenuecat.fetch_products(["premium_monthly", "premium_yearly"])

func _on_products_received(data: Dictionary):
    var error = data.get("error", "")
    if error != "":
        print("Error: ", error)
        return
    
    var raw_products = data.get("products", null)
    if raw_products == null:
        return
    
    var products_list: Array = []
    
    # ios - native array
    if raw_products is Array:
        products_list = raw_products
    
    # android - array list
    elif raw_products is JavaObject:
        var count: int = raw_products.call("size")
        for i in range(count):
            products_list.append(raw_products.call("get", i))
    
    # process products
    for product in products_list:
        print("ID: ", product["id"])
        print("Title: ", product["title"])
        print("Price: ", product["price"])
```

### Purchases Flows

```gdscript
revenuecat.purchase("premium_monthly")
```

Purchase a package from an offering instead of a bare product id. Pass `""` as the offering id to
use the current offering. This is the only way to buy a Google Play subscription that has more than
one base plan, because the `Package` carries the base plan and a product id cannot.

```gdscript
revenuecat.purchase_package("", "$rc_monthly")
revenuecat.purchase_package("default", "$rc_annual")
```

Both paths emit the same `purchase_result` dictionary, so a single handler serves both. On failure
`error` is one of the SDK's own messages or `offering_not_found`, `package_not_found`, or
`activity_null` (Android only, as with `purchase`).

```gdscript
revenuecat.restore_finished.connect(_on_restore_finished)
revenuecat.restore_purchases()

func _on_restore_finished(data: Dictionary):
    if not data["success"]:
        print("Restore failed: ", data["error"])
        return

    if data["restored"]:
        print("Restored ", data["active_entitlements"], " entitlements")
    else:
        print("Nothing to restore")
```

`restore_finished` fires once on success, failure or account change. Both platforms return the following fields.

| Key | Type | Notes |
|-----|------|-------|
| `success` | `bool` | `false` on failure or an account change |
| `restored` | `bool` | `true` when at least one entitlement is active afterwards |
| `active_entitlements` | `int` | Count of active entitlements, `0` on failure |
| `error` | `String` | The SDK error, `"account_changed"` or `""` on success |
| `entitlements` | `Dictionary` | All entitlement IDs and their activity and verification results on success |
| `entitlement_id` | `String` | Present when exactly one entitlement exists |
| `active` | `bool` | Optional; the selected entitlement's active state |
| `verification` | `String` | Optional; the selected entitlement's verification result |

Successful purchases include the full `entitlements` map. The three convenience fields appear only for a unique product match.

### Show Native Paywall

```gdscript
revenuecat.present_paywall("default")
```

### Entitlements

```gdscript
revenuecat.is_subscriber()
revenuecat.has_entitlement("premium_access")
revenuecat.check_entitlement("premium_access")
```

#### Trusted Entitlement Verification

The SDK is configured with RevenueCat's `INFORMATIONAL` entitlement verification mode on both iOS and Android. It is never configured with `ENFORCED` mode.

```gdscript
revenuecat.verified_entitlement.connect(_on_verified_entitlement)

var active_now: bool = revenuecat.has_verified_entitlement("remove_ads")
revenuecat.check_verified_entitlement("remove_ads")

func _on_verified_entitlement(entitlement_id: String, active: bool, verification: String):
    var trusted := active and verification in ["verified", "verified_on_device"]
    print(entitlement_id, " active=", active, " verification=", verification, " trusted=", trusted)
```

- `has_verified_entitlement(entitlement_id)` is synchronous and reads the latest cached `CustomerInfo`. It returns `true` only when the entitlement is active and its verification result is `VERIFIED` or `VERIFIED_ON_DEVICE`. It returns `false` when unconfigured, absent, inactive, or unverified.
- `check_verified_entitlement(entitlement_id)` requests fresh `CustomerInfo` (`FETCH_CURRENT`) and emits `verified_entitlement` for that entitlement. If a newer purchase, restore or customer update arrives during the request, a stale response reports the newer state. If the account changes, listen for `customer_request_cancelled` instead of applying an access decision.
- `verified_entitlement(entitlement_id: String, active: bool, verification: String)` reports activity and the SDK verification result. An expired on-device entitlement reports inactive. Only trust a result when `active` is true and the verification value is trusted.

| Value | RevenueCat `VerificationResult` | Trusted |
|-------|---------------------------------|---------|
| `"verified"` | `VERIFIED` / `.verified` | yes |
| `"verified_on_device"` | `VERIFIED_ON_DEVICE` / `.verifiedOnDevice` | yes |
| `"failed"` | `FAILED` / `.failed` | no |
| `"not_requested"` | `NOT_REQUESTED` / `.notRequested` | no |

#### Offline verification

On a network error, the plugin checks RevenueCat’s cache for the current app user. Android checks the SDK’s in-memory offline result before disk. On iOS, RevenueCat clears its disk cache for `verified_on_device` results, so the plugin can reuse the latest on-device result in memory if the SDK cache is empty. A later server response can revoke access or report failed verification.

The plugin does not save on-device results to disk. After a restart, access requires a usable SDK cache or a new verification. Without an entitlement, the check reports `false` and `"not_requested"`. The same applies when the SDK is unconfigured or the request fails for a non-network reason and no newer update arrived.

#### Customer info updates

The `customer_info`, `customer_info_changed`, `purchase_result`, and `restore_finished` signals include an `entitlements` dictionary on success, even when empty. It describes all active and inactive entitlements for the account. Read the entitlement your game needs by ID.

```gdscript
var entry: Dictionary = result.get("entitlements", {}).get("premium", {})
var trusted := bool(entry.get("active", false)) and entry.get("verification", "") in ["verified", "verified_on_device"]
```

For purchases, top-level `entitlement_id`, `active`, and `verification` appear only when exactly one entitlement matches the purchased product. Android matches the Play product selected for purchase, including its base plan when available, even if `purchase()` received a bare subscription ID. The original `product_id` is preserved. A consumable with no matching entitlement therefore has no top-level entitlement fields. For restores and customer info, these fields appear only when the account has exactly one entitlement. Failure and cancellation omit the entitlement details.

The plugin also emits `verified_entitlement` in ID order for each entitlement on customer updates, purchases, restores, explicit customer info requests, login and logout. Starting login, logout or reinitialization invalidates pending customer requests, purchases and restores. This also applies when switching back to the original ID. Handle late callbacks as follows.

- `purchase_result`, `restore_finished`, `customer_info`, `login_finished` and `logout_finished` report `error = "account_changed"` without entitlement details. A store transaction may still have completed. The purchase result retains `product_id` and `transaction_id` when known, with an empty string for each unavailable ID. Use them to reconcile the original purchase. Never grant access to the new user from this error.
- `is_subscriber`, `check_entitlement` and `check_verified_entitlement` emit `customer_request_cancelled(method: String, entitlement_id: String, reason: String)` instead of a boolean result. The reason is `"account_changed"` and the ID is empty for `is_subscriber`. Listen for both completion and cancellation to clear pending UI. Cancellation does not revoke access.

Refresh the new account before granting access.

### Customer Info

```gdscript
revenuecat.customer_info_changed.connect(_on_customer_info_changed)
revenuecat.get_customer_info()

func _on_customer_info_changed(data: Dictionary):
    if "premium_access" in data["active_ids"]:
        print("Premium is active")
    else:
        print("Premium is not active")
```

`customer_info` (the reply to `get_customer_info()`) and `customer_info_changed` (emitted whenever RevenueCat updates the entitlements: a renewal, an expiry, a restore, or a purchase made on another device) carry the same keys and the same Godot types on iOS and Android:

| Key | Type | Notes |
|-----|------|-------|
| `active_entitlements` | `int` | Count of active entitlements, `0` if there are none |
| `active_ids` | `PackedStringArray` | The active entitlements' identifiers, `[]` if there are none |
| `entitlements` | `Dictionary` | All entitlement IDs and their activity and verification results on success |
| `entitlement_id` | `String` | Present when exactly one entitlement exists |
| `active` | `bool` | Optional; the selected entitlement's active state |
| `verification` | `String` | Optional; the selected entitlement's verification result |

Use `active_ids` to gate on a specific entitlement, and `active_entitlements` only when a count is all you need. When a `get_customer_info()` fetch fails, `customer_info` carries an `error` key with the SDK's own message.

### Login & Logout

```gdscript
revenuecat.login("user_123")
revenuecat.logout()
```

### Ad Monetization Tracking

RevenueCat's manual `AdTracker` integration works with any ad SDK. Call these methods from your ad plugin's callbacks, using the same `impression_id` for every event that belongs to one ad instance.

```gdscript
var ad_data := {
    "network_name": "Google Ads",
    "mediator_name": "google_admob",
    "ad_format": "native",
    "placement": "game_banner",
    "ad_unit_id": "ca-app-pub-3940256099942544/5224354917",
    "impression_id": "response_123"
}

revenuecat.track_ad_loaded(ad_data)
revenuecat.track_ad_displayed(ad_data)
revenuecat.track_ad_opened(ad_data)

var revenue_data := ad_data.duplicate()
revenue_data["revenue_micros"] = 1500
revenue_data["currency"] = "USD"
revenue_data["precision"] = "estimated"
revenuecat.track_ad_revenue(revenue_data)
```

```gdscript
revenuecat.track_ad_failed_to_load({
    "mediator_name": "google_admob",
    "ad_format": "native",
    "placement": "game_banner",
    "ad_unit_id": "ca-app-pub-3940256099942544/5224354917",
    "mediator_error_code": 3
})
```

Payload fields:

| Key | Type | Required for | Notes |
|-----|------|--------------|-------|
| `mediator_name` | `String` | all methods | `google_admob`, `ad_mob`, `admob` → AdMob; `app_lovin`, `level_play`, or a custom name are also accepted |
| `ad_format` | `String` | all methods | `banner`, `interstitial`, `rewarded`, `rewarded_interstitial`, `native`, `app_open`, `other`, or a custom value |
| `ad_unit_id` | `String` | all methods | Ad unit identifier from your ad network |
| `impression_id` | `String` | loaded, displayed, opened, revenue | Identifies one ad instance; reuse it across that ad's events |
| `network_name` | `String` | optional | Ad network name, e.g. `"Google Ads"` |
| `placement` | `String` | optional | Stable, descriptive placement name |
| `revenue_micros` | `int` | revenue | Integral revenue in micros (`$1.00` = `1000000`) |
| `currency` | `String` | revenue | ISO currency code, e.g. `"USD"` |
| `precision` | `String` | optional (revenue) | `exact`, `estimated`, `publisher_defined`, `unknown` (default), or a custom value |
| `mediator_error_code` | `int` | optional (failed_to_load) | Error code reported by the ad SDK |

Any other keys in the dictionary are ignored. Invalid payloads do not send an event; instead an `ad_tracking_error` signal fires with `{ "method": String, "field": String, "error": String }`. Possible `error` values are `"required"`, `"invalid_type"`, `"required_number"`, and `"invalid_number"`.

These methods wrap RevenueCat's manual `AdTracker` APIs, not the AdMob adapter's `loadAndTrack` helpers — keep loading ads through your ad SDK or plugin and report the callbacks here. Enable Ad Monetization in your RevenueCat project and impression‑level ad revenue in your AdMob account to see the events in RevenueCat charts. The plugin forwards only the listed ad fields.

### Customer Attributes

```gdscript
revenuecat.set_attributes({
    "$email": "player@example.com",
    "favorite_mode": "endless",
})
```

RevenueCat customer attributes are string keys with string values, so only entries whose key and value are both a `String` are forwarded. Any other entry is ignored, on iOS and Android alike.

## Advanced Configuration

### Android Build Requirements (RevenueCat 11)

RevenueCat Android SDK 11 uses Google Play Billing Library 9 and requires:

- `compileSdk` **35 or newer**
- Kotlin **2.1.0 or newer**

Older Godot Android build templates may need their `compileSdkVersion` raised. If Gradle reports that a dependency requires API 35 or later, update the template's `android/build/build.gradle` (or your app module) before exporting.

Existing export presets keep their saved versions. When upgrading, set `revenue_cat/revenue_cat_version` and `revenue_cat/revenue_cat_ui_version` to `11.9.0` in the preset. The export plugin warns if the two versions differ, fall below the tested baseline, or use an unverified major version or format. It leaves saved settings unchanged.

### Android R8/ProGuard Minification

By default, R8 minification is **disabled** in release builds. If you want to enable it for smaller APK/AAB sizes, follow these steps:

1. **Edit `android/build/build.gradle`** and enable minification in the release build type:

   ```gradle
   android {
       buildTypes {
           release {
               minifyEnabled true
               shrinkResources true
               proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'
           }
       }
   }
   ```

2. **Create `android/build/proguard-rules.pro`** with the following content:

   ```proguard
   ####################################
   # Godot JNI
   ####################################
   -keep class org.godotengine.godot.** { *; }
   -dontwarn org.godotengine.godot.**
   ```

**Important Notes:**
- RevenueCat ProGuard rules are already included in the module (via `consumerProguardFiles`)
- Only add custom rules if you encounter issues with other libraries
- Test thoroughly after enabling minification to ensure everything works correctly

## Building (For Developers)

```bash
make setup-godot         # Clones/updates Godot source
make build-godot-headers # Generates Godot iOS headers (first iOS build)
make setup-sdk           # Downloads RevenueCat SDKs
make build-all           # Builds everything
make build-apple         # Build only iOS (runs setup-apple + setup-sdk)
make build-android       # Build only Android
make clean               # Full cleanup
```

> The iOS build pins RevenueCat to the `5.109.0` tag through CocoaPods. Until that version is published to CocoaPods trunk, the first build clones the RevenueCat repository and compiles it from source, so it takes longer than subsequent builds.

## Project Structure

```
revenuecat/
├── addons/godotx_revenue_cat/    # Godot plugin
│   ├── export_plugin.gd
│   └── plugin.cfg
│
├── source/                       # Native source
│   ├── ios/
│   └── android/
│
├── ios/plugins/                  # Built output (.xcframework)
├── android/                      # Built output (.aar)
└── scenes/Main.tscn              # Test scene
```

## API Reference

### Methods

| Method | Description |
|--------|-------------|
| `initialize(api_key, user_id, debug)` | Initializes SDK with default identifier collection |
| `initialize_with_options(api_key, user_id, debug, options)` | Supports [manual identifier collection](#device-identifier-collection) |
| `get_customer_info()` | Requests the current customer info |
| `fetch_offerings()` | Retrieves offerings |
| `fetch_products(ids)` | Retrieves product details |
| `purchase(id)` | Starts purchase flow |
| `purchase_package(offering_id, package_id)` | Starts purchase flow for a package (`offering_id` `""` = current offering) |
| `login(user_id)` | Authenticate user |
| `logout()` | Anonymous reset |
| `is_subscriber()` | Returns subscription state |
| `has_entitlement(id)` | Returns if has entitlement |
| `has_verified_entitlement(id)` | Returns `true` only if the cached entitlement is active and `VERIFIED`/`VERIFIED_ON_DEVICE` |
| `check_verified_entitlement(id)` | Fetches fresh customer info and emits `verified_entitlement` |
| `present_paywall(offering)` | Shows native UI |
| `check_entitlement(id)` | Checks entitlement |
| `restore_purchases()` | Retrieves purchases |
| `set_attributes(attributes)` | Sets customer attributes (string keys and string values only) |
| `track_ad_loaded(data)` | Tracks an ad loaded event |
| `track_ad_displayed(data)` | Tracks an ad impression/display event |
| `track_ad_opened(data)` | Tracks an ad click/open event |
| `track_ad_revenue(data)` | Tracks impression-level ad revenue |
| `track_ad_failed_to_load(data)` | Tracks an ad load failure |

### Signals

| Signal | Args | Description |
|--------|------|-------------|
| `initialization_warning` | `message: String` | Invalid options triggered manual identifier collection |
| `customer_info_changed` | `data: Dictionary` | On customer update |
| `customer_info` | `data: Dictionary` | Customer info fetch result |
| `purchase_result` | `data: Dictionary` | On purchase finish |
| `offerings` | `data: Dictionary` | Offerings received |
| `products` | `data: Dictionary` | Products received |
| `login_finished` | `data: Dictionary` | Login status |
| `logout_finished` | `data: Dictionary` | Logout |
| `customer_request_cancelled` | `method: String, entitlement_id: String, reason: String` | Account changed during a subscriber or entitlement check |
| `subscriber` | `value: bool` | Subscription flag |
| `entitlement` | `id, active` | Entitlement result |
| `verified_entitlement` | `entitlement_id: String, active: bool, verification: String` | Trusted entitlement result |
| `paywall_result` | `data: Dictionary` | Paywall close |
| `restore_finished` | `data: Dictionary` | Restore result |
| `ad_tracking_error` | `data: Dictionary` | Invalid ad tracking payload |

## FAQ

**Q: Do I need separate keys for Android/iOS?**  
Yes — use `appl_` for iOS and `goog_` for Android.

## Regression tests

Run from the repository root with a C++17 compiler, JDK 17, the Android SDK and Godot 4.8. These tests simulate account changes, out-of-order responses, expiration and network failures using the production snapshot stores and policy functions. CI runs these checks on pushes and pull requests. The Android tests also check ad payload validation and product matching. The Godot tests check Android SDK version warnings and simulate sample signal delivery.

```sh
(cd source/android/revenue_cat && ./gradlew testDebugUnitTest)
mkdir -p build
c++ -std=c++17 tests/customer_info_policy_test.cpp -o build/customer_info_policy_test
./build/customer_info_policy_test
godot --headless --path . --script tests/export_version_test.gd
godot --headless --path . --script tests/sample_signals_test.gd
```

## Contributing

Contributions are welcome! Here's how you can help:

1. **Report bugs**: Open an issue with reproduction steps
2. **Request features**: Suggest new features or improvements
3. **Submit PRs**: 
   - Follow existing code style
   - Test on both iOS and Android
   - Update documentation as needed

### Project Conventions

- **iOS**: Objective-C++ for Godot integration
- **Android**: Kotlin for plugin implementation
- **Naming**: `GodotxRevenueCat` for singleton names
- **Signals**: Use snake_case (e.g., `purchase_result`, `initialized`)
- **Methods**: Use snake_case following GDScript conventions

## Screenshot

<img width="300" src="extras/images/screenshot.png" alt="Screenshot">

## License

MIT License - See [LICENSE](LICENSE)

## Support

- **Issues**: [GitHub Issues](https://github.com/paulocoutinhox/godot-revenuecat/issues)
- **Discussions**: [GitHub Discussions](https://github.com/paulocoutinhox/godot-revenuecat/discussions)

Made with ❤️ by [Paulo Coutinho](https://github.com/paulocoutinhox)
