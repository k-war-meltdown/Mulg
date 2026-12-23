//
//  MulgFrameRateHooks.m
//  display module: how fast the game may draw (PLAN.md §4.2, §6.1, §13.1).
//
//  - Uncap: a display link or MetalKit view asking for 60 FPS is raised to the display's
//    rate when the user turned "uncap frame rate" on. Several engines hard-set 60 unless they
//    detect ProMotion, and MTKView defaults to 60.
//  - Cap below refresh: "as fast as possible" becomes the target (for example 116 at 120 Hz),
//    which keeps the frame queue empty and the game inside the variable-refresh range.
//  - Background throttle: every live display link is capped at a low rate while the window is
//    hidden, then restored to what the game asked for.
//  - Just-in-time frame start: display-link callbacks go through a small target that lets the
//    engine wait before the game reads input for the next frame.
//
//  What the game asked for is remembered per display link, so the rules can change at run
//  time without losing the game's own request.
//

#import "MulgDisplayInternal.h"
#include <TargetConditionals.h>

#if TARGET_OS_IPHONE

#import <MulgEngineHooks.h>
#include <limits.h>
#include <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

typedef void (*SetFrameRateRange)(id, SEL, CAFrameRateRange);
typedef void (*SetInteger)(id, SEL, NSInteger);
typedef id (*DisplayLinkFactory)(id, SEL, id, SEL);
typedef id (*InitWithFrameDevice)(id, SEL, CGRect, id);
typedef id (*InitWithCoder)(id, SEL, NSCoder *);

static IMP previous_set_range;
static IMP previous_set_fps;
static IMP previous_factory;
static IMP previous_screen_factory;
static IMP previous_scene_factory;
static IMP previous_mtk_set_fps;
static IMP previous_mtk_init_frame;
static IMP previous_mtk_init_coder;

static char kRequestedRangeKey;
static char kCadenceKey;
static char kUnrealPacerKey;
static NSHashTable<CADisplayLink *> *mulg_links;
static NSHashTable *mulg_mtk_views;
static char kRequestedMTKRateKey;
static os_unfair_lock mulg_links_lock = OS_UNFAIR_LOCK_INIT;
static _Atomic(int) mulg_throttle_fps = 0;

// MARK: - Remembering the game's request

// Requests are atomic associated objects: a game may set a rate on its render thread while the main
// thread reapplies every link (throttle, settings); a non-atomic read could get a value being released.

static void remember(CADisplayLink *link, CAFrameRateRange range) {
    NSValue *value = [NSValue valueWithBytes:&range objCType:@encode(CAFrameRateRange)];
    objc_setAssociatedObject(link, &kRequestedRangeKey, value, OBJC_ASSOCIATION_RETAIN);
}

static CAFrameRateRange requested(CADisplayLink *link) {
    NSValue *value = objc_getAssociatedObject(link, &kRequestedRangeKey);
    CAFrameRateRange range = CAFrameRateRangeDefault;
    if (value != nil) {
        [value getValue:&range size:sizeof(range)];
    }
    return range;
}

// A fixed screen can deliver only whole display-link intervals. A 120 Hz
// maximum on a 180 Hz screen can select 90 Hz. For game links between half
// and full refresh, request native ticks and deliver the selected average.
// The associated object must not retain the target after link invalidation.
@interface MulgLinkCadence : NSObject {
@public
    _Atomic(int) _targetFPS; // Written by rate setters, read on the link's run loop.
    int _lastFPS;
    CFTimeInterval _previous;
    double _credit;
}
@end
@implementation MulgLinkCadence
@end

// Shared by the link and its proxy. Never retain the game's target from the
// association, and don't take the config lock on the pacer thread every tick.
@interface MulgUnrealPacerState : NSObject {
@public
    _Atomic(bool) _unlocked;
}
@end
@implementation MulgUnrealPacerState
@end

