#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MulgNativeSceneState) {
    MulgNativeSceneUnsupported = 0,
    MulgNativeSceneWaiting = 1,
    MulgNativeSceneReady = 2,
    MulgNativeSceneApplied = 3,
    MulgNativeSceneRestored = 4,
    MulgNativeSceneFailed = 5,
    MulgNativeSceneOverridden = 6,
    MulgNativeScenePresetStaged = 7,
};

/// A managed entry that spins on a missing handler must not run on the game thread.
BOOL mulg_unity_waits_for_handler(const void * _Nullable method);

/// Main-thread engine API adapters. Probe only inspects metadata and reads engine state.
/// Adapters use engine methods and make no direct writes to GPU resources, camera state or game files.
/// Configure optional Unity lighting and shadow controls before reconciling native scene ownership.
void mulg_native_scene_effect_target(int32_t width, int32_t height);
/// For forced output when native scene scaling is off. Release before handover.
BOOL mulg_native_scene_effects_only(BOOL enabled);
/// Like effects_only, also own verified Unity scalable attachments until release.
typedef BOOL (*MulgUnityPassCheck)(int32_t width, int32_t height);
BOOL mulg_native_scene_forced_effects(MulgUnityPassCheck check, BOOL lightingOnly);
/// Main-thread demand from the latest fallback control check.
BOOL mulg_native_scene_needs_pass_evidence(void);
MulgNativeSceneState mulg_native_scene_probe(void);
MulgNativeSceneState mulg_native_scene_update(BOOL enabled);
BOOL mulg_native_scene_owns_values(void);
NSDictionary<NSString *, id> *mulg_native_scene_report(void);

/// Stripped Unity players with a verified PostProcessLayer ABI.
MulgNativeSceneState mulg_post_process_scene_probe(void);
MulgNativeSceneState mulg_post_process_scene_update(BOOL enabled);
BOOL mulg_post_process_scene_owns_values(void);
BOOL mulg_post_process_scene_drifted(void);
NSDictionary<NSString *, id> *mulg_post_process_scene_report(void);
MulgNativeSceneState mulg_post_process_output_update(BOOL enabled);
BOOL mulg_post_process_output_owns_values(void);
NSDictionary<NSString *, id> *mulg_post_process_output_report(void);

/// Stripped Unity custom renderers with a verified mobile-resolution preset publisher.
MulgNativeSceneState mulg_mobile_preset_scene_probe(void);
MulgNativeSceneState mulg_mobile_preset_scene_update(BOOL enabled);
BOOL mulg_mobile_preset_scene_owns_values(void);
NSDictionary<NSString *, id> *mulg_mobile_preset_scene_report(void);
/// Main Unity surface request for the verified stripped player. Zero restores native size.
MulgNativeSceneState mulg_mobile_preset_output_update(BOOL enabled);
BOOL mulg_mobile_preset_output_owns_values(void);
NSDictionary<NSString *, id> *mulg_mobile_preset_output_report(void);

NS_ASSUME_NONNULL_END
