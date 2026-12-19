// UE's iOS game loop is often an unnamed NSThread. It never visits the
// pthread_setname_np hook used for named render and task-graph workers.
#import "MulgEngineHooks.h"
#include <os/lock.h>
#include <pthread.h>
#include <pthread/qos.h>

static os_unfair_lock game_lock = OS_UNFAIR_LOCK_INIT;
static pthread_t game_thread;
static pthread_override_t game_priority;
static BOOL game_visible = YES;
static BOOL game_enabled;
static IMP original_main;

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
    @try {
        run(self, selector, argument);
    } @finally {
        if (owner) {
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
