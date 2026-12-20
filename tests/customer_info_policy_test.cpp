#include "../source/ios/revenue_cat/Sources/customer_info_policy.h"
#include <cassert>
#include <initializer_list>

int main() {
    using namespace customer_policy;
    struct Info { int date; bool active; bool offline = false; };
    SnapshotStore<Info *, int> store;
    auto read = [&](int user) { return store.read(user, [](int a, int b) { return a == b; }); };
    auto apply = [&](Info *incoming, Info *started) {
        return store.apply(incoming, 1, read(1), started,
            [](Info *a, Info *b) { return a->date - b->date; },
            [](Info *info) { return info->offline; });
    };

    Info original{1, true}, other{2, false}, returned{3, false};
    store.set(&original, 1);
    auto pending = store.begin();
    assert(store.accepts(pending, true, true));
    assert(!store.accepts(pending, false, true));
    assert(!store.accepts(pending, true, false));
    store.invalidate();
    store.set(&other, 2);
    assert(!read(1));
    store.invalidate();
    store.set(&returned, 1);
    assert(!store.accepts(pending, true, true));
    assert(read(1) == &returned);

    for (bool purchased : {true, false}) {
        Info initial{1, !purchased}, update{3, purchased};
        store.set(&initial, 1);
        auto started = read(1);
        apply(&update, started);
        for (int date : {2, 3}) {
            Info late{date, !purchased};
            assert(apply(&late, started) == &update);
            assert(read(1) == &update);
        }
        assert(fallback(read(1) != started, true, false, false) == Fallback::memory);
        store.set(nullptr, 0);
    }

    Info offline{10, true, true}, server{5, false};
    apply(&offline, nullptr);
    assert(fallback(false, true, false, read(1)->offline) == Fallback::memory);
    assert(apply(&server, read(1)) == &server);
    assert(read(1) == &server);
    store.set(nullptr, 0);
    assert(fallback(false, true, false, read(1) != nullptr) == Fallback::none);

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