static BOOL deliver_tick(MulgLinkCadence *cadence, CFTimeInterval timestamp) {
    int fps = atomic_load_explicit(&cadence->_targetFPS, memory_order_relaxed);
    // Only the callback touches the phase. Use actual timestamps so dropped
    // ticks or a system-imposed lower rate do not get throttled a second time.
    double elapsed = timestamp - cadence->_previous;
    cadence->_previous = timestamp;
    if (!fps || fps != cadence->_lastFPS || !isfinite(elapsed) || elapsed <= 0 || elapsed * fps >= 2) {
        cadence->_lastFPS = fps;
        cadence->_credit = 0;
        return YES;
    }
    cadence->_credit += elapsed * fps;
    if (cadence->_credit < 1 - 1e-5) return NO;
    cadence->_credit = cadence->_credit >= 2 ? 0 : fmax(0, cadence->_credit - 1);
    return YES;
}

typedef struct {
    CAFrameRateRange range;
    int cadenceFPS;
    BOOL unlockedPacer;
} MulgLinkPolicy;

static MulgLinkPolicy effective(CADisplayLink *link, BOOL gameLink, BOOL unrealPacer) {
    int throttle = atomic_load(&mulg_throttle_fps);
    if (throttle > 0) {
        return (MulgLinkPolicy){ .range = CAFrameRateRangeMake(1, (float)throttle, (float)throttle) };
    }
    MulgDisplayConfig config = mulg_display_current_config();
    CAFrameRateRange request = requested(link);
    CAFrameRateRange range = mulg_display_apply_rules(request, config);
    int target = config.targetFramesPerSecond;
    int hz = config.fixedRefreshRate;
    // UE's FIOSFramePacer uses the link timestamps to signal the render
    // thread. Never skip or synthesize its callbacks. When the fixed panel
    // cannot divide down to the target, let Metal enforce the present cap.
    if (unrealPacer && config.uncapFrameRate && target > 60 && (!hz || hz >= target)) {
        // Pick the slowest native cadence at or above the target. On a
        // high-refresh panel this avoids waking the engine at every scanout.
        float ticks = hz > target ? (float)hz / (hz / target) : (float)target;
        // A 1 Hz floor lets the compositor keep delivering 60 callbacks even
        // when UE's render thread waits for 120. Keep native ticks available
        // on a non-divisible display and leave the visible cap to Metal.
        return (MulgLinkPolicy){ .range = CAFrameRateRangeMake((float)target, ticks, ticks), .unlockedPacer = YES };
    }
    if (gameLink && config.uncapFrameRate && config.capAtTarget && target > 60
        && target < hz && target > hz / 2) {
        // Some games request a wide range but still prefer 60 inside it.
        BOOL prefers60 = request.preferred >= 59 && request.preferred <= 61 && request.maximum >= target;
        if (range.preferred == target || prefers60) {
            range.maximum = range.preferred = (float)hz;
            return (MulgLinkPolicy){ .range = range, .cadenceFPS = target };
        }
    }
    return (MulgLinkPolicy){ .range = range };
}

/// Set while this thread is inside the original setter, so that if one setter calls the
/// other internally, the inner call goes straight to the original instead of recursing.
static __thread int mulg_applying = 0;
static void apply(CADisplayLink *link, BOOL creating) {
    MulgLinkCadence *cadence = objc_getAssociatedObject(link, &kCadenceKey);
    MulgUnrealPacerState *pacer = objc_getAssociatedObject(link, &kUnrealPacerKey);
    MulgLinkPolicy policy = effective(link, cadence != nil, pacer != nil);
    if (creating && policy.range.maximum == 0 && policy.range.preferred == 0) return;
    // A native setter may finish after a newer game request or visibility update.
    // Reconcile outside shared locks so the last native write cannot leave stale rules.
    while (true) {
        mulg_applying += 1;
        @try { ((SetFrameRateRange)previous_set_range)(link, @selector(setPreferredFrameRateRange:), policy.range); }
        @finally { mulg_applying -= 1; }
        if (cadence) atomic_store_explicit(&cadence->_targetFPS, policy.cadenceFPS, memory_order_relaxed);
        if (pacer) atomic_store_explicit(&pacer->_unlocked, policy.unlockedPacer, memory_order_relaxed);
        MulgLinkPolicy latest = effective(link, cadence != nil, pacer != nil);
        if (latest.cadenceFPS == policy.cadenceFPS && latest.unlockedPacer == policy.unlockedPacer
            && CAFrameRateRangeIsEqualToRange(latest.range, policy.range)) return;
        policy = latest;
    }
}

