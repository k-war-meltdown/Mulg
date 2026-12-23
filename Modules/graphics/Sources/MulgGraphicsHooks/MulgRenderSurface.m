#import "MulgGraphicsHooks.h"
#import <MulgEngineHooks.h>
#import <TargetConditionals.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#include <math.h>
#include <stdatomic.h>
#include <string.h>

// A window rounded to whole points can miss a fixed pixel target by a few
// columns. Correct only that small discrepancy in Unity's resize notification.
// Keep real bounds for materially different aspect ratios and during restoration.
static CGSize unity_resize_points(CGSize bounds, CGFloat scale, MulgForcedSize target) {
    if (!isfinite(scale) || scale <= 0 || target.width < 2 || target.height < 2 ||
        !isfinite(bounds.width) || !isfinite(bounds.height) ||
        fabs(bounds.height * scale - target.height) > 0.001 ||
        fabs(bounds.width * scale - target.width) > 2 * scale) return bounds;
    return CGSizeMake(nextafter(target.width / scale, INFINITY), bounds.height);
}

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <MetalKit/MetalKit.h>

// Unreal reads ViewSize after CalculateContentScaleFactor on startup and layout.
// Change it before the renderer allocates color, depth and history together.
// Keep UIKit geometry alone. Only opt in to known, type-checked UE interfaces.
static IMP previousCalculate, previousUpdate;
static CGSize unrealTarget;
static _Atomic(unsigned) calculations, updates;

static void unreal_calculate(id view, SEL cmd, int width, int height) {
    ((void (*)(id, SEL, int, int))previousCalculate)(view, cmd, width, height);
    if (width <= 0 || height <= 0) return;
    ((void (*)(id, SEL, CGSize))objc_msgSend)(view, @selector(setViewSize:), unrealTarget);
    atomic_fetch_add(&calculations, 1);
}

static void unreal_update(id view, SEL cmd, unsigned width, unsigned height) {
    if (width && height) {
        width = (unsigned)unrealTarget.width;
        height = (unsigned)unrealTarget.height;
        atomic_fetch_add(&updates, 1);
    }
    ((void (*)(id, SEL, unsigned, unsigned))previousUpdate)(view, cmd, width, height);
}

BOOL mulg_graphics_install_unreal_size(int width, int height) {
    if (width < 2 || height < 2 || width > 16384 || height > 16384) return NO;
    Class cls = objc_lookUpClass("FIOSView");
    if (!cls || ![cls isSubclassOfClass:UIView.class]) return NO;
    NSMethodSignature *setter = [cls instanceMethodSignatureForSelector:@selector(setViewSize:)];
    if (setter.numberOfArguments != 3 || strcmp(setter.methodReturnType, @encode(void))
        || strcmp([setter getArgumentTypeAtIndex:2], @encode(CGSize))) return NO;
    if (previousCalculate) return CGSizeEqualToSize(unrealTarget, CGSizeMake(width, height));
    unrealTarget = CGSizeMake(width, height);
    if (mulg_swizzle_checked_owned("graphics", cls, @selector(CalculateContentScaleFactor:ScreenHeight:),
        (IMP)unreal_calculate, &previousCalculate, @encode(void),
        @[@(@encode(int)), @(@encode(int))]) != MulgSwizzleResultReplaced) return NO;
    mulg_swizzle_checked_owned("graphics", cls, @selector(UpdateRenderWidth:andHeight:),
        (IMP)unreal_update, &previousUpdate, @encode(void), @[@(@encode(unsigned)), @(@encode(unsigned))]);
    return YES;
}

NSDictionary *mulg_graphics_unreal_report(void) {
    return @{@"width": @(unrealTarget.width), @"height": @(unrealTarget.height),
             @"calculations": @(atomic_load(&calculations)), @"updates": @(atomic_load(&updates)),
             @"resizeHook": @(previousUpdate != NULL)};
}

// Only the selected game's backing view is changed. Window bounds, transforms, and
// UIKit's screen scale remain native, so resolution does not enlarge the window.
static __weak UIView *renderView;
static CGFloat savedViewScale;
static CGFloat savedLayerScale;
static CGSize lastBounds;
static CGFloat lastScale;
static BOOL updating;
static NSString *adapter = @"none";

