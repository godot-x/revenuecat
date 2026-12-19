package com.godotx.revenuecat

import org.junit.Assert.*
import org.junit.Test

class CustomerInfoPolicyTest {
    @Test fun pendingOperationRequiresSameAccountAndSdk() {
        assertTrue(CustomerInfoPolicy.current(1, 1, true, true))
        assertFalse(CustomerInfoPolicy.current(1, 1, true, false))
        assertFalse(CustomerInfoPolicy.current(1, 1, false, true))
        // The user switched away and back before the purchase completed.
        assertFalse(CustomerInfoPolicy.current(1, 3, true, true))
    }

    @Test fun lateRefreshCannotUndoPurchaseOrRevocation() {
        for (purchased in listOf(true, false)) {
            val stale = !purchased
            for (order in listOf(-1, 0)) {
                val keep = CustomerInfoPolicy.keepLatest(order, interveningUpdate = true, replacingOffline = false)
                assertEquals(purchased, if (keep) purchased else stale)
            }
        }
        assertTrue(CustomerInfoPolicy.keepLatest(-1, false, false))
        assertFalse(CustomerInfoPolicy.keepLatest(1, true, false))
        // A server response can replace an offline result despite device clock skew.
        assertFalse(CustomerInfoPolicy.keepLatest(-1, false, true))
    }

    @Test fun onDeviceExpirationDoesNotOverrideServerGracePeriods() {
        assertTrue(CustomerInfoPolicy.active(true, true, false))
        assertFalse(CustomerInfoPolicy.active(true, true, true))
        assertFalse(CustomerInfoPolicy.active(false, true, false))
        assertTrue(CustomerInfoPolicy.active(true, false, true))
    }

    @Test fun consumablesAndAmbiguousPurchasesHaveNoConvenienceFields() {
        val products = mapOf("premium" to "lifetime", "music" to "music_pack")
        fun selected(id: String?) = CustomerInfoPolicy.uniqueEntitlementId(products, id) { it }
        assertNull(selected("coins"))
        assertNull(selected(""))
        assertNull(selected(null))
        assertEquals("premium", selected("lifetime"))
        assertNull(CustomerInfoPolicy.uniqueEntitlementId(products + ("bonus" to "lifetime"), "lifetime") { it })
        assertEquals("premium", CustomerInfoPolicy.uniqueEntitlementId(mapOf("premium" to "lifetime"), null) { it })
    }

    @Test fun networkFailureUsesSdkCacheOnlyOnce() {
        assertEquals(Fallback.MEMORY, CustomerInfoPolicy.fallback(true, true))
        assertEquals(Fallback.CACHE, CustomerInfoPolicy.fallback(false, true))
        // A cache miss or a verification error must not start another fetch.
        assertEquals(Fallback.NONE, CustomerInfoPolicy.fallback(false, false))
    }
}
