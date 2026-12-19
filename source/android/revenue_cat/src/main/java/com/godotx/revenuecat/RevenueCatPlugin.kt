package com.godotx.revenuecat

import android.app.Activity
import android.util.Log
import androidx.core.content.ContextCompat
import com.revenuecat.purchases.CacheFetchPolicy
import com.revenuecat.purchases.CustomerInfo
import com.revenuecat.purchases.DeviceIdentifierCollectionMode
import com.revenuecat.purchases.EntitlementInfo
import com.revenuecat.purchases.EntitlementVerificationMode
import com.revenuecat.purchases.LogLevel
import com.revenuecat.purchases.Offering
import com.revenuecat.purchases.Offerings
import com.revenuecat.purchases.Package
import com.revenuecat.purchases.PurchaseParams
import com.revenuecat.purchases.Purchases
import com.revenuecat.purchases.PurchasesConfiguration
import com.revenuecat.purchases.PurchasesError
import com.revenuecat.purchases.PurchasesErrorCode
import com.revenuecat.purchases.VerificationResult
import com.revenuecat.purchases.ads.events.types.AdDisplayedData
import com.revenuecat.purchases.ads.events.types.AdFailedToLoadData
import com.revenuecat.purchases.ads.events.types.AdFormat
import com.revenuecat.purchases.ads.events.types.AdLoadedData
import com.revenuecat.purchases.ads.events.types.AdMediatorName
import com.revenuecat.purchases.ads.events.types.AdOpenedData
import com.revenuecat.purchases.ads.events.types.AdRevenueData
import com.revenuecat.purchases.ads.events.types.AdRevenuePrecision
import com.revenuecat.purchases.getProductsWith
import com.revenuecat.purchases.interfaces.GetStoreProductsCallback
import com.revenuecat.purchases.interfaces.LogInCallback
import com.revenuecat.purchases.interfaces.PurchaseCallback
import com.revenuecat.purchases.interfaces.ReceiveCustomerInfoCallback
import com.revenuecat.purchases.interfaces.ReceiveOfferingsCallback
import com.revenuecat.purchases.interfaces.UpdatedCustomerInfoListener
import com.revenuecat.purchases.models.StoreProduct
import com.revenuecat.purchases.models.StoreTransaction
import com.revenuecat.purchases.restorePurchasesWith
import org.godotengine.godot.Dictionary
import org.godotengine.godot.Godot
import org.godotengine.godot.plugin.GodotPlugin
import org.godotengine.godot.plugin.SignalInfo
import org.godotengine.godot.plugin.UsedByGodot

class RevenueCatPlugin(godot: Godot) : GodotPlugin(godot) {

    companion object {
        private val TAG = RevenueCatPlugin::class.java.simpleName
    }

    private var paywallReceiver: android.content.BroadcastReceiver? = null

    private data class Snapshot(val userId: String, val info: CustomerInfo)

    @Volatile
    private var snapshot: Snapshot? = null

    private val currentCustomerInfo: CustomerInfo?
        get() = snapshot?.takeIf { Purchases.isConfigured && it.userId == Purchases.sharedInstance.appUserID }?.info

    private fun rememberCustomerInfo(info: CustomerInfo) {
        snapshot = Snapshot(Purchases.sharedInstance.appUserID, info)
    }

    // The SDK can deliver a refresh through both the listener and the request callback.
    // Keep the newer snapshot on both paths, including the value sent to Godot.
    private fun applyRefresh(info: CustomerInfo, atStart: CustomerInfo?, cacheOnly: Boolean = false): CustomerInfo {
        val latest = currentCustomerInfo
        if (latest != null) {
            val order = info.requestDate.compareTo(latest.requestDate)
            // Offline timestamps use the device clock, which can run ahead of the server.
            val replacingOffline = latest.entitlements.verification == VerificationResult.VERIFIED_ON_DEVICE &&
                info.entitlements.verification != VerificationResult.VERIFIED_ON_DEVICE
            if ((cacheOnly || latest !== atStart) && order <= 0) return latest
            if (!replacingOffline && order < 0) return latest
        }
        rememberCustomerInfo(info)
        return info
    }