// MARK: - CADisplayLink

static void mulg_set_range(CADisplayLink *self, SEL _cmd, CAFrameRateRange range) {
    if (mulg_applying) {
        ((SetFrameRateRange)previous_set_range)(self, _cmd, range);
        return;
    }
    remember(self, range);
    apply(self, NO);
}

static void mulg_set_fps(CADisplayLink *self, SEL _cmd, NSInteger fps) {
    if (mulg_applying) {
        ((SetInteger)previous_set_fps)(self, _cmd, fps);
        return;
    }
    // Treat the old API as a range request so both paths follow the same rules.
    float rate = (float)fps;
    // Zero is the default range only when all three fields are zero. A positive
    // legacy FPS request needs a positive minimum for QuartzCore's range setter.
    remember(self, fps > 0 ? CAFrameRateRangeMake(1, rate, rate) : CAFrameRateRangeDefault);
    apply(self, NO);
}

/// Stands between a display link and the game's target so the engine can hold the callback
/// back until just before the frame is needed (just-in-time frame start, §6.1). The link retains
/// its target, so this retains the game's, as the link would.
@interface MulgFrameStartTarget : NSObject {
@public
    id _target;
    SEL _selector;
    BOOL _drivesFrames;
    MulgUnrealPacerState *_unrealPacer;
    MulgLinkCadence *_cadence;
}
@end

@implementation MulgFrameStartTarget
// Build 864's frame start, which Genshin played with: input is delivered at every main-thread
// tick before the game's frame. Build 865 required proof that this link presented the frame;
// Unity presents on its render thread, so that proof never came for Genshin.
- (void)tick:(CADisplayLink *)link {
    // FIOSFramePacer's dedicated run loop only signals other threads. Its
    // tick cannot deliver main-thread input or own the RHI thread's frame.
    // Forward the original link once, without a frame context per refresh.
    if (_unrealPacer && atomic_load_explicit(&_unrealPacer->_unlocked, memory_order_relaxed) && !pthread_main_np()) {
        ((void (*)(id, SEL, id))objc_msgSend)(_target, _selector, link);
        return;
    }
    CFTimeInterval start = 0;
    if (_cadence) {
        if (atomic_load_explicit(&_cadence->_targetFPS, memory_order_relaxed)) {
            start = link.timestamp;
            if (!deliver_tick(_cadence, start)) return;
        } else {
            _cadence->_lastFPS = 0;
        }
    }
    id target = _target;
    SEL selector = _selector;
    double elapsed = 0, interval = 0;
    if (_drivesFrames) {
        if (!start) start = link.timestamp;
        if (start > 0) {
            interval = link.targetTimestamp - start;
            elapsed = CACurrentMediaTime() - start;
        }
    }
    _drivesFrames = mulg_engine_display_link_callback_timed(_drivesFrames, elapsed, interval, ^{
        ((void (*)(id, SEL, id))objc_msgSend)(target, selector, link);
    });
}
@end

