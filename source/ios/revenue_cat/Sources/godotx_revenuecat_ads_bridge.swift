import Foundation
import RevenueCat

@objc(GodotxRevenueCatAdsBridge)
public final class GodotxRevenueCatAdsBridge: NSObject {

    private static func normalize(_ value: String) -> String {
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
    }

    private static func parseMediatorName(_ value: String) -> MediatorName {
        switch normalize(value) {
        case "ad_mob", "admob", "google_admob":
            return .adMob
        case "app_lovin", "applovin", "app_lovin_max", "applovin_max":
            return .appLovin
        case "level_play", "levelplay", "ironsource_levelplay":
            return MediatorName(rawValue: "LevelPlay")
        default:
            return MediatorName(rawValue: value)
        }
    }

    private static func parseAdFormat(_ value: String) -> AdFormat {
        switch normalize(value) {
        case "banner":
            return .banner
        case "interstitial":
            return .interstitial
        case "rewarded":
            return .rewarded
        case "rewarded_interstitial":
            return .rewardedInterstitial
        case "native":
            return .native
        case "app_open":
            return .appOpen
        case "other":
            return .other
        default:
            return AdFormat(rawValue: value)
        }
    }

    private static func parseRevenuePrecision(_ value: String) -> AdRevenue.Precision {
        switch normalize(value) {
        case "exact":
            return .exact
        case "estimated":
            return .estimated
        case "publisher_defined", "publisherdefined":
            return .publisherDefined
        case "unknown":
            return .unknown
        default:
            return AdRevenue.Precision(rawValue: value)
        }
    }

    @objc(trackAdLoadedWithNetworkName:mediatorName:adFormat:placement:adUnitId:impressionId:)
    public static func trackAdLoaded(
        networkName: String?,
        mediatorName: String,
        adFormat: String,
        placement: String?,
        adUnitId: String,
        impressionId: String
    ) {
        guard Purchases.isConfigured else { return }
        let event = AdLoaded(
            networkName: networkName,
            mediatorName: parseMediatorName(mediatorName),
            adFormat: parseAdFormat(adFormat),
            placement: placement,
            adUnitId: adUnitId,
            impressionId: impressionId
        )
        Purchases.shared.adTracker.trackAdLoaded(event)
    }

    @objc(trackAdDisplayedWithNetworkName:mediatorName:adFormat:placement:adUnitId:impressionId:)
    public static func trackAdDisplayed(
        networkName: String?,
        mediatorName: String,
        adFormat: String,
        placement: String?,
        adUnitId: String,
        impressionId: String
    ) {
        guard Purchases.isConfigured else { return }
        let event = AdDisplayed(
            networkName: networkName,
            mediatorName: parseMediatorName(mediatorName),
            adFormat: parseAdFormat(adFormat),
            placement: placement,
            adUnitId: adUnitId,
            impressionId: impressionId
        )
        Purchases.shared.adTracker.trackAdDisplayed(event)
    }

    @objc(trackAdOpenedWithNetworkName:mediatorName:adFormat:placement:adUnitId:impressionId:)
    public static func trackAdOpened(
        networkName: String?,
        mediatorName: String,
        adFormat: String,
        placement: String?,
        adUnitId: String,
        impressionId: String
    ) {
        guard Purchases.isConfigured else { return }
        let event = AdOpened(
            networkName: networkName,
            mediatorName: parseMediatorName(mediatorName),
            adFormat: parseAdFormat(adFormat),
            placement: placement,
            adUnitId: adUnitId,
            impressionId: impressionId
        )
        Purchases.shared.adTracker.trackAdOpened(event)
    }

    @objc(trackAdRevenueWithNetworkName:mediatorName:adFormat:placement:adUnitId:impressionId:revenueMicros:currency:precision:)
    public static func trackAdRevenue(
        networkName: String?,
        mediatorName: String,
        adFormat: String,
        placement: String?,
        adUnitId: String,
        impressionId: String,
        revenueMicros: Int64,
        currency: String,
        precision: String
    ) {
        guard Purchases.isConfigured else { return }
        let event = AdRevenue(
            networkName: networkName,
            mediatorName: parseMediatorName(mediatorName),
            adFormat: parseAdFormat(adFormat),
            placement: placement,
            adUnitId: adUnitId,
            impressionId: impressionId,
            revenueMicros: Int(revenueMicros),
            currency: currency,
            precision: parseRevenuePrecision(precision)
        )
        Purchases.shared.adTracker.trackAdRevenue(event)
    }

    @objc(trackAdFailedToLoadWithMediatorName:adFormat:placement:adUnitId:mediatorErrorCode:)
    public static func trackAdFailedToLoad(
        mediatorName: String,
        adFormat: String,
        placement: String?,
        adUnitId: String,
        mediatorErrorCode: NSNumber?
    ) {
        guard Purchases.isConfigured else { return }
        let event = AdFailedToLoad(
            mediatorName: parseMediatorName(mediatorName),
            adFormat: parseAdFormat(adFormat),
            placement: placement,
            adUnitId: adUnitId,
            mediatorErrorCode: mediatorErrorCode.map { Int($0.intValue) }
        )
        Purchases.shared.adTracker.trackAdFailedToLoad(event)
    }

}
