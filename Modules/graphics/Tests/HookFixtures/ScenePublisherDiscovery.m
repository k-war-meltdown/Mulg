// The scene adapter must find a game's own render-scale publisher in whichever version is
// installed. Runs the production code against ScenePublisherEngine.c, linked into this process.
#import <Foundation/Foundation.h>
#import "MulgNativeSceneResolution.h"
#import "MulgGraphicsHooks.h"
#include <unistd.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "line %d: %s\n  scene: %s\n  output: %s\n", __LINE__, #condition, \
        mulg_mobile_preset_scene_report().description.UTF8String, mulg_mobile_preset_output_report().description.UTF8String); \
    exit(1); } } while (0)

typedef struct { void *klass, *monitor; int32_t width, height; } Record;
extern Record engineRecords[5];
extern int32_t engineScreen[2];
extern int publications, outputRequests;
extern _Bool rejectPublish;
void engine_frame(void); void engine_start(void); float engine_scale(void);
void engine_set_ready(_Bool); void engine_set_device(_Bool); void engine_patch(int32_t, _Bool);

// The class every Unity player keeps; it tells the adapter which image is the engine.
@interface UnityView : NSObject
@end
@implementation UnityView
@end

MulgNativeSceneState mulg_post_process_output_update(BOOL enabled) { return MulgNativeSceneUnsupported; }
BOOL mulg_post_process_output_owns_values(void) { return NO; }
NSDictionary *mulg_post_process_output_report(void) { return @{}; }
static MulgForcedSize wanted = {3840, 2160};
MulgForcedSize mulg_graphics_forced_target(void) { return wanted; }
BOOL mulg_graphics_forced_resolution_enabled(void) { return YES; }

static MulgNativeSceneState settle(void) {
    // The engine image is searched off the main thread, once.
    for (int i = 0; i < 500; i++) {
        MulgNativeSceneState state = mulg_mobile_preset_scene_probe();
        if (![mulg_mobile_preset_scene_report()[@"discovery"] isEqual:@"searching"]) return state;
        usleep(10000);
    }
    return MulgNativeSceneFailed;
}

int main(int count, const char **arguments) { @autoreleasepool {
    engine_start();
    if (count > 1) { // An engine without a publisher, or with two, is never touched.
        CHECK(settle() == MulgNativeSceneUnsupported);
        CHECK(mulg_mobile_preset_output_update(YES) == MulgNativeSceneUnsupported);
        CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneUnsupported);
        CHECK(outputRequests == 0 && publications == 0 && engineRecords[3].width == 1920);
        CHECK([mulg_mobile_preset_scene_report()[@"discovery"] isEqual:@(arguments[1])]);
        puts("ok"); return 0;
    }
    // Starting up: nothing in the game may be called before it created its own objects.
    engine_set_ready(0); engine_set_device(0);
    CHECK(settle() == MulgNativeSceneWaiting && publications == 0);
    engine_set_ready(1);
    CHECK(mulg_mobile_preset_scene_probe() == MulgNativeSceneWaiting);
    engine_set_device(1);

    // 4K: first the output, then the scene that is drawn into it.
    CHECK(mulg_mobile_preset_output_update(YES) == MulgNativeSceneWaiting && outputRequests == 1);
    engine_frame();
    CHECK(engineScreen[0] == 3840 && engineScreen[1] == 2160);
    CHECK(mulg_mobile_preset_output_update(YES) == MulgNativeSceneApplied);
    CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneApplied);
    CHECK(engine_scale() == 1 && engineRecords[3].width == 3840 && engineRecords[3].height == 2160);
    CHECK(engineRecords[4].width == 2560); // Only the preset in use changes.
    int settled = publications;
    CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneApplied && publications == settled);

    // Off gives the game its own values back.
    CHECK(mulg_mobile_preset_scene_update(NO) == MulgNativeSceneRestored);
    CHECK(engineRecords[3].width == 1920 && engineRecords[3].height == 1080 && engine_scale() == 0.5f);

    // Off and on again at the same size. The game rescales for each output and never by itself.
    CHECK(mulg_mobile_preset_output_update(NO) == MulgNativeSceneWaiting);
    engine_frame();
    CHECK(mulg_mobile_preset_output_update(NO) == MulgNativeSceneRestored && engineScreen[0] == 1920);
    CHECK(mulg_mobile_preset_output_update(YES) == MulgNativeSceneWaiting);
    engine_frame();
    CHECK(mulg_mobile_preset_output_update(YES) == MulgNativeSceneApplied);
    CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneApplied && engine_scale() == 1);
    CHECK(mulg_mobile_preset_scene_update(NO) == MulgNativeSceneRestored && engine_scale() == 0.5f);

    // Failing inputs: a hotfixed calculation, and a publisher that ignores the request.
    engine_patch(0x9cef2, 1);
    CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneUnsupported && engineRecords[3].width == 1920);
    engine_patch(0x9cef2, 0);
    rejectPublish = 1;
    CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneFailed && engineRecords[3].width == 1920);
    rejectPublish = 0;
    CHECK(mulg_mobile_preset_scene_update(NO) == MulgNativeSceneRestored);
    CHECK(mulg_mobile_preset_scene_update(YES) == MulgNativeSceneApplied && engine_scale() == 1);
    puts("ok");
} }