    private fun activeForVerification(entitlement: EntitlementInfo?): Boolean {
        if (entitlement?.isActive != true) return false
        val expiry = entitlement.expirationDate
        return entitlement.verification != VerificationResult.VERIFIED_ON_DEVICE ||
            expiry == null || expiry.time > System.currentTimeMillis()
    }

    override fun getPluginName(): String {
        return "GodotxRevenueCat"
    }

    override fun getPluginSignals(): Set<SignalInfo> {
        return setOf(
            SignalInfo("customer_info_changed", Dictionary::class.java),
            SignalInfo("customer_info", Dictionary::class.java),
            SignalInfo("purchase_result", Dictionary::class.java),
            SignalInfo("offerings", Dictionary::class.java),
            SignalInfo("products", Dictionary::class.java),
            SignalInfo("login_finished", Dictionary::class.java),
            SignalInfo("logout_finished", Dictionary::class.java),
            SignalInfo("subscriber", Boolean::class.javaObjectType),
            SignalInfo("entitlement", String::class.java, Boolean::class.javaObjectType),
            SignalInfo("verified_entitlement", String::class.java, Boolean::class.javaObjectType, String::class.java),
            SignalInfo("paywall_result", Dictionary::class.java),
            SignalInfo("restore_finished", Dictionary::class.java),
            SignalInfo("ad_tracking_error", Dictionary::class.java)
        )
    }

    private fun act(): Activity? {
        val a = activity
        if (a == null) {
            Log.e(TAG, "Activity is null")
        }
        return a
    }

    private fun dictOf(vararg pairs: Pair<String, Any?>): Dictionary {
        val d = Dictionary()
        for ((k, v) in pairs) {
            d[k] = v ?: ""
        }
        return d
    }

    private data class CommonAdData(
        val networkName: String?,
        val mediatorName: AdMediatorName,
        val adFormat: AdFormat,
        val placement: String?,
        val adUnitId: String,
        val impressionId: String
    )

    private inner class AdPayloadReader(private val method: String, private val data: Dictionary) {
        var valid: Boolean = true
            private set

        private fun fail(field: String, error: String) {
            valid = false
            emitAdTrackingError(method, field, error)
        }

        fun requiredString(key: String): String? {
            val value = data[key]
            if (value == null) {
                fail(key, "required")
                return null
            }
            if (value !is String) {
                fail(key, "invalid_type")
                return null
            }
            val trimmed = value.trim()
            if (trimmed.isEmpty()) {
                fail(key, "required")
                return null
            }
            return trimmed
        }

        fun optionalString(key: String): String? {
            if (!data.containsKey(key)) {
                return null
            }
            val value = data[key] ?: return null
            if (value !is String) {
                fail(key, "invalid_type")
                return null
            }
            return value.trim().takeIf { it.isNotEmpty() }
        }

        fun requiredLong(key: String): Long? {
            val value = data[key]
            if (value == null) {
                fail(key, "required_number")
                return null
            }
            val parsed = parseStrictLong(value)
            if (parsed == null) {
                fail(key, "invalid_number")
                return null
            }
            return parsed
        }

        fun optionalInt(key: String): Int? {
            if (!data.containsKey(key)) {
                return null
            }
            val value = data[key] ?: return null
            val parsed = parseStrictLong(value)
            if (parsed == null || parsed < Int.MIN_VALUE.toLong() || parsed > Int.MAX_VALUE.toLong()) {
                fail(key, "invalid_number")
                return null
            }
            return parsed.toInt()
        }
    }

    private fun parseStrictLong(value: Any): Long? {
        return when (value) {
            is Int -> value.toLong()
            is Long -> value
            is Short -> value.toLong()
            is Byte -> value.toLong()
            is Float -> parseStrictDouble(value.toDouble())
            is Double -> parseStrictDouble(value)
            is String -> value.trim().toLongOrNull()
            else -> null
        }
    }

