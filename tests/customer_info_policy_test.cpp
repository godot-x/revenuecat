#include "../source/ios/revenue_cat/Sources/customer_info_policy.h"
#include <cassert>

int main() {
    using namespace customer_policy;
    assert(current(1, 1, true, true));
    assert(!current(1, 1, true, false));
    assert(!current(1, 1, false, true));
    assert(!current(1, 3, true, true)); // Switched away and back.

    // A purchase or revocation arrived while checking the entitlement.
    assert(keep_latest(-1, true, false));
    assert(keep_latest(0, true, false));
    assert(!keep_latest(1, true, false));
    assert(keep_latest(-1, false, false));
    assert(!keep_latest(-1, false, true)); // Device clock ahead of server.

    assert(active(true, true, false));
    assert(!active(true, true, true)); // On-device result expired.
    assert(!active(false, true, false));
    assert(active(true, false, true)); // Respect server grace periods.

    assert(fallback(true, true, false, false) == Fallback::memory);
    assert(fallback(false, true, true, false) == Fallback::cache);
    assert(fallback(false, true, false, true) == Fallback::memory);
    assert(fallback(false, true, false, false) == Fallback::none);
    assert(fallback(false, false, true, true) == Fallback::none);
}
