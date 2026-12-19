package com.godotx.revenuecat

internal enum class Fallback { NONE, MEMORY, CACHE }

internal object CustomerInfoPolicy {
    fun current(started: Long, generation: Long, sameSdk: Boolean, sameUser: Boolean) =
        started == generation && sameSdk && sameUser

    fun keepLatest(order: Int, interveningUpdate: Boolean, replacingOffline: Boolean) =
        (interveningUpdate && order <= 0) || (!replacingOffline && order < 0)

    fun active(sdkActive: Boolean, onDevice: Boolean, expired: Boolean) =
        sdkActive && !(onDevice && expired)

    fun <T> uniqueEntitlementId(entries: Map<String, T>, productId: String?, product: (T) -> String): String? {
        if (productId == null) return entries.keys.singleOrNull()
        if (productId.isEmpty()) return null
        return entries.entries.singleOrNull { product(it.value) == productId }?.key
    }

    fun fallback(interveningUpdate: Boolean, networkError: Boolean) = when {
        interveningUpdate -> Fallback.MEMORY
        // Android CACHE_ONLY includes RevenueCat's in-memory on-device result.
        networkError -> Fallback.CACHE
        else -> Fallback.NONE
    }
}