    private fun parseStrictDouble(value: Double): Long? {
        if (!value.isFinite() || Math.floor(value) != value) {
            return null
        }
        if (value < Long.MIN_VALUE.toDouble() || value >= 9.223372036854776E18) {
            return null
        }
        return value.toLong()
    }

    private fun emitAdTrackingError(method: String, field: String, error: String) {
        emitOnMain(
            "ad_tracking_error",
            dictOf("method" to method, "field" to field, "error" to error)
        )
    }

    private fun parseMediatorName(value: String): AdMediatorName {
        val trimmed = value.trim()
        return when (trimmed.lowercase().replace("-", "_")) {
            "ad_mob", "admob", "google_admob" -> AdMediatorName.AD_MOB
            "app_lovin", "applovin", "app_lovin_max", "applovin_max" -> AdMediatorName.APP_LOVIN
            "level_play", "levelplay", "ironsource_levelplay" -> AdMediatorName.LEVEL_PLAY
            else -> AdMediatorName.fromString(trimmed)
        }
    }

    private fun parseAdFormat(value: String): AdFormat {
        val trimmed = value.trim()
        return when (trimmed.lowercase().replace("-", "_")) {
            "banner" -> AdFormat.BANNER
            "interstitial" -> AdFormat.INTERSTITIAL
            "rewarded" -> AdFormat.REWARDED
            "rewarded_interstitial" -> AdFormat.REWARDED_INTERSTITIAL
            "native" -> AdFormat.NATIVE
            "app_open" -> AdFormat.APP_OPEN
            "other" -> AdFormat.OTHER
            else -> AdFormat.fromString(trimmed)
        }
    }

    private fun parseRevenuePrecision(value: String): AdRevenuePrecision {
        val trimmed = value.trim()
        return when (trimmed.lowercase().replace("-", "_")) {
            "exact" -> AdRevenuePrecision.EXACT
            "estimated" -> AdRevenuePrecision.ESTIMATED
            "publisher_defined", "publisherdefined" -> AdRevenuePrecision.PUBLISHER_DEFINED
            "unknown" -> AdRevenuePrecision.UNKNOWN
            else -> AdRevenuePrecision.fromString(trimmed)
        }
    }

    private fun commonAdData(
        reader: AdPayloadReader,
        requireImpressionId: Boolean
    ): CommonAdData? {
        val mediatorName = reader.requiredString("mediator_name") ?: return null
        val adFormat = parseAdFormat(reader.requiredString("ad_format") ?: return null)
        val adUnitId = reader.requiredString("ad_unit_id") ?: return null
        val impressionId = if (requireImpressionId) {
            reader.requiredString("impression_id") ?: return null
        } else {
            reader.optionalString("impression_id") ?: ""
        }
        val networkName = reader.optionalString("network_name")
        val placement = reader.optionalString("placement")
        if (!reader.valid) {
            return null
        }

        return CommonAdData(
            networkName = networkName,
            mediatorName = parseMediatorName(mediatorName),
            adFormat = adFormat,
            placement = placement,
            adUnitId = adUnitId,
            impressionId = impressionId
        )
    }

    private fun customerInfoDict(info: CustomerInfo): Dictionary {
        val d = Dictionary()
        d["active_entitlements"] = info.entitlements.active.size
        // Must stay String[]: Godot's JNI bridge converts it to PackedStringArray, a List would reach GDScript as an opaque JavaObject.
        d["active_ids"] = info.entitlements.active.keys.toTypedArray()
        addPrimaryEntitlementFields(d, info)
        return d
    }

    private fun verificationString(verification: VerificationResult): String {
        return when (verification) {
            VerificationResult.VERIFIED -> "verified"
            VerificationResult.VERIFIED_ON_DEVICE -> "verified_on_device"
            VerificationResult.FAILED -> "failed"
            VerificationResult.NOT_REQUESTED -> "not_requested"
        }
    }