/// Set while this thread is inside one of the system's own factories: if it uses another one, that
/// inner call must not wrap Mulg's target again.
static __thread int mulg_creating = 0;
static id create_link(IMP factory, id cls, SEL _cmd, id target, SEL selector) {
    if (mulg_creating) return ((DisplayLinkFactory)factory)(cls, _cmd, target, selector);
    MulgLinkCadence *cadence = nil;
    MulgUnrealPacerState *unrealPacer = nil;
    // Build 864: every link with a target goes through the proxy, which sends the selector with
    // objc_msgSend exactly as CADisplayLink does (forwarding targets included). Build 871 only
    // proxied one-argument callbacks; Unity's takes none, so Genshin's frames lost the proxy.
    if (target != nil && selector != NULL) {
        MulgFrameStartTarget *proxy = [MulgFrameStartTarget new];
        proxy->_target = target;
        proxy->_selector = selector;
        // Only a game-owned, no-argument tick (including Unity's player loop).
        // A callback taking the link may simulate from targetTimestamp - timestamp
        // and must keep the system's actual callback interval and metadata.
        Method callback = class_getInstanceMethod(object_getClass(target), selector);
        if (callback && object_getClass(target) == objc_lookUpClass("FIOSFramePacer")
            && selector == @selector(signal:) && method_getNumberOfArguments(callback) == 3
            && mulg_engine_is_game_caller((const void *)method_getImplementation(callback))) {
            unrealPacer = [MulgUnrealPacerState new];
            proxy->_unrealPacer = unrealPacer;
        }
        if (callback && method_getNumberOfArguments(callback) == 2 &&
            mulg_engine_is_game_caller((const void *)method_getImplementation(callback))) {
            cadence = [MulgLinkCadence new];
            proxy->_cadence = cadence;
        }
        target = proxy;
        selector = @selector(tick:);
    }
    CADisplayLink *link = nil;
    mulg_creating += 1;
    @try { link = ((DisplayLinkFactory)factory)(cls, _cmd, target, selector); }
    @finally { mulg_creating -= 1; }
    if (link != nil) {
        if (unrealPacer) objc_setAssociatedObject(link, &kUnrealPacerKey, unrealPacer, OBJC_ASSOCIATION_RETAIN);
        if (cadence) objc_setAssociatedObject(link, &kCadenceKey, cadence, OBJC_ASSOCIATION_RETAIN);
        os_unfair_lock_lock(&mulg_links_lock);
        [mulg_links addObject:link];
        os_unfair_lock_unlock(&mulg_links_lock);
        // A new link asks for "as fast as possible" until the game says otherwise.
        apply(link, YES);
    }
    return link;
}

static id mulg_display_link_factory(id cls, SEL _cmd, id target, SEL selector) {
    return create_link(previous_factory, cls, _cmd, target, selector);
}
// The screen's and the window scene's links do not come from the class method above. Unity players
// built for iOS 27 run the whole game on the window scene's link.
static id mulg_screen_link_factory(id self, SEL _cmd, id target, SEL selector) {
    return create_link(previous_screen_factory, self, _cmd, target, selector);
}
static id mulg_scene_link_factory(id self, SEL _cmd, id target, SEL selector) {
    return create_link(previous_scene_factory, self, _cmd, target, selector);
}

// MARK: - MTKView

static CAFrameRateRange mtk_rules(NSInteger fps) {
    int throttle = atomic_load(&mulg_throttle_fps);
    if (throttle > 0) {
        // MetalKit's own display link is tracked and throttled separately.
        return CAFrameRateRangeMake(0, (float)fps, (float)fps);
    }
    return mulg_display_apply_rules(CAFrameRateRangeMake(0, (float)fps, (float)fps), mulg_display_current_config());
}

static void apply_mtk_rate(id view, NSInteger fps) {
    while (true) {
        CAFrameRateRange range = mtk_rules(fps);
        NSInteger applied = (NSInteger)(range.preferred > 0 ? range.preferred : fps);
        ((SetInteger)previous_mtk_set_fps)(view, @selector(setPreferredFramesPerSecond:), applied);
        NSNumber *requested = objc_getAssociatedObject(view, &kRequestedMTKRateKey);
        NSInteger latest = requested ? requested.integerValue : fps;
        range = mtk_rules(latest);
        if ((NSInteger)(range.preferred > 0 ? range.preferred : latest) == applied) return;
        fps = latest;
    }
}

static void mulg_mtk_set_fps(id self, SEL _cmd, NSInteger fps) {
    objc_setAssociatedObject(self, &kRequestedMTKRateKey, @(fps), OBJC_ASSOCIATION_RETAIN);
    os_unfair_lock_lock(&mulg_links_lock);
    [mulg_mtk_views addObject:self];
    os_unfair_lock_unlock(&mulg_links_lock);
    apply_mtk_rate(self, fps);
}

/// MTKView starts at 60 FPS without calling its setter, so apply the rules after init.
static void reapply_mtk_rate(id view) {
    if (view == nil || previous_mtk_set_fps == NULL) {
        return;
    }
    NSNumber *requested = objc_getAssociatedObject(view, &kRequestedMTKRateKey);
    if (requested == nil) {
        NSInteger current = ((NSInteger (*)(id, SEL))objc_msgSend)(view, @selector(preferredFramesPerSecond));
        mulg_mtk_set_fps(view, @selector(setPreferredFramesPerSecond:), current);
    } else {
        apply_mtk_rate(view, requested.integerValue);
    }
}

