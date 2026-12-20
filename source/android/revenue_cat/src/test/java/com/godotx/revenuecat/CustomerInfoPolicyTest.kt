package com.godotx.revenuecat

import org.junit.Assert.*
import org.junit.Test

class CustomerInfoPolicyTest {
    private data class Info(val date: Int, val active: Boolean, val offline: Boolean = false)
    private val store = SnapshotStore<Info>({ a, b -> a.date.compareTo(b.date) }, { it.offline })

    @Test fun switchingAwayAndBackCancelsPendingCallbacks() {
        val pending = store.Refresh("a")
        assertTrue(pending.current(true, true))
        assertFalse(pending.current(false, true))
        assertFalse(pending.current(true, false))
        store.invalidate()
        store.set(Info(1, true), "b")
        assertNull(store.read("a"))
        store.invalidate()
        val returned = Info(2, false)
        store.set(returned, "a")
        assertFalse(pending.current(true, true))
        assertSame(returned, store.read("a"))
        assertTrue(store.Refresh("a").current(true, true))
    }

    @Test fun lateRefreshCannotUndoPurchaseOrRevocation() {
        for (active in listOf(true, false)) {
            for (date in listOf(1, 2)) {
                store.set(Info(0, !active), "a")
                val pending = store.Refresh("a")
                val update = Info(2, active)
                store.Refresh("a").receive(update)
                assertSame(update, (pending.failure(true) as Fallback.Memory).info)
                assertSame(update, pending.receive(Info(date, !active)))
                assertSame(update, store.read("a"))
            }
        }
    }

    @Test fun fallbackCarriesTheSnapshotThatWonTheRace() {
        val pending = store.Refresh("a")
        assertEquals(Fallback.Cache, pending.failure(true))
        val purchase = Info(2, true)
        store.Refresh("a").receive(purchase)
        val result = pending.failure(false)
        store.clear()
        assertSame(purchase, (result as Fallback.Memory).info)
    }

    @Test fun serverCanReplaceFastDeviceClockButCacheCannot() {
        val offline = Info(10, true, offline = true)
        store.Refresh("a").receive(offline)
        val pending = store.Refresh("a")
        assertEquals(Fallback.Cache, pending.failure(true))
        assertSame(offline, pending.receive(Info(5, false)))
        val live = Info(6, false)
        assertSame(live, store.Refresh("a").receive(live))
        assertSame(live, store.read("a"))
    }

    @Test fun manualCollectionRequiresAnExactBooleanOption() {
        val key = "manual_device_identifier_collection"
        assertEquals(false, CustomerInfoPolicy.manualCollection(emptyMap<String, Any>()))
        for (value in listOf(true, false)) assertEquals(value, CustomerInfoPolicy.manualCollection(mapOf(key to value)))
        assertNull(CustomerInfoPolicy.manualCollection(mapOf("typo" to true)))
        assertNull(CustomerInfoPolicy.manualCollection(mapOf(key to "true")))
        assertNull(CustomerInfoPolicy.manualCollection(mapOf(key to 1)))
        assertNull(CustomerInfoPolicy.manualCollection(mapOf(key to false, "typo" to true)))
    }

    @Test fun subscriptionMatchesBasePlanWithoutGuessing() {
        val plans = mapOf("basic" to "monthly", "plus" to "yearly")
        fun select(id: String) = CustomerInfoPolicy.uniqueEntitlementId(plans, id, { it }) { "sub" }
        assertEquals("basic", select("sub:monthly"))
        assertNull(select("sub:weekly"))
        assertNull(select("sub"))
        assertNull(select("other:monthly"))
        assertEquals("basic", CustomerInfoPolicy.uniqueEntitlementId(mapOf("basic" to "sub"), "sub:monthly") { it })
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
        val pending = store.Refresh("a")
        assertEquals(Fallback.Cache, pending.failure(true))
        assertEquals(Fallback.None, pending.failure(true))
        assertEquals(Fallback.None, store.Refresh("a").failure(false))
    }
}
