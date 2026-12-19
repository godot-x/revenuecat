package com.godotx.revenuecat

import org.godotengine.godot.Dictionary
import org.junit.Assert.assertEquals
import org.junit.Test

class AdTrackingTest {
    private val errors = mutableListOf<String>()
    private val ads = AdTracking { method, field, error -> errors.add("$method/$field/$error") }

    private fun payload() = Dictionary().apply {
        put("mediator_name", "google_admob")
        put("ad_format", "banner")
        put("ad_unit_id", "unit")
        put("impression_id", "impression")
    }

    @Test fun allEventsRequireFormat() {
        val missing = payload().apply { remove("ad_format") }
        ads.trackAdLoaded(missing)
        ads.trackAdDisplayed(missing)
        ads.trackAdOpened(missing)
        ads.trackAdRevenue(missing)
        ads.trackAdFailedToLoad(missing)
        val events = listOf("loaded", "displayed", "opened", "revenue", "failed_to_load")
        assertEquals(events.map { "track_ad_$it/ad_format/required" }, errors)
    }

    @Test fun invalidNumbersAreRejectedBeforeSendingEvents() {
        for (value in listOf(1.5, Double.NaN, Double.POSITIVE_INFINITY, Long.MAX_VALUE.toDouble())) {
            ads.trackAdRevenue(payload().apply { put("revenue_micros", value) })
        }
        assertEquals(List(4) { "track_ad_revenue/revenue_micros/invalid_number" }, errors)
        ads.trackAdFailedToLoad(payload().apply {
            remove("impression_id")
            put("mediator_error_code", Long.MAX_VALUE)
        })
        assertEquals("track_ad_failed_to_load/mediator_error_code/invalid_number", errors.last())
    }
}
