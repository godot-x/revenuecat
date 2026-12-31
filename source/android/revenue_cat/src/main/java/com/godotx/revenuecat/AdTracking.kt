package com.godotx.revenuecat

import com.revenuecat.purchases.Purchases
import com.revenuecat.purchases.ads.events.types.AdDisplayedData
import com.revenuecat.purchases.ads.events.types.AdFailedToLoadData
import com.revenuecat.purchases.ads.events.types.AdFormat
import com.revenuecat.purchases.ads.events.types.AdLoadedData
import com.revenuecat.purchases.ads.events.types.AdMediatorName
import com.revenuecat.purchases.ads.events.types.AdOpenedData
import com.revenuecat.purchases.ads.events.types.AdRevenueData
import com.revenuecat.purchases.ads.events.types.AdRevenuePrecision
import org.godotengine.godot.Dictionary

internal class AdTracking(private val emitAdTrackingError: (String, String, String) -> Unit) {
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

    fun trackAdLoaded(data: Dictionary) {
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

    fun trackAdDisplayed(data: Dictionary) {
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

    fun trackAdOpened(data: Dictionary) {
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

    fun trackAdRevenue(data: Dictionary) {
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

    fun trackAdFailedToLoad(data: Dictionary) {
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
}