    private fun isVerified(verification: VerificationResult): Boolean {
        return verification == VerificationResult.VERIFIED || verification == VerificationResult.VERIFIED_ON_DEVICE
    }

    private fun addPrimaryEntitlementFields(result: Dictionary, info: CustomerInfo?, productId: String = "") {
        val entitlements = info?.entitlements?.all ?: return
        if (entitlements.isEmpty()) {
            return
        }

        val sorted = entitlements.entries.sortedBy { it.key }
        val matching = if (productId.isNotEmpty()) {
            sorted.firstOrNull { it.value.productIdentifier == productId }
        } else {
            null
        }
        val chosen = matching
            ?: sorted.firstOrNull { it.value.isActive }
            ?: sorted.firstOrNull()
        if (chosen == null) {
            return
        }

        result["entitlement_id"] = chosen.key
        result["active"] = activeForVerification(chosen.value)
        result["verification"] = verificationString(chosen.value.verification)
    }

    private fun emitVerifiedEntitlements(info: CustomerInfo) {
        val sorted = info.entitlements.all.entries.sortedBy { it.key }
        for ((entitlementId, entitlement) in sorted) {
            emitOnMain(
                "verified_entitlement",
                entitlementId,
                activeForVerification(entitlement),
                verificationString(entitlement.verification)
            )
        }
    }

    private fun emitOnMain(name: String, vararg args: Any?) {
        val a = act()
        if (a == null) {
            emitSignal(name, *args)
            return
        }

        a.runOnUiThread {
            emitSignal(name, *args)
        }
    }

    @UsedByGodot
    fun initialize(api_key: String, user_id: String, debug: Boolean) {
        val a = act() ?: return

        if (paywallReceiver == null) {
            // create the receiver
            paywallReceiver = object : android.content.BroadcastReceiver() {
                override fun onReceive(
                    context: android.content.Context?,
                    intent: android.content.Intent?
                ) {
                    val status = intent?.getStringExtra("status") ?: "unknown"
                    val reason = intent?.getStringExtra("reason") ?: ""

                    val d = Dictionary()
                    d["status"] = status
                    if (reason.isNotEmpty()) {
                        d["reason"] = reason
                    }

                    emitOnMain("paywall_result", d)
                }
            }

            // register the receiver
            val filter = android.content.IntentFilter("RC_PAYWALL_RESULT")
            ContextCompat.registerReceiver(
                a,
                paywallReceiver,
                filter,
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
        }

        // initialize the sdk
        Purchases.logLevel = if (debug) LogLevel.DEBUG else LogLevel.ERROR

        val builder = PurchasesConfiguration.Builder(a, api_key)
        if (user_id.isNotEmpty()) {
            builder.appUserID(user_id)
        }
        builder.entitlementVerificationMode(EntitlementVerificationMode.INFORMATIONAL)

        builder.deviceIdentifierCollectionMode(DeviceIdentifierCollectionMode.MANUAL_ONLY)
        snapshot = null
        val purchases = Purchases.configure(builder.build())

        purchases.updatedCustomerInfoListener =
            UpdatedCustomerInfoListener { customerInfo ->
                if (purchases !== Purchases.sharedInstance ||
                    applyRefresh(customerInfo, currentCustomerInfo) !== customerInfo) return@UpdatedCustomerInfoListener
                emitOnMain("customer_info_changed", customerInfoDict(customerInfo))
                emitVerifiedEntitlements(customerInfo)
            }

        get_customer_info()
    }

    @UsedByGodot
    fun set_attributes(attributes: Dictionary) {
        if (!Purchases.isConfigured) {
            return
        }
        val map = HashMap<String, String>()
        for ((key, value) in attributes) {
            if (value is String) {
                map[key] = value
            }
        }
        Purchases.sharedInstance.setAttributes(map)
    }

    private fun fetchCustomerInfo(
        policy: CacheFetchPolicy,
        onFailure: (PurchasesError) -> Unit,
        onSuccess: (CustomerInfo) -> Unit
    ) {
        val purchases = Purchases.sharedInstance
        val userId = purchases.appUserID
        val atStart = currentCustomerInfo
        fun isCurrentUser() = Purchases.isConfigured && purchases === Purchases.sharedInstance &&
            purchases.appUserID == userId

        fun fetch(fetchPolicy: CacheFetchPolicy) {
            purchases.getCustomerInfo(fetchPolicy, object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    if (!isCurrentUser()) return
                    val latest = currentCustomerInfo
                    if (latest != null && latest !== atStart) {
                        onSuccess(latest)
                    } else if (fetchPolicy == CacheFetchPolicy.FETCH_CURRENT && error.code == PurchasesErrorCode.NetworkError) {
                        // CACHE_ONLY checks RevenueCat's in-memory offline result before disk.
                        fetch(CacheFetchPolicy.CACHE_ONLY)
                    } else {
                        onFailure(error)
                    }
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    if (!isCurrentUser()) return
                    onSuccess(applyRefresh(customerInfo, atStart, fetchPolicy == CacheFetchPolicy.CACHE_ONLY))
                }
            })
        }