static BOOL unity_resize_available(UIView *view) {
    Class unity = NSClassFromString(@"UnityView");
    if (!unity || ![view isKindOfClass:unity]) return NO;
    NSMethodSignature *signature = [view methodSignatureForSelector:@selector(onUpdateSurfaceSize:)];
    return signature && signature.numberOfArguments == 3
        && strcmp(signature.methodReturnType, @encode(void)) == 0
        && strcmp([signature getArgumentTypeAtIndex:2], @encode(CGSize)) == 0;
}

static CGSize unity_surface_points(UIView *view) {
    if (view != renderView || !mulg_graphics_forced_resolution_enabled()) return view.bounds.size;
    return unity_resize_points(view.bounds.size, view.contentScaleFactor, mulg_graphics_forced_target());
}

// Unity also sends onUpdateSurfaceSize: from layoutSubviews, after our
// explicit resize. Keep those notifications consistent with the same target.
static IMP previousUnityUpdate;
static unsigned correctedUpdates;

static BOOL view_method(UIView *view, SEL selector, const char *result, const char *argument, NSUInteger count) {
    NSMethodSignature *signature = [view methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != count + 2 || strcmp(signature.methodReturnType, result)) return NO;
    for (NSUInteger i = 0; i < count; i++) if (strcmp([signature getArgumentTypeAtIndex:i + 2], argument)) return NO;
    return YES;
}

// Unity's view starts upright and turns only with the device. On a Mac nothing turns, and the engine
// keeps every landscape size on its side (2160x3840 for 4K). Turn the view with its own rotation
// methods, before it reports a size, to the shape the player picked.
static void unity_match_orientation(UIView *view) {
    if (!mulg_graphics_forced_resolution_enabled()) return;
    MulgForcedSize target = mulg_graphics_forced_target();
    if (target.width < 32 || target.height < 32 || target.width == target.height) return;
    SEL content = NSSelectorFromString(@"contentOrientation"), did = NSSelectorFromString(@"didRotate");
    SEL will = NSSelectorFromString(@"willRotateToOrientation:fromOrientation:");
    if (!view_method(view, content, @encode(int), NULL, 0) || !view_method(view, did, @encode(void), NULL, 0) ||
        !view_method(view, will, @encode(void), @encode(NSInteger), 2)) return;
    // Unity's ScreenOrientation: 1 and 2 are upright, 3 and 4 landscape.
    int current = ((int (*)(id, SEL))objc_msgSend)(view, content);
    BOOL landscape = target.width > target.height;
    if (current < 1 || current > 4 || (current >= 3) == landscape) return;
    // From "unknown", the view takes the new orientation as it is.
    ((void (*)(id, SEL, NSInteger, NSInteger))objc_msgSend)(view, will,
        landscape ? UIInterfaceOrientationLandscapeRight : UIInterfaceOrientationPortrait, UIInterfaceOrientationUnknown);
    ((void (*)(id, SEL))objc_msgSend)(view, did);
}

static void unity_update_size(UIView *view, SEL selector, CGSize size) {
    if (NSThread.isMainThread && view == renderView) unity_match_orientation(view);
    if (NSThread.isMainThread && view == renderView && CGSizeEqualToSize(size, view.bounds.size)) {
        CGSize corrected = unity_surface_points(view);
        if (!CGSizeEqualToSize(size, corrected)) {
            size = corrected;
            correctedUpdates++;
        }
    }
    ((void (*)(id, SEL, CGSize))previousUnityUpdate)(view, selector, size);
}

