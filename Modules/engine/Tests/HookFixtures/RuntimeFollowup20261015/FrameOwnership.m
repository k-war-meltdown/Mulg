#import <MulgEngineHooks.h>
#include <assert.h>
#include <time.h>
#include <unistd.h>
BOOL mulg_engine_is_game_caller(const void *caller) { return YES; }
static uint64_t now, requested, extra;
static uint64_t fake_clock(clockid_t clock) { return now; }
static int fake_sleep(const struct timespec *duration, struct timespec *remaining) {
    requested = duration->tv_sec * 1000000000ULL + duration->tv_nsec;
    now += requested + extra;
    return 0;
}
#define clock_gettime_nsec_np fake_clock
#define nanosleep fake_sleep
// __PRODUCTION__
#undef nanosleep
#undef clock_gettime_nsec_np

static uint64_t wait_for_tick(double elapsed, double interval) {
    requested = 0;
    BOOL drew = mulg_engine_display_link_callback_timed(YES, elapsed, interval, ^{
        mulg_engine_frame_presented();
    });
    assert(drew);
    return requested / 1000;
}
int main(void) { @autoreleasepool {
    mulg_engine_set_frame_start_delay(0);
    __block BOOL childDrew = NO;
    BOOL parentDrew = mulg_engine_display_link_callback(NO, ^{
        childDrew = mulg_engine_display_link_callback(NO, ^{ mulg_engine_frame_presented(); });
    });
    assert(childDrew && !parentDrew);
    BOOL directDrew = mulg_engine_display_link_callback(NO, ^{ mulg_engine_frame_presented(); });
    assert(directDrew && !mulg_engine_display_link_callback(NO, ^{}));
    mulg_engine_set_frame_start_delay(0.002);
    assert(wait_for_tick(0, 1.0 / 120) == 2000);
    assert(wait_for_tick(0.001, 1.0 / 120) == 1000);
    assert(wait_for_tick(0, 1.0 / 180) == 1388);
    assert(wait_for_tick(0.001, 1.0 / 180) == 388);
    assert(wait_for_tick(0.002, 1.0 / 120) == 0);
    assert(wait_for_tick(0.015, 1.0 / 120) == 0);
    assert(wait_for_tick(NAN, 1.0 / 120) == 2000);
    assert(wait_for_tick(0.003, 0) == 2000);
    // A long scheduler stall must not change future requests. Persistent
    // oversleep is bounded, and a pause forgets the old timing conditions.
    extra = 10000000;
    assert(wait_for_tick(0, 1.0 / 120) == 2000);
    extra = 500000;
    assert(wait_for_tick(0, 1.0 / 120) == 2000);
    for (int i = 0; i < 32; ++i) {
        uint64_t wait = wait_for_tick(0, 1.0 / 120);
        assert(wait >= 1600 && wait < 2000);
    }
    assert(wait_for_tick(0, 1.0 / 120) <= 1601);
    now += 1000000000ULL;
    assert(wait_for_tick(0, 1.0 / 120) == 2000);
    mulg_engine_set_frame_start_delay(0);
    assert(wait_for_tick(0, 1.0 / 120) == 0);
    puts("PASS: nested rendering belongs only to the callback that submits it");
} }
