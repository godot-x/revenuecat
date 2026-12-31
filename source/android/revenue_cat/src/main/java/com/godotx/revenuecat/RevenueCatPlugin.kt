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

    private val snapshots = SnapshotStore<CustomerInfo>({ a, b -> a.requestDate.compareTo(b.requestDate) }, { it.entitlements.verification == VerificationResult.VERIFIED_ON_DEVICE })

    private inner class CustomerRequest {
        val purchases = Purchases.sharedInstance
        val userId = purchases.appUserID
        val refresh = snapshots.Refresh(userId)

        fun current() = Purchases.isConfigured && refresh.current(purchases === Purchases.sharedInstance, userId == purchases.appUserID)
    }

    private val currentCustomerInfo: CustomerInfo?
        get() = if (Purchases.isConfigured) snapshots.read(Purchases.sharedInstance.appUserID) else null

    private fun activeForVerification(entitlement: EntitlementInfo?): Boolean {
        if (entitlement == null) return false
        val expiry = entitlement.expirationDate
        val onDevice = entitlement.verification == VerificationResult.VERIFIED_ON_DEVICE
        val expired = expiry != null && expiry.time <= System.currentTimeMillis()
        return CustomerInfoPolicy.active(entitlement.isActive, onDevice, expired)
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
            SignalInfo("initialization_warning", String::class.java),
            SignalInfo("customer_request_cancelled", String::class.java, String::class.java, String::class.java),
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

    private fun customerInfoDict(info: CustomerInfo): Dictionary {
        val d = Dictionary()
        d["active_entitlements"] = info.entitlements.active.size
        // Must stay String[]: Godot's JNI bridge converts it to PackedStringArray, a List would reach GDScript as an opaque JavaObject.
        d["active_ids"] = info.entitlements.active.keys.toTypedArray()
        addEntitlements(d, info)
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

    private fun addEntitlements(result: Dictionary, info: CustomerInfo, productId: String? = null) {
        val all = Dictionary()
        val entries = info.entitlements.all
        for ((id, entitlement) in entries) {
            all[id] = dictOf(
                "active" to activeForVerification(entitlement),
                "verification" to verificationString(entitlement.verification)
            )
        }
        result["entitlements"] = all
        val id = CustomerInfoPolicy.uniqueEntitlementId(entries, productId, { it.productPlanIdentifier }) { it.productIdentifier } ?: return
        val entry = all[id] as Dictionary
        result["entitlement_id"] = id
        result["active"] = entry["active"]
        result["verification"] = entry["verification"]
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
    fun is_configured(): Boolean = Purchases.isConfigured

    @UsedByGodot
    fun initialize(api_key: String, user_id: String, debug: Boolean) {
        initialize_with_options(api_key, user_id, debug, Dictionary())
    }

    @UsedByGodot
    fun initialize_with_options(api_key: String, user_id: String, debug: Boolean, options: Dictionary) {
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

        val manual = CustomerInfoPolicy.manualCollection(options)
        if (manual != false) {
            builder.deviceIdentifierCollectionMode(DeviceIdentifierCollectionMode.MANUAL_ONLY)
        }
        snapshots.invalidate()
        snapshots.clear()
        val purchases = Purchases.configure(builder.build())

        purchases.updatedCustomerInfoListener =
            UpdatedCustomerInfoListener { customerInfo ->
                if (purchases !== Purchases.sharedInstance ||
                    CustomerRequest().refresh.receive(customerInfo) !== customerInfo) return@UpdatedCustomerInfoListener
                emitOnMain("customer_info_changed", customerInfoDict(customerInfo))
                emitVerifiedEntitlements(customerInfo)
            }

        get_customer_info()
        if (manual == null) {
            val message = "RevenueCat expects manual_device_identifier_collection as a bool. Using manual collection."
            Log.e(TAG, message)
            emitOnMain("initialization_warning", message)
        }
    }

    @UsedByGodot
    fun set_attributes(attributes: Dictionary) {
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
        onCancelled: () -> Unit,
        onFailure: (PurchasesError) -> Unit,
        onSuccess: (CustomerInfo) -> Unit
    ) {
        val request = CustomerRequest()
        fun fetch(fetchPolicy: CacheFetchPolicy) {
            request.purchases.getCustomerInfo(fetchPolicy, object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    if (!request.current()) return onCancelled()
                    when (val fallback = request.refresh.failure(
                        fetchPolicy == CacheFetchPolicy.FETCH_CURRENT && error.code == PurchasesErrorCode.NetworkError
                    )) {
                        is Fallback.Memory -> onSuccess(fallback.info)
                        Fallback.Cache -> fetch(CacheFetchPolicy.CACHE_ONLY)
                        Fallback.None -> onFailure(error)
                    }
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    if (!request.current()) return onCancelled()
                    onSuccess(request.refresh.receive(customerInfo))
                }
            })
        }

        fetch(policy)
    }

    @UsedByGodot
    fun get_customer_info() {
        fetchCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            onCancelled = { emitOnMain("customer_info", dictOf("error" to "account_changed")) },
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

        val request = CustomerRequest()
        request.purchases.getProducts(listOf(pid), object : GetStoreProductsCallback {
            override fun onError(error: PurchasesError) {
                if (!request.current()) return emitPurchaseResult(false, 0, "account_changed", pid, "")
                emitPurchaseResult(false, 0, error.message, pid, "")
            }

            override fun onReceived(storeProducts: List<StoreProduct>) {
                if (!request.current()) return emitPurchaseResult(false, 0, "account_changed", pid, "")
                if (storeProducts.isEmpty()) {
                    emitPurchaseResult(false, 0, "not_found", pid, "")
                    return
                }

                val product = storeProducts.first()
                val params = PurchaseParams.Builder(a, product).build()
                // Keep the caller's ID in the result but match the actual Play base plan.
                request.purchases.purchase(params, purchaseCallback(request, pid, product.id))
            }
        })
    }

    private fun purchaseCallback(
        request: CustomerRequest,
        productId: String,
        storeProductId: String = productId
    ) = object : PurchaseCallback {
        override fun onError(error: PurchasesError, userCancelled: Boolean) {
            if (!request.current()) return emitPurchaseResult(false, 0, "account_changed", productId, "")
            emitPurchaseResult(userCancelled, 0, error.message, productId, "")
        }

        override fun onCompleted(storeTransaction: StoreTransaction, customerInfo: CustomerInfo) {
            val transactionId = storeTransaction.orderId ?: ""
            if (!request.current()) return emitPurchaseResult(false, 0, "account_changed", productId, transactionId)
            val info = request.refresh.receive(customerInfo)
            emitPurchaseResult(
                false,
                info.entitlements.active.size,
                "",
                productId,
                transactionId,
                info,
                storeProductId
            )
        }
    }

    private fun emitPurchaseResult(
        cancelled: Boolean,
        entitlements: Int,
        error: String,
        productId: String,
        transactionId: String,
        customerInfo: CustomerInfo? = null,
        storeProductId: String = productId
    ) {
        val d = Dictionary()
        d["cancelled"] = cancelled
        d["active_entitlements"] = entitlements
        d["error"] = error
        d["product_id"] = productId
        d["transaction_id"] = transactionId
        val appliedInfo = if (!cancelled && error.isEmpty()) customerInfo else null
        if (appliedInfo != null) {
            addEntitlements(d, appliedInfo, storeProductId)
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

        val request = CustomerRequest()
        request.purchases.getOfferings(object : ReceiveOfferingsCallback {
            override fun onError(error: PurchasesError) {
                if (!request.current()) return emitPurchaseResult(false, 0, "account_changed", "", "")
                emitPurchaseResult(false, 0, error.message, "", "")
            }

            override fun onReceived(offerings: Offerings) {
                if (!request.current()) return emitPurchaseResult(false, 0, "account_changed", "", "")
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

                request.purchases.purchase(params, purchaseCallback(request, pkg.product.id))
            }
        })
    }

    private val adTracking = AdTracking { method, field, error ->
        emitOnMain("ad_tracking_error", dictOf("method" to method, "field" to field, "error" to error))
    }

    @UsedByGodot
    fun track_ad_loaded(data: Dictionary) = adTracking.trackAdLoaded(data)

    @UsedByGodot
    fun track_ad_displayed(data: Dictionary) = adTracking.trackAdDisplayed(data)

    @UsedByGodot
    fun track_ad_opened(data: Dictionary) = adTracking.trackAdOpened(data)

    @UsedByGodot
    fun track_ad_revenue(data: Dictionary) = adTracking.trackAdRevenue(data)

    @UsedByGodot
    fun track_ad_failed_to_load(data: Dictionary) = adTracking.trackAdFailedToLoad(data)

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
            addEntitlements(d, appliedInfo)
        }
        emitOnMain("restore_finished", d)
        if (appliedInfo != null) {
            emitVerifiedEntitlements(appliedInfo)
        }
    }

    @UsedByGodot
    fun restore_purchases() {
        val request = CustomerRequest()
        request.purchases.restorePurchasesWith(
            onError = { error ->
                emitRestoreFinished(false, 0, if (request.current()) error.message else "account_changed")
            },
            onSuccess = { customerInfo ->
                if (request.current()) {
                    val info = request.refresh.receive(customerInfo)
                    emitRestoreFinished(true, info.entitlements.active.size, "", info)
                } else {
                    emitRestoreFinished(false, 0, "account_changed")
                }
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
                result["error"] = error.message ?: ""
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
        val generation = snapshots.invalidate()
        val purchases = Purchases.sharedInstance
        purchases.logIn(
            user_id,
            object : LogInCallback {

                override fun onError(error: PurchasesError) {
                    if (generation != snapshots.begin() || purchases !== Purchases.sharedInstance) {
                        return emitOnMain("login_finished", dictOf("success" to false, "error" to "account_changed"))
                    }
                    emitOnMain(
                        "login_finished",
                        dictOf("success" to false, "error" to error.message)
                    )
                }

                override fun onReceived(customerInfo: CustomerInfo, created: Boolean) {
                    if (generation != snapshots.begin() || purchases !== Purchases.sharedInstance) {
                        return emitOnMain("login_finished", dictOf("success" to false, "error" to "account_changed"))
                    }
                    snapshots.set(customerInfo, purchases.appUserID)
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
        val generation = snapshots.invalidate()
        val purchases = Purchases.sharedInstance
        purchases.logOut(
            object : ReceiveCustomerInfoCallback {
                override fun onError(error: PurchasesError) {
                    if (generation != snapshots.begin() || purchases !== Purchases.sharedInstance) {
                        return emitOnMain("logout_finished", dictOf("success" to false, "error" to "account_changed"))
                    }
                    emitOnMain(
                        "logout_finished",
                        dictOf("success" to false, "error" to error.message)
                    )
                }

                override fun onReceived(customerInfo: CustomerInfo) {
                    if (generation != snapshots.begin() || purchases !== Purchases.sharedInstance) {
                        return emitOnMain("logout_finished", dictOf("success" to false, "error" to "account_changed"))
                    }
                    snapshots.set(customerInfo, purchases.appUserID)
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
            onCancelled = { emitOnMain("customer_request_cancelled", "is_subscriber", "", "account_changed") },
            onFailure = { emitOnMain("subscriber", false) }
        ) { info -> emitOnMain("subscriber", info.entitlements.active.isNotEmpty()) }
    }

    @UsedByGodot
    fun check_entitlement(entitlement_id: String) {
        fetchCustomerInfo(
            CacheFetchPolicy.CACHED_OR_FETCHED,
            onCancelled = { emitOnMain("customer_request_cancelled", "check_entitlement", entitlement_id, "account_changed") },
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
            onCancelled = { emitOnMain("customer_request_cancelled", "check_verified_entitlement", entitlement_id, "account_changed") },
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
