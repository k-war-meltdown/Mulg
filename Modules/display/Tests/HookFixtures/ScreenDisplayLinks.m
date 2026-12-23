// Unity players built for iOS 27 ask their window scene (or the screen) for the display link that
// runs the game, not CADisplayLink itself. That link must get the same frame-rate rules.
// Catalyst, with the system's own links.
#import <UIKit/UIKit.h>
#import <MulgEngineHooks.h>
#import <MulgDisplayHooks.h>

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "line %d: %s\n", __LINE__, #condition); exit(1); } } while (0)

static BOOL gameCaller; // The system's methods are not the game's; the player's are.
BOOL mulg_engine_is_game_caller(const void *caller) { return gameCaller; }
static int wrapped;
BOOL mulg_engine_display_link_callback_timed(BOOL drivesFrames, double elapsed, double interval, void (^callback)(void)) {
    wrapped++; callback(); return drivesFrames;
}
@interface Player : NSObject { @public int frames; }
- (void)repaintDisplayLink;
@end
@implementation Player
- (void)repaintDisplayLink { frames++; }
@end

int main(void) { @autoreleasepool {
    Class scene = objc_lookUpClass("UIWindowScene");
    Method creation = class_getInstanceMethod(scene, @selector(displayLinkWithTarget:selector:));
    IMP before = creation ? method_getImplementation(creation) : NULL;
    MulgDisplayHook attempted = 0;
    MulgDisplayHook installed = mulg_display_install_hooks(&attempted);
    CHECK(installed & MulgDisplayHookDisplayLinkCreation);
    gameCaller = YES;
    // A 120 FPS target on a 180 Hz screen, which only gives whole divisions (90) by itself.
    MulgDisplayConfig config = {.uncapFrameRate = 1, .capAtTarget = 1, .targetFramesPerSecond = 120, .fixedRefreshRate = 180};
    mulg_display_configure(config);
    Player *player = [Player new];
    NSUInteger tracked = mulg_display_tracked_display_links();
    CADisplayLink *link = [UIScreen.mainScreen displayLinkWithTarget:player selector:@selector(repaintDisplayLink)];
    CHECK(link);
    link.preferredFrameRateRange = CAFrameRateRangeMake(60, 60, 60);
    CHECK(mulg_display_tracked_display_links() == tracked + 1);
    CHECK(link.preferredFrameRateRange.preferred == 180); // Every tick; the cadence delivers 120.
    // The background throttle reaches it too, and gives the game's rate back.
    mulg_display_set_background_throttle(10);
    CHECK(link.preferredFrameRateRange.preferred == 10);
    mulg_display_set_background_throttle(0);
    CHECK(link.preferredFrameRateRange.preferred == 180);
    [link invalidate];
    if (creation) {
        CHECK(installed & MulgDisplayHookSceneDisplayLinkCreation);
        CHECK(method_getImplementation(class_getInstanceMethod(scene, @selector(displayLinkWithTarget:selector:))) != before);
    }
    puts("ok");
} }
