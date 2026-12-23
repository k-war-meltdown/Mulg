// Unity's view starts upright and learns another orientation only when the device is turned, which a
// Mac never does. The engine then stores every landscape size turned on its side: the picture was
// squashed, or the surface was rebuilt for every frame. Catalyst; stands in for Unity's own view
// (UnityView's methods) and engine (UnityReportResizeView, SetResolution, the per-frame check).
#import <UIKit/UIKit.h>
#include "MulgForcedResolution.m"
#include "MulgRenderSurface.m"

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "line %d: %s (request %dx%d, surface %dx%d, rebuilds %d)\n", \
    __LINE__, #condition, request.width, request.height, surface.width, surface.height, rebuilds); exit(1); } } while (0)

MulgSwizzleResult mulg_swizzle_checked_owned(const char *owner, Class cls, SEL selector, IMP replacement, IMP *previous,
                                            const char *returnType, NSArray<NSString *> *arguments) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return MulgSwizzleResultMethodMissing;
    if (method_getImplementation(method) != replacement) {
        IMP old = method_getImplementation(method);
        class_replaceMethod(cls, selector, replacement, method_getTypeEncoding(method));
        if (previous) *previous = old;
    }
    return MulgSwizzleResultReplaced;
}

// The engine: 1 portrait, 2 upside down, 3 and 4 landscape.
static MulgForcedSize request, natural, surface;
static int engineOrientation = 1, rebuilds;
static void engine_turn(void) {
    BOOL upright = engineOrientation < 3;
    if (request.width > 0 && request.height > 0 && (upright ? request.width > request.height : request.width < request.height))
        request = (MulgForcedSize){ request.height, request.width };
}
static void engine_set_resolution(int width, int height) { request = (MulgForcedSize){ width, height }; engine_turn(); }
static void engine_resized(int width, int height, int orientation) {
    engineOrientation = orientation; engine_turn();
    natural = request.width > 0 ? request : (MulgForcedSize){ width, height };
}
static void surface_built(id self, SEL _cmd, int32_t *params) { surface = (MulgForcedSize){ params[1], params[2] }; rebuilds++; }
static void engine_frame(id display) {
    MulgForcedSize wanted = request.width > 0 ? request : natural;
    if (surface.width == wanted.width && surface.height == wanted.height) return;
    int32_t params[10] = {1, wanted.width, wanted.height};
    mulg_recreate_surface(display, @selector(description), params);
}

@interface UnityView : UIView { @public int _curOrientation; UIWindow *_host; BOOL _rotating; }
- (int)contentOrientation;
- (void)onUpdateSurfaceSize:(CGSize)size;
- (void)willRotateToOrientation:(UIInterfaceOrientation)to fromOrientation:(UIInterfaceOrientation)from;
- (void)didRotate;
@end
@implementation UnityView
+ (Class)layerClass { return CAMetalLayer.class; }
- (UIWindow *)window { return _host; }
- (int)contentOrientation { return _curOrientation; }
- (void)onUpdateSurfaceSize:(CGSize)size {
    engine_resized((int)(size.width * self.contentScaleFactor), (int)(size.height * self.contentScaleFactor), _curOrientation);
}
- (void)willRotateToOrientation:(UIInterfaceOrientation)to fromOrientation:(UIInterfaceOrientation)from {
    if (from == UIInterfaceOrientationUnknown) _curOrientation = (int)to; // The numbers match for these.
    _rotating = YES;
}
- (void)didRotate { _rotating = NO; }
@end
@interface HostWindow : NSObject
@property(getter=isHidden) BOOL hidden;
@end
@implementation HostWindow
@end

int main(void) { @autoreleasepool {
    UnityView *view = [[UnityView alloc] initWithFrame:CGRectMake(0, 0, 1628, 915)];
    view->_curOrientation = 1;
    view->_host = (UIWindow *)[HostWindow new];
    NSObject *display = [NSObject new];
    previous_recreate_surface = surface_built;
    CAMetalLayer *layer = (CAMetalLayer *)view.layer;

    mulg_graphics_set_forced_resolution(YES, 3840, 2160);
    mulg_graphics_update_render_surface(layer, 2160);
    engine_set_resolution(3840, 2160);
    for (int i = 0; i < 300; i++) engine_frame(display);
    CHECK(surface.width == 3840 && surface.height == 2160);
    CHECK(rebuilds <= 2 && !view->_rotating);

    // Every window size keeps the picked size, its proportions, and an idle surface.
    const CGSize windows[] = {{1920, 1080}, {1280, 720}, {960, 540}, {2115, 1190}, {1628, 915}, {640, 360}, {2400, 1350}};
    for (size_t i = 0; i < sizeof windows / sizeof *windows; i++) {
        view.frame = CGRectMake(0, 0, windows[i].width, windows[i].height);
        mulg_graphics_update_render_surface(layer, 2160);
        [view onUpdateSurfaceSize:view.bounds.size]; // Unity's own layout pass.
        engine_set_resolution(1920, 1080);           // A loading screen: the game's own size,
        for (int frame = 0; frame < 60; frame++) engine_frame(display);
        CHECK(fabs((double)surface.width / surface.height - 16.0 / 9) < 0.002);
        engine_set_resolution(3840, 2160);           // then the picked one again.
        int before = rebuilds;
        for (int frame = 0; frame < 300; frame++) engine_frame(display);
        CHECK(surface.width == 3840 && surface.height == 2160 && rebuilds - before <= 1);
        // The window shows the surface undistorted.
        CHECK(fabs(view.bounds.size.width / view.bounds.size.height - (double)surface.width / surface.height) < 0.003);
    }

    // An engine that stays on its side whatever the view says: a right picture comes before speed.
    engineOrientation = 1; engine_set_resolution(3840, 2160);
    for (int frame = 0; frame < 50; frame++) engine_frame(display);
    CHECK(surface.width == 3840 && surface.height == 2160);

    // A game played upright stays upright.
    view->_curOrientation = 1;
    view.frame = CGRectMake(0, 0, 540, 960);
    mulg_graphics_set_forced_resolution(YES, 1080, 1920);
    mulg_graphics_update_render_surface(layer, 1920);
    CHECK(view.contentOrientation == 1);
    puts("ok");
} }
