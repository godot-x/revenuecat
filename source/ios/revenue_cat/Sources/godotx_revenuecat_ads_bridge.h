#ifndef GODOTX_REVENUECAT_ADS_BRIDGE_H
#define GODOTX_REVENUECAT_ADS_BRIDGE_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface GodotxRevenueCatAdsBridge : NSObject

+ (void)trackAdLoadedWithNetworkName:(nullable NSString *)networkName
                        mediatorName:(NSString *)mediatorName
                            adFormat:(NSString *)adFormat
                           placement:(nullable NSString *)placement
                            adUnitId:(NSString *)adUnitId
                        impressionId:(NSString *)impressionId;

+ (void)trackAdDisplayedWithNetworkName:(nullable NSString *)networkName
                           mediatorName:(NSString *)mediatorName
                               adFormat:(NSString *)adFormat
                              placement:(nullable NSString *)placement
                               adUnitId:(NSString *)adUnitId
                           impressionId:(NSString *)impressionId;

+ (void)trackAdOpenedWithNetworkName:(nullable NSString *)networkName
                        mediatorName:(NSString *)mediatorName
                            adFormat:(NSString *)adFormat
                           placement:(nullable NSString *)placement
                            adUnitId:(NSString *)adUnitId
                        impressionId:(NSString *)impressionId;

+ (void)trackAdRevenueWithNetworkName:(nullable NSString *)networkName
                         mediatorName:(NSString *)mediatorName
                             adFormat:(NSString *)adFormat
                            placement:(nullable NSString *)placement
                             adUnitId:(NSString *)adUnitId
                         impressionId:(NSString *)impressionId
                        revenueMicros:(int64_t)revenueMicros
                             currency:(NSString *)currency
                            precision:(NSString *)precision;

+ (void)trackAdFailedToLoadWithMediatorName:(NSString *)mediatorName
                                   adFormat:(NSString *)adFormat
                                  placement:(nullable NSString *)placement
                                   adUnitId:(NSString *)adUnitId
                          mediatorErrorCode:(nullable NSNumber *)mediatorErrorCode;

@end

NS_ASSUME_NONNULL_END

#endif
