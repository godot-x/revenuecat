#pragma once

#include <cstdint>

namespace customer_policy {

inline bool current(uint64_t started, uint64_t generation, bool same_sdk, bool same_user) {
    return started == generation && same_sdk && same_user;
}

inline bool keep_latest(int64_t order, bool intervening_update, bool replacing_offline) {
    return (intervening_update && order <= 0) || (!replacing_offline && order < 0);
}

inline bool active(bool sdk_active, bool on_device, bool expired) {
    return sdk_active && !(on_device && expired);
}

enum class Fallback { none, memory, cache };

inline Fallback fallback(bool intervening_update, bool network_error, bool cached, bool on_device) {
    if (intervening_update) return Fallback::memory;
    if (!network_error) return Fallback::none;
    if (cached) return Fallback::cache;
    // RevenueCat clears the iOS disk cache for on-device verification.
    return on_device ? Fallback::memory : Fallback::none;
}

} // namespace customer_policy