static void notify_renderer(UIView *view) {
    if (unity_resize_available(view)) {
        // UnityView's normal resize entry point reports bounds * contentScaleFactor to
        // the engine AND sets the Metal drawable. layoutSubviews alone may skip scale-only
        // changes because the logical bounds did not change. Let Unity rebuild its own
        // attachments during its next render loop; never mutate engine ivars or GPU targets.
        adapter = @"UnityView.onUpdateSurfaceSize";
        if (!previousUnityUpdate && view == renderView) {
            mulg_swizzle_checked_owned("graphics", NSClassFromString(@"UnityView"), @selector(onUpdateSurfaceSize:),
                (IMP)unity_update_size, &previousUnityUpdate, @encode(void), @[@(@encode(CGSize))]);
        }
        ((void (*)(id, SEL, CGSize))objc_msgSend)(view, @selector(onUpdateSurfaceSize:), unity_surface_points(view));
    } else if ([view isKindOfClass:MTKView.class]) {
        adapter = @"MTKView.drawableSize";
        CGSize bounds = view.bounds.size;
        CGFloat scale = view.contentScaleFactor;
        // Use MTKView's setter, which also updates its depth/MSAA attachments and delegate.
        ((MTKView *)view).drawableSize = CGSizeMake(floor(bounds.width * scale), floor(bounds.height * scale));
    } else {
        adapter = @"UIView.layout";
    }
    [view setNeedsLayout];
}

void mulg_graphics_update_render_surface(CAMetalLayer *layer, int pixelHeight) {
    NSCAssert(NSThread.isMainThread, @"Render view updates require the main thread");
    if (updating) return;
    UIView *view = [layer.delegate isKindOfClass:UIView.class] ? (UIView *)layer.delegate : nil;
    // Zero is an explicit release. Otherwise wait for an attached render view rather
    // than undoing the current size while UIKit is changing window visibility.
    if (pixelHeight == 0) {
        view = nil;
    } else if (view.layer != layer || !view.window || view.window.hidden) {
        return;
    }
    updating = YES;
    @try {
        if (renderView && renderView != view) {
            UIView *old = renderView;
            old.contentScaleFactor = savedViewScale;
            old.layer.contentsScale = savedLayerScale;
            renderView = nil;
            if (old.window && !old.window.hidden) notify_renderer(old);
            lastBounds = CGSizeZero;
            lastScale = 0;
        }
        if (!view) { adapter = @"none"; return; }
        CGSize bounds = view.bounds.size;
        if (!isfinite(bounds.width) || !isfinite(bounds.height) || bounds.width <= 0 || bounds.height <= 0) return;
        // Unity truncates points * scale to integer pixels. nextafter avoids losing a row
        // to floating point roundoff (2159 instead of 2160).
        CGFloat scale = pixelHeight < 0 ? 1 : nextafter((double)pixelHeight / bounds.height, INFINITY);
        if (!isfinite(scale) || bounds.width * scale > 16384 || bounds.height * scale > 16384) return;
        if (renderView != view) {
            renderView = view;
            savedViewScale = view.contentScaleFactor;
            savedLayerScale = view.layer.contentsScale;
            lastBounds = CGSizeZero;
            lastScale = 0;
        }
        if (CGSizeEqualToSize(lastBounds, bounds) && fabs(lastScale - scale) < 1e-9
            && fabs(view.contentScaleFactor - scale) < 1e-9 && fabs(layer.contentsScale - scale) < 1e-9) return;
        lastBounds = bounds;
        lastScale = scale;
        view.contentScaleFactor = scale;
        layer.contentsScale = scale;
        notify_renderer(view);
    } @finally {
        updating = NO;
    }
}

void mulg_graphics_request_unity_surface_rebuild(void) {
    NSCAssert(NSThread.isMainThread, @"Render view updates require the main thread");
    if (updating) return;
    UIView *view = renderView;
    if (!view || !view.window || view.window.hidden || !unity_resize_available(view)) return;
    // The same entry point a resize uses: Unity marks its surface for recreation and rebuilds it,
    // with its own parameters, on its next frame.
    ((void (*)(id, SEL, CGSize))objc_msgSend)(view, @selector(onUpdateSurfaceSize:), unity_surface_points(view));
}

// MARK: - Full resolution (graphics.fullResolution)

// Engines may pick a lower view scale than the screen's from their own device tables (Unreal's
// r.MobileContentScaleFactor gave 1.5 on a 2x Mac), which renders below full resolution with
// nothing in Mulg switched on. While the guard is on, a Metal-backed view never goes below the
// screen's native scale, and the selected resolution's scale replaces the engine's on that view.
static IMP previous_set_content_scale;
static _Atomic(int) full_resolution_guard = 1;
static _Atomic(int) raised_count;

