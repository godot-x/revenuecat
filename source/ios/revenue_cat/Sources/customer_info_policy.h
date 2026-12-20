#pragma once

#include <atomic>
#include <cstdint>

namespace customer_policy {

inline bool current(uint64_t started, uint64_t generation, bool same_sdk, bool same_user) {
    return started == generation && same_sdk && same_user;
}

inline bool keep_latest(int64_t order, bool intervening_update, bool replacing_offline) {
    return (intervening_update && order <= 0) || (!replacing_offline && order < 0);
}

// Keep SDK objects in memory only. Generation changes also invalidate A -> B -> A requests.
template<class Info, class User>
class SnapshotStore {
    std::atomic<uint64_t> generation{0};
    Info info{};
    User user{};

public:
    uint64_t begin() const { return generation.load(); }
    uint64_t invalidate() { return ++generation; }
    bool accepts(uint64_t token, bool same_sdk, bool same_user) const {
        return current(token, begin(), same_sdk, same_user);
    }

    template<class Equal>
    Info read(User id, Equal equal) const { return equal(user, id) ? info : Info{}; }

    void set(Info value, User id) {
        user = id;
        info = value;
    }

    template<class Compare, class Offline>
    Info apply(Info incoming, User id, Info latest, Info started, Compare compare, Offline offline) {
        if (latest && keep_latest(compare(incoming, latest), latest != started,
                                  offline(latest) && !offline(incoming))) return latest;
        set(incoming, id);
        return incoming;
    }
};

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