static id mulg_mtk_init_frame(id self, SEL _cmd, CGRect frame, id device) {
    id view = ((InitWithFrameDevice)previous_mtk_init_frame)(self, _cmd, frame, device);
    reapply_mtk_rate(view);
    return view;
}

static id mulg_mtk_init_coder(id self, SEL _cmd, NSCoder *coder) {
    id view = ((InitWithCoder)previous_mtk_init_coder)(self, _cmd, coder);
    reapply_mtk_rate(view);
    return view;
}

// MARK: - Throttle

void mulg_display_set_background_throttle(int framesPerSecond) {
    atomic_store(&mulg_throttle_fps, framesPerSecond > 0 ? framesPerSecond : 0);
    os_unfair_lock_lock(&mulg_links_lock);
    NSArray<CADisplayLink *> *links = mulg_links.allObjects;
    NSArray *views = mulg_mtk_views.allObjects;
    os_unfair_lock_unlock(&mulg_links_lock);
    // MTKView may recreate/update its display link here. Its original request wins over a
    // previously forced rate; then the link throttle is applied below.
    for (id view in views) reapply_mtk_rate(view);
    for (CADisplayLink *link in links) {
        apply(link, NO);
    }
}

NSUInteger mulg_display_tracked_display_links(void) {
    os_unfair_lock_lock(&mulg_links_lock);
    NSUInteger count = mulg_links.allObjects.count;
    os_unfair_lock_unlock(&mulg_links_lock);
    return count;
}

// MARK: - Installation

MulgDisplayHook mulg_display_install_frame_rate_hooks(MulgDisplayHook *attempted) {
    MulgDisplayHook installed = 0;
    os_unfair_lock_lock(&mulg_links_lock);
    if (mulg_links == nil) mulg_links = [NSHashTable weakObjectsHashTable];
    if (mulg_mtk_views == nil) mulg_mtk_views = [NSHashTable weakObjectsHashTable];
    os_unfair_lock_unlock(&mulg_links_lock);

    Class link = [CADisplayLink class];
    *attempted |= MulgDisplayHookDisplayLinkRate | MulgDisplayHookDisplayLinkCreation;
    BOOL rangeHooked = mulg_swizzle_checked_owned("display", link, @selector(setPreferredFrameRateRange:),
                                             (IMP)mulg_set_range, &previous_set_range, "v", @[@(@encode(CAFrameRateRange))]) == MulgSwizzleResultReplaced;
    // The integer replacement applies its request through the original range setter.
    // Never publish it when that prerequisite failed ABI/ownership validation.
    BOOL fpsHooked = rangeHooked && mulg_swizzle_checked_owned("display", link, @selector(setPreferredFramesPerSecond:),
                                           (IMP)mulg_set_fps, &previous_set_fps, "v", @[@(@encode(NSInteger))]) == MulgSwizzleResultReplaced;
    if (rangeHooked && fpsHooked) {
        installed |= MulgDisplayHookDisplayLinkRate;
        if (mulg_swizzle_checked_owned("display", object_getClass(link), @selector(displayLinkWithTarget:selector:),
                               (IMP)mulg_display_link_factory, &previous_factory, "@", @[@"@", @":"]) == MulgSwizzleResultReplaced) {
            installed |= MulgDisplayHookDisplayLinkCreation;
        }
        const struct { const char *name; IMP replacement, *previous; MulgDisplayHook hook; } owners[] = {
            {"UIScreen", (IMP)mulg_screen_link_factory, &previous_screen_factory, MulgDisplayHookScreenDisplayLinkCreation},
            {"UIWindowScene", (IMP)mulg_scene_link_factory, &previous_scene_factory, MulgDisplayHookSceneDisplayLinkCreation},
        };
        for (size_t i = 0; i < sizeof owners / sizeof *owners; i++) {
            Class owner = objc_lookUpClass(owners[i].name);
            // Older systems have no such method on the scene: nothing to hook, not a failure.
            if (!owner || !class_getInstanceMethod(owner, @selector(displayLinkWithTarget:selector:))) continue;
            *attempted |= owners[i].hook;
            if (mulg_swizzle_checked_owned("display", owner, @selector(displayLinkWithTarget:selector:),
                    owners[i].replacement, owners[i].previous, "@", @[@"@", @":"]) == MulgSwizzleResultReplaced) installed |= owners[i].hook;
        }
    }

    // MetalKit is only present when the game links it.
    Class metalKitView = objc_getClass("MTKView");
    if (metalKitView != Nil) {
        *attempted |= MulgDisplayHookMetalKitViewRate;
        BOOL setter = mulg_swizzle_checked_owned("display", metalKitView, @selector(setPreferredFramesPerSecond:),
                                            (IMP)mulg_mtk_set_fps, &previous_mtk_set_fps, "v", @[@(@encode(NSInteger))]) == MulgSwizzleResultReplaced;
        BOOL initFrame = setter && mulg_swizzle_checked_owned("display", metalKitView, @selector(initWithFrame:device:),
                                               (IMP)mulg_mtk_init_frame, &previous_mtk_init_frame, "@", @[@(@encode(CGRect)), @"@"]) == MulgSwizzleResultReplaced;
        BOOL initCoder = setter && mulg_swizzle_checked_owned("display", metalKitView, @selector(initWithCoder:),
                                               (IMP)mulg_mtk_init_coder, &previous_mtk_init_coder, "@", @[@"@"]) == MulgSwizzleResultReplaced;
        if (setter && initFrame && initCoder) {
            installed |= MulgDisplayHookMetalKitViewRate;
        }
    }
    return installed;
}

