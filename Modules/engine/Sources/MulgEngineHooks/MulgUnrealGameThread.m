// UE's iOS game loop is often an unnamed NSThread. It never visits the
// pthread_setname_np hook used for named render and task-graph workers.
#import "MulgEngineHooks.h"
#include "MulgUnrealFrameRate.h"
#include <execinfo.h>
#include <time.h>
#include <os/log.h>
#include <os/lock.h>
#include <pthread.h>
#include <pthread/qos.h>

static os_unfair_lock game_lock = OS_UNFAIR_LOCK_INIT;
static pthread_t game_thread;
static pthread_override_t game_priority;
static BOOL game_visible = YES;
static BOOL game_enabled;
static IMP original_main;

static _Atomic(int32_t) fps_target;
static _Atomic(bool) fps_ready;
static MulgUEFrameRate fps_access;
static __thread float game_limit, applied_limit;
static __thread bool updating_limit;
static __thread int32_t rejected_target;
static __thread float rejected_value;
static __thread uint64_t retry_after, next_stack_check;

void mulg_engine_unreal_frame_rate(int32_t target) {
    if (target <= 60 || target > 1000) target = 0;
    // GameClosing is terminal, even if a pending display notification arrives.
    int32_t previous = atomic_load(&fps_target);
    do {
        if (previous < 0) return;
    } while (!atomic_compare_exchange_weak(&fps_target, &previous, target));
#if defined(__arm64__) && !defined(__arm64e__)
    if (!target) return;
    // Post-activation only. Do not fault in the main image on a render thread.
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            MulgUEFrameRate access = ue_frame_rate_accessors();
            if (!access.get || !access.set) {
                os_log_info(OS_LOG_DEFAULT, "[Mulg] UE frame limit accessors unavailable, keeping display pacing");
                return;
            }
            fps_access = access;
            atomic_store_explicit(&fps_ready, true, memory_order_release);
        });
    });
#endif
}

void mulg_engine_unreal_frame_shutdown(void) {
    atomic_store(&fps_target, -1);
}

#if defined(__arm64__) && !defined(__arm64e__)
static bool is_frame_sleep(const void *caller) {
    uintptr_t pc = (uintptr_t)caller;
    if (ue_frame_wait(fps_access, pc)) return true;
    // Some compilers keep a stack frame for SleepNoStats. Look through that
    // single helper, still requiring the same validated frame loop. Bound
    // the cost on unrelated loading waits and avoid running on SDK stacks.
    if (pc < fps_access.begin || pc >= fps_access.end) return false;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now < next_stack_check) return false;
    next_stack_check = now + 100000000ULL;
    void *stack[8];
    int count = backtrace(stack, 8);
    for (int i = 0; i + 1 < count; ++i) {
        if (stack[i] == caller) return ue_frame_wait(fps_access, (uintptr_t)stack[i + 1]);
    }
    return false;
}
#endif

static void observe_ue_frame(const void *caller) {
#if defined(__arm64__) && !defined(__arm64e__)
    if (updating_limit || !atomic_load_explicit(&fps_ready, memory_order_acquire)) return;
    int32_t target = atomic_load(&fps_target);
    if (target < 0 || (!target && !applied_limit)) return;
    updating_limit = true;
    if (!is_frame_sleep(caller)) {
        updating_limit = false;
        return;
    }
    void *engine = fps_access.engine ? *fps_access.engine : NULL;
    if (fps_access.engine && !engine) {
        updating_limit = false;
        return;
    }
    float current = fps_access.get(engine);
    // Only undo our own last accepted write. A level load or a fresh in-game
    // selection replaces the remembered cap. UE treats nonpositive as unlimited.
    if (current != applied_limit) {
        applied_limit = 0;
        game_limit = current;
    }
    float wanted = target > game_limit ? (float)target : game_limit;
    // Back off only rejected writes. If the game accepts 120 and later puts
    // 60 back, the next frame boundary can immediately raise it again.
    bool retry = !retry_after || rejected_target != target || rejected_value != current ||
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= retry_after;
    if (retry && isfinite(current) && current > 0 && isfinite(game_limit) && game_limit > 0 &&
        wanted != current && target == atomic_load(&fps_target)) {
        fps_access.set(engine, wanted);
        float actual = fps_access.get(engine);
        if (actual == wanted) {
            retry_after = 0;
            applied_limit = wanted == game_limit ? 0 : wanted;
            static bool reported;
            if (!reported) {
                reported = true;
                os_log_info(OS_LOG_DEFAULT, "[Mulg] UE accepted live frame limit %{public}.0f", (double)actual);
            }
        } else {
            rejected_target = target;
            rejected_value = actual;
            retry_after = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 1000000000ULL;
        }
    }
    updating_limit = false;
#endif
}

// Only launch, visibility changes and exit touch the lock. The override
// leaves the game's own requested priority intact when it ends.
static void update_priority_locked(void) {
    BOOL wanted = game_thread && game_visible && game_enabled;
    if (wanted && !game_priority) {
        game_priority = pthread_override_qos_class_start_np(game_thread, QOS_CLASS_USER_INTERACTIVE, 0);
    } else if (!wanted && game_priority) {
        pthread_override_qos_class_end_np(game_priority);
        game_priority = NULL;
    }
}

void mulg_engine_unreal_game_visible(BOOL visible) {
    os_unfair_lock_lock(&game_lock);
    game_visible = visible;
    update_priority_locked();
    os_unfair_lock_unlock(&game_lock);
}

void mulg_engine_unreal_game_priority(BOOL enabled) {
    os_unfair_lock_lock(&game_lock);
    game_enabled = enabled;
    update_priority_locked();
    os_unfair_lock_unlock(&game_lock);
}

static void unreal_main(id self, SEL selector, id argument) {
    void (*run)(id, SEL, id) = (void (*)(id, SEL, id))original_main;
    if (pthread_main_np()) {
        run(self, selector, argument);
        return;
    }
    os_unfair_lock_lock(&game_lock);
    BOOL owner = !game_thread;
    if (owner) {
        game_thread = pthread_self();
        update_priority_locked();
    }
    os_unfair_lock_unlock(&game_lock);
    if (owner) mulg_engine_observe_frame_sleep(observe_ue_frame);
    @try {
        run(self, selector, argument);
    } @finally {
        if (owner) {
            mulg_engine_observe_frame_sleep(NULL);
            applied_limit = game_limit = 0;
            retry_after = next_stack_check = 0;
            os_unfair_lock_lock(&game_lock);
            game_thread = NULL;
            update_priority_locked();
            os_unfair_lock_unlock(&game_lock);
        }
    }
}

BOOL mulg_engine_install_unreal_game_thread(void) {
    Class delegate = objc_lookUpClass("IOSAppDelegate");
    SEL main = sel_registerName("MainAppThread:");
    Method method = delegate ? class_getInstanceMethod(delegate, main) : NULL;
    if (!method || !objc_lookUpClass("FIOSView") || !objc_lookUpClass("FIOSFramePacer")
        || !mulg_engine_is_game_caller((const void *)method_getImplementation(method))) return NO;
    return mulg_swizzle_checked_owned("engine", delegate, main, (IMP)unreal_main, &original_main,
                                      "v", @[@"@"]) == MulgSwizzleResultReplaced;
}