        fetch(policy)
    }

    @UsedByGodot
    fun get_customer_info() {
        fetchCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            onFailure = { emitOnMain("customer_info", dictOf("error" to it.message)) }
        ) { info ->
            emitOnMain("customer_info", customerInfoDict(info))
            emitVerifiedEntitlements(info)
        }
    }

    @UsedByGodot
    fun purchase(pid: String) {
        val a = act()
        if (a == null) {
            emitPurchaseResult(false, 0, "activity_null", pid, "")
            return
        }

        Purchases.sharedInstance.getProducts(listOf(pid), object : GetStoreProductsCallback {
            override fun onError(error: PurchasesError) {
                emitPurchaseResult(false, 0, error.message, pid, "")
            }

            override fun onReceived(storeProducts: List<StoreProduct>) {
                if (storeProducts.isEmpty()) {
                    emitPurchaseResult(false, 0, "not_found", pid, "")
                    return
                }

                val params = PurchaseParams.Builder(a, storeProducts.first()).build()
                Purchases.sharedInstance.purchase(params, purchaseCallback(pid))
            }
        })
    }

    private fun purchaseCallback(productId: String) = object : PurchaseCallback {
        override fun onError(error: PurchasesError, userCancelled: Boolean) {
            emitPurchaseResult(userCancelled, 0, error.message, productId, "")
        }

        override fun onCompleted(storeTransaction: StoreTransaction, customerInfo: CustomerInfo) {
            rememberCustomerInfo(customerInfo)
            emitPurchaseResult(
                false,
                customerInfo.entitlements.active.size,
                "",
                productId,
                storeTransaction.orderId ?: "",
                customerInfo
            )
        }
    }

    private fun emitPurchaseResult(
        cancelled: Boolean,
        entitlements: Int,
        error: String,
        productId: String,
        transactionId: String,
        customerInfo: CustomerInfo? = null
    ) {
        val d = Dictionary()
        d["cancelled"] = cancelled
        d["active_entitlements"] = entitlements
        d["error"] = error
        d["product_id"] = productId
        d["transaction_id"] = transactionId
        val appliedInfo = if (!cancelled && error.isEmpty()) customerInfo else null
        if (appliedInfo != null) {
            addPrimaryEntitlementFields(d, appliedInfo, productId)
        }
        emitOnMain("purchase_result", d)
        if (appliedInfo != null) {
            emitVerifiedEntitlements(appliedInfo)
        }
    }

    @UsedByGodot
    fun purchase_package(offering_id: String, package_id: String) {
        val a = act()
        if (a == null) {
            emitPurchaseResult(false, 0, "activity_null", "", "")
            return
        }

        Purchases.sharedInstance.getOfferings(object : ReceiveOfferingsCallback {
            override fun onError(error: PurchasesError) {
                emitPurchaseResult(false, 0, error.message, "", "")
            }

            override fun onReceived(offerings: Offerings) {
                val offering =
                    if (offering_id.isNotEmpty()) offerings.all[offering_id] else offerings.current

                if (offering == null) {
                    emitPurchaseResult(false, 0, "offering_not_found", "", "")
                    return
                }

                val pkg = offering.availablePackages.firstOrNull { it.identifier == package_id }

                if (pkg == null) {
                    emitPurchaseResult(false, 0, "package_not_found", "", "")
                    return
                }

                // Purchasing the Package (not a re-resolved product id) is what carries the
                // Google Play base plan / subscriptionOption that purchase(String) cannot express.
                val params = PurchaseParams.Builder(a, pkg).build()

                Purchases.sharedInstance.purchase(params, purchaseCallback(pkg.product.id))
            }
        })
    }

    @UsedByGodot
    fun track_ad_loaded(data: Dictionary) {
        val reader = AdPayloadReader("track_ad_loaded", data)
        val adData = commonAdData(reader, requireImpressionId = true) ?: return
        if (!Purchases.isConfigured) {
            return
        }

        Purchases.sharedInstance.adTracker.trackAdLoaded(
            AdLoadedData(
                networkName = adData.networkName,
                mediatorName = adData.mediatorName,
                adFormat = adData.adFormat,
                placement = adData.placement,
                adUnitId = adData.adUnitId,
                impressionId = adData.impressionId
            )
        )
    }

    @UsedByGodot
    fun track_ad_displayed(data: Dictionary) {
        val reader = AdPayloadReader("track_ad_displayed", data)
        val adData = commonAdData(reader, requireImpressionId = true) ?: return
        if (!Purchases.isConfigured) {
            return
        }

        Purchases.sharedInstance.adTracker.trackAdDisplayed(
            AdDisplayedData(
                networkName = adData.networkName,
                mediatorName = adData.mediatorName,
                adFormat = adData.adFormat,
                placement = adData.placement,
                adUnitId = adData.adUnitId,
                impressionId = adData.impressionId
            )
        )
    }

    @UsedByGodot
    fun track_ad_opened(data: Dictionary) {
        val reader = AdPayloadReader("track_ad_opened", data)
        val adData = commonAdData(reader, requireImpressionId = true) ?: return
        if (!Purchases.isConfigured) {
            return
        }

        Purchases.sharedInstance.adTracker.trackAdOpened(
            AdOpenedData(
                networkName = adData.networkName,
                mediatorName = adData.mediatorName,
                adFormat = adData.adFormat,
                placement = adData.placement,
                adUnitId = adData.adUnitId,
                impressionId = adData.impressionId
            )
        )
    }

    @UsedByGodot
    fun track_ad_revenue(data: Dictionary) {
        val reader = AdPayloadReader("track_ad_revenue", data)
        val adData = commonAdData(reader, requireImpressionId = true) ?: return
        val revenueMicros = reader.requiredLong("revenue_micros") ?: return
        val currency = reader.requiredString("currency") ?: return
        val precisionValue = reader.optionalString("precision")
        if (!reader.valid) {
            return
        }
        val precision = precisionValue?.let { parseRevenuePrecision(it) } ?: AdRevenuePrecision.UNKNOWN
        if (!Purchases.isConfigured) {
            return
        }

        Purchases.sharedInstance.adTracker.trackAdRevenue(
            AdRevenueData(
                networkName = adData.networkName,
                mediatorName = adData.mediatorName,
                adFormat = adData.adFormat,
                placement = adData.placement,
                adUnitId = adData.adUnitId,
                impressionId = adData.impressionId,
                revenueMicros = revenueMicros,
                currency = currency,
                precision = precision
            )
        )
    }

    @UsedByGodot
    fun track_ad_failed_to_load(data: Dictionary) {
        val reader = AdPayloadReader("track_ad_failed_to_load", data)
        val adData = commonAdData(reader, requireImpressionId = false) ?: return
        val mediatorErrorCode = reader.optionalInt("mediator_error_code")
        if (!reader.valid) {
            return
        }
        if (!Purchases.isConfigured) {
            return
        }

        Purchases.sharedInstance.adTracker.trackAdFailedToLoad(
            AdFailedToLoadData(
                mediatorName = adData.mediatorName,
                adFormat = adData.adFormat,
                placement = adData.placement,
                adUnitId = adData.adUnitId,
                mediatorErrorCode = mediatorErrorCode
            )
        )
    }

    private fun emitRestoreFinished(
        success: Boolean,
        entitlements: Int,
        error: String,
        customerInfo: CustomerInfo? = null
    ) {
        val d = dictOf(
            "success" to success,
            "restored" to (entitlements > 0),
            "active_entitlements" to entitlements,
            "error" to error
        )
        val appliedInfo = if (success) customerInfo else null
        if (appliedInfo != null) {
            addPrimaryEntitlementFields(d, appliedInfo)
        }
        emitOnMain("restore_finished", d)
        if (appliedInfo != null) {
            emitVerifiedEntitlements(appliedInfo)
        }
    }

    @UsedByGodot
    fun restore_purchases() {
        Purchases.sharedInstance.restorePurchasesWith(
            onError = { error ->
                emitRestoreFinished(false, 0, error.message)
            },
            onSuccess = { customerInfo ->
                rememberCustomerInfo(customerInfo)
                emitRestoreFinished(true, customerInfo.entitlements.active.size, "", customerInfo)
            }
        )
    }

    private fun productDict(product: StoreProduct): Dictionary {
        return Dictionary().apply {
            this["id"] = product.id
            this["title"] = product.title
            this["description"] = product.description
            this["price"] = product.price.formatted
            this["amount"] = product.price.amountMicros / 1_000_000.0
            this["currency"] = product.price.currencyCode
        }
    }

    private fun packageDict(pkg: Package): Dictionary {
        return Dictionary().apply {
            this["identifier"] = pkg.identifier
            this["package_type"] = pkg.packageType.name
            this["product"] = productDict(pkg.product)
        }
    }

    // Object[], never ArrayList and never Array<Dictionary>: Godot's JNI
    // (jni_utils.cpp _jobject_to_variant) matches exactly "[Ljava.lang.Object;" to build a
    // Godot Array, recursing into each element. Anything else reaches GDScript as an opaque
    // JavaObject. Same constraint fetch_products is written against.
    private fun packagesArray(packages: List<Package>): Array<Any> {
        return Array<Any>(packages.size) { index -> packageDict(packages[index]) }
    }

    private fun offeringsArray(offerings: List<Offering>): Array<Any> {
        return Array<Any>(offerings.size) { index ->
            Dictionary().apply {
                this["identifier"] = offerings[index].identifier
                this["packages"] = packagesArray(offerings[index].availablePackages)
            }
        }
    }

    @UsedByGodot
    fun fetch_offerings() {
        Purchases.sharedInstance.getOfferings(
            object : ReceiveOfferingsCallback {
                override fun onError(error: PurchasesError) {
                    val result = Dictionary()
                    result["error"] = error.message
                    result["identifier"] = ""
                    result["packages"] = emptyArray<Any>()
                    result["offerings"] = emptyArray<Any>()
                    emitOnMain("offerings", result)
                }

                override fun onReceived(offerings: Offerings) {
                    val current = offerings.current

                    val result = Dictionary()
                    result["error"] = ""
                    result["identifier"] = current?.identifier ?: ""
                    result["packages"] = packagesArray(current?.availablePackages ?: emptyList())
                    result["offerings"] = offeringsArray(offerings.all.values.toList())
                    emitOnMain("offerings", result)
                }
            }
        )
    }

    @UsedByGodot
    fun fetch_products(ids: Array<String>) {
        Purchases.sharedInstance.getProductsWith(
            productIds = ids.toList(),

            onError = { error ->
                val result = Dictionary()
                result["products"] = emptyArray<Any>()
                result["error"] = error.message
                emitOnMain("products", result)
            },

            onGetStoreProducts = { products ->
                val arr = Array<Any>(products.size) { index ->
                    val p = products[index]

                    Dictionary().apply {
                        this["id"] = p.id
                        this["title"] = p.title
                        this["description"] = p.description
                        this["price"] = p.price.formatted
                        this["amount"] = p.price.amountMicros / 1_000_000.0
                    }
                }

                val result = Dictionary()
                result["products"] = arr
                result["error"] = ""
                emitOnMain("products", result)
            }
        )
    }

    @UsedByGodot
    fun login(user_id: String) {
        Purchases.sharedInstance.logIn(
            user_id,
            object : LogInCallback {

                override fun onError(error: PurchasesError) {
                    emitOnMain(
                        "login_finished",
                        dictOf("success" to false, "error" to error.message)
                    )
                }

                override fun onReceived(customerInfo: CustomerInfo, created: Boolean) {
                    rememberCustomerInfo(customerInfo)
                    emitOnMain(
                        "login_finished",
                        dictOf(
                            "success" to true,
                            "created" to created,
                            "active_entitlements" to customerInfo.entitlements.active.size
                        )
                    )
                    emitVerifiedEntitlements(customerInfo)
                }
            }
        )
    }

    @UsedByGodot
    fun logout() {
        Purchases.sharedInstance.logOut(
            object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    emitOnMain(
                        "logout_finished",
                        dictOf("success" to false, "error" to error.message)
                    )
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    rememberCustomerInfo(customerInfo)
                    emitOnMain(
                        "logout_finished",
                        dictOf(
                            "success" to true,
                            "active_entitlements" to customerInfo.entitlements.active.size
                        )
                    )
                    emitVerifiedEntitlements(customerInfo)
                }
            }
        )
    }

    @UsedByGodot
    fun is_subscriber() {
        fetchCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            onFailure = { emitOnMain("subscriber", false) }
        ) { info -> emitOnMain("subscriber", info.entitlements.active.isNotEmpty()) }
    }

    @UsedByGodot
    fun check_entitlement(entitlement_id: String) {
        fetchCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            onFailure = { emitOnMain("entitlement", entitlement_id, false) }
        ) { info -> emitOnMain("entitlement", entitlement_id, info.entitlements[entitlement_id]?.isActive == true) }
    }

    @UsedByGodot
    fun has_entitlement(entitlement_id: String): Boolean {
        val info = currentCustomerInfo ?: return false
        val ent = info.entitlements[entitlement_id]
        return ent?.isActive == true
    }

    @UsedByGodot
    fun check_verified_entitlement(entitlement_id: String) {
        if (!Purchases.isConfigured) {
            emitOnMain("verified_entitlement", entitlement_id, false, "not_requested")
            return
        }

        fetchCustomerInfo(
            CacheFetchPolicy.FETCH_CURRENT,
            onFailure = { emitOnMain("verified_entitlement", entitlement_id, false, "not_requested") }
        ) { info ->
            val entitlement = info.entitlements[entitlement_id]
            val verification = entitlement?.let { verificationString(it.verification) } ?: "not_requested"
            emitOnMain("verified_entitlement", entitlement_id, activeForVerification(entitlement), verification)
        }
    }

    @UsedByGodot
    fun has_verified_entitlement(entitlement_id: String): Boolean {
        val info = currentCustomerInfo ?: return false
        val entitlement = info.entitlements[entitlement_id] ?: return false
        return activeForVerification(entitlement) && isVerified(entitlement.verification)
    }

    @UsedByGodot
    fun present_paywall(offering_id: String) {
        val a = act()

        if (a == null) {
            emitOnMain("paywall_result", dictOf("status" to "error", "reason" to "activity_null"))
            return
        }

        val intent = android.content.Intent(a, RCProxyActivity::class.java)
        intent.putExtra("offering_id", offering_id)

        a.startActivity(intent)
    }

    override fun onMainDestroy() {
        super.onMainDestroy()

        val a = act()
        if (a != null && paywallReceiver != null) {
            a.unregisterReceiver(paywallReceiver)
            paywallReceiver = null
        }
    }
}