// MARK: - Unity player frame rate

// Every Unity iOS player, also one with stripped or obfuscated IL2CPP names, hands the game's
// Application.targetFrameRate to -[UnityAppController callbackFramerateChange:], which sets its display
// link. With the uncap on, a request below the target (or the default, 0 or less) asks for the target.
// UnityFramework can load after the startup hooks, so this installs from the display module's poll.

typedef void (*SetUnityRate)(id, SEL, int);
static IMP previous_unity_rate;
static _Atomic(bool) unity_rate_hooked;
static _Atomic(int) unity_requested = INT_MIN;

static void mulg_unity_rate(id self, SEL _cmd, int fps) {
    atomic_store(&unity_requested, fps);
    ((SetUnityRate)previous_unity_rate)(self, _cmd, mulg_display_unity_player_rate(fps, mulg_display_current_config()));
}

/// Main thread. Hooks the player once it is loaded, then asks it again with the current rule (the game
/// asked before the hook, or the target changed). Its own request comes back when the uncap is off.
BOOL mulg_display_apply_unity_player_rate(void) {
    __unsafe_unretained Class controller = objc_lookUpClass("UnityAppController");
    if (!controller) return NO;
    if (!atomic_load(&unity_rate_hooked)) {
        if (mulg_swizzle_checked_owned("display", controller, @selector(callbackFramerateChange:), (IMP)mulg_unity_rate,
                &previous_unity_rate, "v", @[@(@encode(int))]) != MulgSwizzleResultReplaced) return NO;
        atomic_store(&unity_rate_hooked, true);
    }
    // Through the runtime: this file builds without UIKit in the hook fixtures.
    __unsafe_unretained Class application = objc_lookUpClass("UIApplication");
    id shared = application ? ((id (*)(id, SEL))objc_msgSend)(application, sel_registerName("sharedApplication")) : nil;
    id delegate = shared ? ((id (*)(id, SEL))objc_msgSend)(shared, sel_registerName("delegate")) : nil;
    if (![delegate isKindOfClass:controller]) return NO;
    int requested = atomic_load(&unity_requested);
    if (requested == INT_MIN) requested = 0;
    ((SetUnityRate)previous_unity_rate)(delegate, @selector(callbackFramerateChange:),
        mulg_display_unity_player_rate(requested, mulg_display_current_config()));
    return YES;
}

#else

BOOL mulg_display_apply_unity_player_rate(void) { return NO; }

MulgDisplayHook mulg_display_install_frame_rate_hooks(MulgDisplayHook *attempted) {
    return 0;
}

void mulg_display_set_background_throttle(int framesPerSecond) {}

NSUInteger mulg_display_tracked_display_links(void) {
    return 0;
}

#endif
