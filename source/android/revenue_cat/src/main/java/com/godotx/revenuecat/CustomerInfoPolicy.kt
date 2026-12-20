package com.godotx.revenuecat

import java.util.concurrent.atomic.AtomicLong

internal class SnapshotStore<T : Any>(
    private val compare: (T, T) -> Int,
    private val offline: (T) -> Boolean
) {
    private val generation = AtomicLong()
    @Volatile private var snapshot: Pair<String, T>? = null

    fun begin() = generation.get()
    fun invalidate() = generation.incrementAndGet()
    fun accepts(token: Long, sameSdk: Boolean, sameUser: Boolean) =
        CustomerInfoPolicy.current(token, begin(), sameSdk, sameUser)

    fun read(user: String) = snapshot?.takeIf { it.first == user }?.second
    fun clear() { snapshot = null }
    fun set(info: T, user: String) { snapshot = user to info }

    inner class Refresh(private val user: String) {
        private val token = begin()
        private val started = read(user)
        private var cacheOnly = false

        fun current(sameSdk: Boolean, sameUser: Boolean) = accepts(token, sameSdk, sameUser)
        fun receive(info: T) = apply(info, user, started, cacheOnly)
        fun failure(networkError: Boolean): Fallback {
            val latest = read(user)
            val result = CustomerInfoPolicy.fallback(latest != null && latest !== started, networkError && !cacheOnly)
            if (result == Fallback.CACHE) cacheOnly = true
            return result
        }
    }

    private fun apply(info: T, user: String, started: T?, cacheOnly: Boolean = false): T {
        val latest = read(user)
        if (latest != null && CustomerInfoPolicy.keepLatest(
                compare(info, latest), cacheOnly || latest !== started, offline(latest) && !offline(info)
            )) return latest
        set(info, user)
        return info
    }
}

internal enum class Fallback { NONE, MEMORY, CACHE }

internal object CustomerInfoPolicy {
    fun current(started: Long, generation: Long, sameSdk: Boolean, sameUser: Boolean) =
        started == generation && sameSdk && sameUser

    fun keepLatest(order: Int, interveningUpdate: Boolean, replacingOffline: Boolean) =
        (interveningUpdate && order <= 0) || (!replacingOffline && order < 0)

    fun active(sdkActive: Boolean, onDevice: Boolean, expired: Boolean) =
        sdkActive && !(onDevice && expired)

    fun manualCollection(options: Map<*, *>): Boolean? =
        when (options.size) {
            0 -> false
            1 -> options["manual_device_identifier_collection"] as? Boolean
            else -> null
        }

    fun <T> uniqueEntitlementId(
        entries: Map<String, T>, productId: String?,
        plan: (T) -> String? = { null }, product: (T) -> String
    ): String? {
        if (productId == null) return entries.keys.singleOrNull()
        if (productId.isEmpty()) return null
        // Play StoreProduct.id includes the base plan, while EntitlementInfo separates it.
        val id = productId.substringBefore(':')
        val basePlan = productId.substringAfter(':', "")
        return entries.entries.singleOrNull {
            val entitlementPlan = plan(it.value)
            product(it.value) == id &&
                (basePlan.isEmpty() || entitlementPlan == null || entitlementPlan == basePlan)
        }?.key
    }

    fun fallback(interveningUpdate: Boolean, networkError: Boolean) = when {
        interveningUpdate -> Fallback.MEMORY
        // Android CACHE_ONLY includes RevenueCat's in-memory on-device result.
        networkError -> Fallback.CACHE
        else -> Fallback.NONE
    }
}