/// Web content (WebGL and video layers in a page, a verification puzzle's canvas) keeps the scale
/// WebKit chose: WebKit maps the pointer and lays the page out at that scale, so raising it alone
/// draws the page at one size and hit-tests it at another.
static BOOL is_web_content_view(UIView *view) {
    static Class webView;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ webView = objc_lookUpClass("WKWebView"); });
    if (webView == Nil) return NO;
    for (UIView *current = view; current != nil; current = current.superview) {
        if ([current isKindOfClass:webView]) return YES;
    }
    return NO;
}

static void mulg_view_set_content_scale(UIView *self, SEL _cmd, CGFloat scale) {
    CGFloat wanted = scale;
    if (!updating && isfinite(scale) && scale > 0 && [self.layer isKindOfClass:CAMetalLayer.class]
        && !is_web_content_view(self)) {
        if (self == renderView && lastScale > 0) {
            // Keep the latest external request for when fixed resolution is released.
            // Ignore echoes of our own scale and our updating/restoration calls.
            if (fabs(scale - lastScale) >= 1e-9) {
                savedViewScale = scale;
                savedLayerScale = scale;
            }
            wanted = lastScale;
        } else if (atomic_load_explicit(&full_resolution_guard, memory_order_relaxed)) {
            UIScreen *screen = self.window.screen ?: UIScreen.mainScreen;
            CGFloat native = screen.nativeScale;
            if (isfinite(native) && native > scale) wanted = native;
        }
        if (wanted != scale && atomic_fetch_add(&raised_count, 1) == 0) {
            os_log_t log = os_log_create("io.mulg", "graphics");
            os_log(log, "%{public}@ asked for view scale %.2f, using %.2f (full resolution)",
                   NSStringFromClass(self.class), scale, wanted);
        }
    }
    ((void (*)(id, SEL, CGFloat))previous_set_content_scale)(self, _cmd, wanted);
}

BOOL mulg_graphics_install_full_resolution_hook(void) {
    __unsafe_unretained Class view = objc_lookUpClass("UIView");
    return mulg_swizzle_checked_owned("graphics", view, @selector(setContentScaleFactor:),
        (IMP)mulg_view_set_content_scale, &previous_set_content_scale, @encode(void),
        @[@(@encode(CGFloat))]) == MulgSwizzleResultReplaced;
}

void mulg_graphics_set_full_resolution(BOOL enabled) {
    atomic_store(&full_resolution_guard, enabled ? 1 : 0);
}

int mulg_graphics_full_resolution_raises(void) {
    return atomic_load(&raised_count);
}

NSDictionary *mulg_graphics_render_surface_report(CAMetalLayer *layer) {
    UIView *view = [layer.delegate isKindOfClass:UIView.class] ? (UIView *)layer.delegate : nil;
    return @{@"renderViewClass": view ? NSStringFromClass(view.class) : @"none",
        @"viewContentScale": @(view.contentScaleFactor), @"layerContentsScale": @(layer.contentsScale),
        @"resolutionAdapter": adapter ?: @"none", @"unityCorrectedLayoutUpdates": @(correctedUpdates),
        @"requestedViewPixelWidth": @(floor(view.bounds.size.width * view.contentScaleFactor)),
        @"requestedViewPixelHeight": @(floor(view.bounds.size.height * view.contentScaleFactor))};
}
#else
BOOL mulg_graphics_install_unreal_size(int width, int height) { return NO; }
NSDictionary *mulg_graphics_unreal_report(void) { return @{}; }
BOOL mulg_graphics_install_full_resolution_hook(void) { return NO; }
void mulg_graphics_set_full_resolution(BOOL enabled) {}
int mulg_graphics_full_resolution_raises(void) { return 0; }
void mulg_graphics_update_render_surface(CAMetalLayer *layer, int pixelHeight) {}
void mulg_graphics_request_unity_surface_rebuild(void) {}
NSDictionary *mulg_graphics_render_surface_report(CAMetalLayer *layer) { return @{}; }
#endif
