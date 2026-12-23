// Reversible upstream scene-resolution presets for stripped Unity custom renderers.
// Only the game's in-memory preset is changed. Its publisher and normal camera update
// retain ownership of scene, depth, lighting, post-processing and projection resources.
#import "MulgNativeSceneResolution.h"
#import "MulgGraphicsHooks.h"
#include <dlfcn.h>
#include <os/log.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <math.h>
#include <objc/runtime.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/param.h>
#include "MulgScenePublisherDiscovery.h"

// Bound to the installed game by MulgScenePublisherDiscovery.h. No game version is listed here.
static ScenePublisher scene;
static struct {
    void *(*settings)(void);
    int32_t (*quality)(void), (*platform)(void), (*width)(void), (*height)(void);
    bool (*lowerResolution)(void), (*hasPatch)(int32_t);
    void (*publish)(void);
    void (*requestOutput)(uint32_t, uint32_t);
    void (*renderingSize)(int32_t *, int32_t *);
    void *(*screenManager)(void);
    uintptr_t slide;
} mobile;
static struct {
    BOOL owned, restoring, yielded, acknowledged, stateReadable;
    MulgForcedSize original, applied, observed, resolved, natural;
    unsigned int requests, restorations, conflicts, waiting;
    /// Checks (one a second) the accepted size has held, and checks left before trying again.
    unsigned int steady, pause, pauses;
    MulgNativeSceneState state;
} mobileOutput;
static NSString *mobileOutputReason = @"Not requested";
// The engine keeps both objects reachable. Each use looks the record up again through the
// engine's own list, so a record the game dropped is never touched.
static struct {
    void *record, *settings;
    MulgForcedSize original, replacement;
    float originalScale;
} mobileOwned;
typedef enum { SearchNotStarted, SearchRunning, SearchFinished } SearchState;
static _Atomic(int) searchState;
static SceneSearchResult searchResult;
static BOOL mobileResolved, mobileSupported, mobileYielded, mobileFailed;
static MulgForcedSize mobileSynchronized;
static unsigned int mobileApplications, mobileRestorations;
static unsigned int mobileConflicts, mobileSteady, mobileRetry;
static float mobileObservedScale;
static MulgForcedSize mobileObservedScreen;
static NSString *mobileReason = @"Not requested";

// Read volatile managed references without trusting an arbitrary pointer chain.
static BOOL mobile_read(const void *source, void *destination, size_t size) {
    if (!source) return NO;
    mach_vm_size_t copied = 0;
    return mach_vm_read_overwrite(mach_task_self(), (mach_vm_address_t)source, size,
        (mach_vm_address_t)destination, &copied) == KERN_SUCCESS && copied == size;
}
static void *mobile_reference(const void *object, size_t offset) {
    void *value = NULL;
    if (object) mobile_read((const uint8_t *)object + offset, &value, sizeof value);
    return value;
}
/// Follows a chain the publisher itself loads. NULL while any link is missing.
static void *mobile_follow(const ScenePath *path) {
    void *value = path->fromCall ? ((void *(*)(void))(mobile.slide + (uintptr_t)path->root))()
                                 : mobile_reference((void *)(mobile.slide + (uintptr_t)path->root), 0);
    for (unsigned i = 0; value && i < path->hops; i++) value = mobile_reference(value, (size_t)path->offsets[i]);
    return value;
}
static BOOL mobile_equal(MulgForcedSize a, MulgForcedSize b) {
    return a.width == b.width && a.height == b.height;
}
static BOOL mobile_valid(MulgForcedSize size) {
    return size.width >= 32 && size.height >= 32 && size.width <= 16384 && size.height <= 16384;
}
// Unity initializes the explicit rendering request to -1/-1. Its getter uses
// the natural surface for either -1/-1 or 0/0; only positive values override it.
// Keep the raw snapshot for diagnostics, but use the API's 0/0 native request
// for restoration: passing unsigned -1 would request an enormous resolution.
static BOOL mobile_native_request(MulgForcedSize size) {
    return mobile_equal(size, (MulgForcedSize){-1, -1}) || mobile_equal(size, (MulgForcedSize){0, 0});
}
static BOOL mobile_same_request(MulgForcedSize a, MulgForcedSize b) {
    return mobile_equal(a, b) || (mobile_native_request(a) && mobile_native_request(b));
}
static BOOL mobile_close(float a, float b) {
    return isfinite(a) && isfinite(b) && fabsf(a - b) < 0.0001f;
}
static BOOL mobile_record(void *record, MulgForcedSize *size) {
    MulgForcedSize value;
    if (!record || !mobile_read((uint8_t *)record + scene.recordWidth, &value, sizeof value) || !mobile_valid(value)) return NO;
    *size = value;
    return YES;
}
static BOOL mobile_scale(void *settings, float *value) {
    return settings && mobile_read((uint8_t *)settings + scene.scale, value, sizeof *value) &&
        isfinite(*value) && *value >= 0.1f && *value <= 2.0f;
}

#if defined(__arm64__)
/// The image that holds Unity's own view class, once. Players that export IL2CPP's API are
/// served by the typed scene-scale adapter instead.
static void mobile_start_search(void) {
    Class view = objc_lookUpClass("UnityView");
    if (!view) view = objc_lookUpClass("UnityAppController");
    Dl_info info;
    if (!view || !dladdr((__bridge const void *)view, &info) || !info.dli_fbase) return;
    const struct mach_header_64 *header = info.dli_fbase;
    if (header->magic != MH_MAGIC_64 || header->cputype != CPU_TYPE_ARM64) return;
    SceneImage image = {0};
    BOOL mapped = NO;
    const struct linkedit_data_command *table = NULL;
    const struct segment_command_64 *linkedit = NULL;
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
        if (command->cmd == LC_FUNCTION_STARTS) table = (const void *)command;
        if (command->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *segment = (const void *)command;
        if (!strncmp(segment->segname, "__LINKEDIT", sizeof segment->segname)) linkedit = segment;
        if (strncmp(segment->segname, "__TEXT", sizeof segment->segname)) continue;
        image.slide = (uintptr_t)header - (uintptr_t)segment->vmaddr;
        image.base = segment->vmaddr;
        mapped = YES;
        const struct section_64 *section = (const void *)(segment + 1);
        for (uint32_t j = 0; j < segment->nsects; j++) {
            if (!strncmp(section[j].sectname, "__text", sizeof section[j].sectname)) {
                image.text = section[j].addr; image.textSize = section[j].size;
            } else if (!strncmp(section[j].sectname, "__cstring", sizeof section[j].sectname)) {
                image.strings = section[j].addr; image.stringsSize = section[j].size;
            }
        }
    }
    BOOL searchable = mapped && image.textSize && image.stringsSize && table && linkedit &&
        table->dataoff >= linkedit->fileoff && table->dataoff - linkedit->fileoff + table->datasize <= linkedit->filesize &&
        !dlsym(RTLD_DEFAULT, "il2cpp_resolve_icall");
    // Nothing to search: other Unity games keep their own path without a pause.
    if (!searchable) { atomic_store(&searchState, SearchFinished); return; }
    atomic_store(&searchState, SearchRunning);
    const uint8_t *starts = (const uint8_t *)(image.slide + (uintptr_t)(linkedit->vmaddr + table->dataoff - linkedit->fileoff));
    size_t size = table->datasize;
    // Reads the whole code section once. Keep that off the main thread.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        searchResult = scene_search(image, starts, size, &scene);
        mobile.slide = image.slide;
        atomic_store_explicit(&searchState, SearchFinished, memory_order_release);
    });
}
#else
static void mobile_start_search(void) {}
#endif

static BOOL mobile_resolve(void) {
    if (mobileResolved) return mobileSupported;
    // A framework can load after the first probe, so a missing class is asked for again.
    if (atomic_load_explicit(&searchState, memory_order_acquire) == SearchNotStarted) mobile_start_search();
    if (atomic_load_explicit(&searchState, memory_order_acquire) != SearchFinished) return NO;
    mobileResolved = YES;
    if (searchResult != SceneSearchFound) return NO;
#define MOBILE_BIND(field, address) mobile.field = (__typeof__(mobile.field))(mobile.slide + (uintptr_t)(address))
    MOBILE_BIND(settings, scene.settings);
    MOBILE_BIND(quality, scene.quality);
    MOBILE_BIND(platform, scene.platform);
    MOBILE_BIND(width, scene.width);
    MOBILE_BIND(height, scene.height);
    if (scene.lower) MOBILE_BIND(lowerResolution, scene.lower);
    if (scene.hasPatch) MOBILE_BIND(hasPatch, scene.hasPatch);
    MOBILE_BIND(publish, scene.publish);
    MOBILE_BIND(requestOutput, scene.requestOutput);
    MOBILE_BIND(renderingSize, scene.renderingSize);
    MOBILE_BIND(screenManager, scene.screenManager);
#undef MOBILE_BIND
    return mobileSupported = YES;
}
static BOOL mobile_searching(void) {
    return !mobileResolved && atomic_load(&searchState) != SearchNotStarted;
}
static BOOL mobile_patched(void) {
    if (mobile.hasPatch) for (unsigned i = 0; i < scene.patchCount; i++) if (mobile.hasPatch(scene.patches[i])) return YES;
    return NO;
}

typedef struct { void *record, *settings; MulgForcedSize size, screen; float scale; } MobileCandidate;

/// The game's own functions may run only after it created the objects they use.
static BOOL mobile_metadata_ready(void) {
    for (unsigned i = 0; i < scene.classCount; i++) {
        uint8_t *klass = mobile_reference((void *)(mobile.slide + (uintptr_t)scene.classes[i].slot), 0);
        uint8_t initialized = 0;
        if (!klass || !mobile_read(klass + scene.classes[i].flag, &initialized, 1) ||
            (i < scene.publisherClasses && !initialized)) return NO;
    }
    for (unsigned i = 0; i < scene.requiredCount; i++) if (!mobile_follow(&scene.required[i])) return NO;
    return YES;
}

BOOL mulg_mobile_preset_output_owns_values(void) {
    return mobileOutput.owned || mulg_post_process_output_owns_values();
}

static MulgNativeSceneState mobile_output_result(MulgNativeSceneState state, NSString *reason) {
    mobileOutput.state = state; mobileOutputReason = reason; return state;
}

MulgNativeSceneState mulg_mobile_preset_output_update(BOOL enabled) {
    if (!mobile_resolve()) {
        MulgNativeSceneState other = mulg_post_process_output_update(enabled);
        // Hold the generic request for the moment the search takes: two owners would conflict.
        return enabled && other == MulgNativeSceneUnsupported && mobile_searching() ? MulgNativeSceneWaiting : other;
    }
    if (!enabled && !mobileOutput.owned) {
        mobileOutput.yielded = NO; mobileOutput.conflicts = 0;
        return mobile_output_result(MulgNativeSceneRestored, @"No native output request is owned");
    }
    if (!mobile_metadata_ready()) return mobile_output_result(MulgNativeSceneWaiting, @"Waiting for the initialized Unity player");
    void *manager = mobile.screenManager();
    if (!manager || !mobile_reference(mobile_reference(manager, 0), scene.managerMethod))
        return mobile_output_result(MulgNativeSceneWaiting, @"Waiting for Unity's screen manager");
    const uint8_t *state = (const uint8_t *)(mobile.slide + (uintptr_t)scene.outputState);
    MulgForcedSize natural = {0}, current = {0};
    BOOL naturalRead = mobile_read(state + scene.naturalOffset, &natural, sizeof natural);
    BOOL currentRead = mobile_read(state + scene.requestedOffset, &current, sizeof current);
    mobileOutput.stateReadable = naturalRead && currentRead;
    mobileOutput.natural = natural;
    mobileOutput.observed = current;
    if (!mobileOutput.stateReadable)
        return mobile_output_result(MulgNativeSceneWaiting, @"The engine rendering-resolution state is not readable yet");
    mobile.renderingSize(&mobileOutput.resolved.width, &mobileOutput.resolved.height);
    if (!mobile_native_request(current) && !mobile_valid(current))
        return mobile_output_result(MulgNativeSceneUnsupported, @"The engine has an unrecognized explicit resolution request");
    // A zero natural size is the verified image's initial state. The initialized
    // ScreenManager accepts the first explicit request before that fallback is
    // populated; requiring it here prevents the very request that initializes it.
    if (!mobile_valid(natural) && !mobile_equal(natural, (MulgForcedSize){0, 0}) && !mobile_valid(current))
        return mobile_output_result(MulgNativeSceneUnsupported, @"The engine has an unrecognized natural resolution");
    if (!enabled) {
        mobileOutput.yielded = NO; mobileOutput.conflicts = 0;
        if (!mobileOutput.owned) return mobile_output_result(MulgNativeSceneRestored, @"No native output request is owned");
        if (!mobile_same_request(current, mobileOutput.applied) && !mobile_same_request(current, mobileOutput.original)) {
            mobileOutput.owned = NO; mobileOutput.restoring = NO;
            return mobile_output_result(MulgNativeSceneRestored, @"The game's newer output request was preserved");
        }
        if (!mobileOutput.restoring) {
            // This platform API explicitly supports 0x0 ("Requesting Native Resolution").
            // It queues the ordinary ScreenManager request; no display, texture or camera field is written.
            MulgForcedSize restore = mobile_native_request(mobileOutput.original)
                ? (MulgForcedSize){0, 0} : mobileOutput.original;
            mobile.requestOutput(restore.width, restore.height);
            mobileSynchronized = (MulgForcedSize){0, 0};
            mobileOutput.restoring = YES; mobileOutput.waiting = 0; mobileOutput.restorations++;
            return mobile_output_result(MulgNativeSceneWaiting, @"Unity was asked to restore its original rendering request");
        }
        if (mobile_same_request(current, mobileOutput.original)) {
            // Recompute the original scene policy for the restored surface, rather than
            // retaining the previous output's scale while waiting for a game UI event.
            float scale;
            if (!mulg_mobile_preset_scene_owns_values() && !mobile_patched() &&
                mobile_scale(mobile.settings(), &scale)) mobile.publish();
            mobileOutput.owned = NO; mobileOutput.restoring = NO;
            return mobile_output_result(MulgNativeSceneRestored, @"Unity restored its original rendering request");
        }
        return mobile_output_result(++mobileOutput.waiting > 30 ? MulgNativeSceneFailed : MulgNativeSceneWaiting,
                                    @"Waiting for Unity to acknowledge output restoration");
    }
    MulgForcedSize wanted = mulg_graphics_forced_target();
    if (!mobile_valid(wanted)) return mobile_output_result(MulgNativeSceneWaiting, @"Waiting for the selected output dimensions");
    if (mobileOutput.yielded && mobile_equal(wanted, mobileOutput.applied)) {
        if (mobileOutput.pause && --mobileOutput.pause)
            return mobile_output_result(MulgNativeSceneOverridden, @"The game repeatedly replaced the native output request");
        // The fight may have been one loading screen. One more try; a loss pauses twice as long.
        mobileOutput.yielded = NO; mobileOutput.conflicts = 2;
    }
    if (!mobile_equal(wanted, mobileOutput.applied)) { mobileOutput.yielded = NO; mobileOutput.conflicts = 0; }
    if (mobileOutput.owned && !mobileOutput.restoring && mobile_equal(wanted, mobileOutput.applied)) {
        if (mobile_equal(current, wanted)) {
            mobileOutput.acknowledged = YES;
            // Games ask for their own size again on loading screens, minutes apart. Only quick,
            // repeated replacements are a fight.
            if (++mobileOutput.steady >= 5) { mobileOutput.conflicts = 0; mobileOutput.pauses = 0; }
            return mobile_output_result(MulgNativeSceneApplied, @"Unity accepted the selected rendering dimensions");
        }
        if (!mobileOutput.acknowledged && mobile_same_request(current, mobileOutput.original))
            return mobile_output_result(++mobileOutput.waiting > 30 ? MulgNativeSceneFailed : MulgNativeSceneWaiting,
                                        @"Waiting for Unity to acknowledge the selected rendering dimensions");
        // A game-owned request changed. Bound retries instead of creating an endless resize loop.
        mobileOutput.owned = NO;
        mobileOutput.steady = 0;
        if (++mobileOutput.conflicts >= 3) {
            mobileOutput.yielded = YES;
            mobileOutput.pause = 10u << MIN(mobileOutput.pauses, 4u);
            mobileOutput.pauses++;
            return mobile_output_result(MulgNativeSceneOverridden, @"The game's newer output request was preserved");
        }
    }
    if (!mobileOutput.owned && mobile_equal(current, wanted)) {
        mobileOutput.applied = wanted;
        return mobile_output_result(MulgNativeSceneApplied, @"The game already requests the selected rendering dimensions");
    }
    if (!mobileOutput.owned) mobileOutput.original = current;
    // Changing 4K to 5K retains the original snapshot, including native -1/-1 or 0/0.
    mobileOutput.owned = YES; mobileOutput.restoring = NO;
    mobileOutput.acknowledged = NO; mobileOutput.steady = 0;
    mobileOutput.applied = wanted; mobileOutput.waiting = 0;
    mobile.requestOutput(wanted.width, wanted.height); mobileOutput.requests++;
    mobileSynchronized = (MulgForcedSize){0, 0}; // The same size again is still a new surface.
    return mobile_output_result(MulgNativeSceneWaiting, @"Unity was asked to render at the selected dimensions");
}

NSDictionary *mulg_mobile_preset_output_report(void) {
    if (!mobileSupported) return mulg_post_process_output_report();
    return @{@"supported": @(mobileSupported), @"state": @(mobileOutput.state), @"reason": mobileOutputReason,
        @"ownsEngineValues": @(mobileOutput.owned), @"requests": @(mobileOutput.requests),
        @"restorations": @(mobileOutput.restorations),
        @"stateReadable": @(mobileOutput.stateReadable), @"acknowledged": @(mobileOutput.acknowledged),
        @"naturalWidth": @(mobileOutput.natural.width), @"naturalHeight": @(mobileOutput.natural.height),
        @"originalWidth": @(mobileOutput.original.width), @"originalHeight": @(mobileOutput.original.height),
        @"requestedWidth": @(mobileOutput.applied.width), @"requestedHeight": @(mobileOutput.applied.height),
        @"observedRequestWidth": @(mobileOutput.observed.width), @"observedRequestHeight": @(mobileOutput.observed.height),
        @"resolvedWidth": @(mobileOutput.resolved.width), @"resolvedHeight": @(mobileOutput.resolved.height)};
}

/// The engine's list of quality records, read again on every use. 0 when it is not usable.
static uint32_t mobile_records(void **records) {
    void *array = mobile_follow(&scene.records);
    uint32_t count = 0;
    if (!array || !mobile_read((uint8_t *)array + scene.count, &count, sizeof count) || !count || count > 32 ||
        !mobile_read((uint8_t *)array + scene.items, records, count * sizeof *records)) return 0;
    return count;
}
static void *mobile_selected_record(int32_t platform) {
    void *records[32];
    uint32_t count = mobile_records(records);
    if (!count) return NULL;
    int32_t index = MAX(0, MIN(mobile.quality() - 1, (int32_t)count - 1));
    if (platform == 3 && index == 4 && mobile.lowerResolution && mobile.lowerResolution()) index = 3;
    // One list holds one type.
    void *type = mobile_reference(records[index], 0);
    for (uint32_t i = 0; i < count; i++) if (!type || mobile_reference(records[i], 0) != type) return NULL;
    return records[index];
}
static BOOL mobile_reachable(void *record) {
    void *records[32];
    uint32_t count = mobile_records(records);
    for (uint32_t i = 0; i < count; i++) if (records[i] == record) return YES;
    return NO;
}

static MulgNativeSceneState mobile_candidate(MobileCandidate *candidate) {
    memset(candidate, 0, sizeof *candidate);
    if (!mobile_resolve()) {
        BOOL searching = mobile_searching();
        mobileReason = searching ? @"Searching the installed engine for its scene-scale publisher" :
            @"This engine has no scene-scale publisher of the known kind";
        return searching ? MulgNativeSceneWaiting : MulgNativeSceneUnsupported;
    }
    if (!mobile_metadata_ready()) {
        mobileReason = @"Waiting for engine metadata and graphics settings";
        return MulgNativeSceneWaiting;
    }
    // Patches can replace the publisher, quality selection, platform, dimensions or scale.
    if (mobile_patched()) {
        mobileReason = @"The game has replaced part of the verified resolution calculation";
        return MulgNativeSceneUnsupported;
    }
    int32_t platform = mobile.platform();
    if (platform != 2 && platform != 3) {
        mobileReason = @"The active renderer does not use the mobile scene-preset publisher";
        return MulgNativeSceneUnsupported;
    }
    candidate->settings = mobile.settings();
    if (!candidate->settings) {
        mobileReason = @"Waiting for the active custom renderer";
        return MulgNativeSceneWaiting;
    }
    candidate->record = mobile_selected_record(platform);
    if (!candidate->record) {
        mobileReason = @"The device scene-resolution presets are unavailable";
        return MulgNativeSceneWaiting;
    }
    candidate->screen = (MulgForcedSize){mobile.width(), mobile.height()};
    mobileObservedScreen = candidate->screen;
    if (!mobile_record(candidate->record, &candidate->size) ||
        !mobile_scale(candidate->settings, &candidate->scale)) {
        mobileReason = @"The scene-preset or renderer-settings type does not match the verified ABI";
        return MulgNativeSceneUnsupported;
    }
    mobileObservedScale = candidate->scale;
    MulgForcedSize requested = mulg_graphics_forced_target();
    if (!mulg_graphics_forced_resolution_enabled() || !mobile_valid(requested) ||
        !mobile_equal(requested, candidate->screen)) {
        mobileReason = @"Waiting for the selected output dimensions to reach the engine screen adapter";
        return MulgNativeSceneWaiting;
    }
    // The renderer's own limits follow the scale: a maximum, then the dynamic-resolution settings.
    // Never disable those behind the user's back. A layout that moved is left out, not guessed.
    float maximum = 0;
    if (mobile_read((uint8_t *)candidate->settings + scene.scale + 4, &maximum, sizeof maximum) &&
        isfinite(maximum) && maximum > 0.05f && maximum < 1) {
        mobileReason = @"The custom renderer has an active scene-resolution limit";
        return MulgNativeSceneUnsupported;
    }
    uint8_t dynamic = 0;
    void *settings = mobile_reference(candidate->settings, scene.scale + 0x10);
    if (settings && mobile_read((uint8_t *)settings + 0x10, &dynamic, 1) && dynamic == 1) {
        mobileReason = @"The game's own dynamic resolution is active";
        return MulgNativeSceneUnsupported;
    }
    mobileReason = @"The engine's scene-scale publisher is available";
    return MulgNativeSceneReady;
}

BOOL mulg_mobile_preset_scene_owns_values(void) { return mobileOwned.record != 0; }

static void mobile_release(void) { memset(&mobileOwned, 0, sizeof mobileOwned); }

static BOOL mobile_restore(void) {
    if (!mobileOwned.record) return YES;
    if (!mobile_metadata_ready()) return NO;
    void *record = mobileOwned.record;
    MulgForcedSize current;
    // The game replaced its list: the old record is gone, and so is the request.
    if (!mobile_reachable(record)) { mobileRestorations++; mobile_release(); return YES; }
    if (!mobile_record(record, &current)) return NO;
    // Restore each still-owned scalar; do not overwrite a game change to the other side.
    if (current.width == mobileOwned.replacement.width)
        memcpy((uint8_t *)record + scene.recordWidth, &mobileOwned.original.width, sizeof current.width);
    if (current.height == mobileOwned.replacement.height)
        memcpy((uint8_t *)record + scene.recordWidth + 4, &mobileOwned.original.height, sizeof current.height);
    mobile.publish();
    // In the unchanged scene, verify the game actually returns to the original scale.
    // A quality/output change instead uses that scene's current game-owned policy.
    if (mobile.settings() == mobileOwned.settings &&
        mobile.width() == mobileOwned.replacement.width && mobile.height() == mobileOwned.replacement.height &&
        mobile_selected_record(mobile.platform()) == record &&
        mobile_record(record, &current) && mobile_equal(current, mobileOwned.original)) {
        float restored = 0;
        if (!mobile_scale(mobileOwned.settings, &restored) ||
            !mobile_close(restored, mobileOwned.originalScale)) return NO;
    }
    mobileRestorations++;
    mobile_release();
    return YES;
}

static void mobile_log(MulgNativeSceneState state);
MulgNativeSceneState mulg_mobile_preset_scene_probe(void) {
    MobileCandidate candidate;
    MulgNativeSceneState state = mobile_candidate(&candidate);
    if (state != MulgNativeSceneReady) mobile_log(state);
    return state;
}

static MulgNativeSceneState scene_update(BOOL enabled) {
    if (!enabled) {
        if (!mobile_restore()) { mobileReason = @"Scene-preset restoration is pending"; return MulgNativeSceneFailed; }
        mobileYielded = mobileFailed = NO; mobileConflicts = 0;
        mobileReason = @"The original scene preset was restored through the game publisher";
        return MulgNativeSceneRestored;
    }
    if (mobileYielded) return MulgNativeSceneOverridden;
    if (mobileFailed) {
        // Restored already. The refusal may have been one loading screen: try again after ten checks.
        if (mobileOwned.record && !mobile_restore()) return MulgNativeSceneFailed;
        if (++mobileRetry < 10) return MulgNativeSceneFailed;
        mobileFailed = NO; mobileRetry = 0;
    }
    MobileCandidate candidate;
    MulgNativeSceneState availability = mobile_candidate(&candidate);
    if (availability != MulgNativeSceneReady) {
        if (!mobile_restore()) return MulgNativeSceneFailed;
        return availability;
    }
    if (mobileOwned.record) {
        BOOL same = candidate.record == mobileOwned.record &&
            candidate.settings == mobileOwned.settings &&
            mobile_equal(candidate.screen, mobileOwned.replacement);
        if (same && mobile_equal(candidate.size, mobileOwned.replacement) && mobile_close(candidate.scale, 1)) {
            mobileReason = @"The game publisher accepted native scene scale; GPU scene-size verification is pending";
            // Only quick, repeated replacements are a fight over the scale.
            if (++mobileSteady >= 5) mobileConflicts = 0;
            return MulgNativeSceneApplied;
        }
        mobileSteady = 0;
        if (same && ++mobileConflicts >= 3) mobileYielded = YES;
        if (!mobile_restore()) return MulgNativeSceneFailed;
        if (mobileYielded) { mobileReason = @"The game repeatedly replaced the scene request; the original preset was restored"; return MulgNativeSceneOverridden; }
        availability = mobile_candidate(&candidate);
        if (availability != MulgNativeSceneReady) return availability;
    }
    // An output resize changes the publisher's denominator, whoever asked for it. Refresh the
    // game's own scale once for each new screen size, before taking a snapshot.
    if (!mobile_equal(candidate.screen, mobileSynchronized)) {
        mobile.publish();
        if (mobile.settings() != candidate.settings || !mobile_scale(candidate.settings, &candidate.scale)) {
            mobileReason = @"The renderer changed while synchronizing its resolution policy";
            return MulgNativeSceneWaiting;
        }
        mobileSynchronized = candidate.screen;
    }
    // Refuse an unexplained baseline. This mirrors RefreshMobileRenderScale's fit and clamp.
    float expected = fminf((float)candidate.size.width / candidate.screen.width,
                          (float)candidate.size.height / candidate.screen.height);
    if (mobile.platform() == 3 && (float)candidate.screen.width / candidate.screen.height < 1.4f)
        expected = sqrtf(((float)candidate.size.width * candidate.size.height) /
                         ((float)candidate.screen.width * candidate.screen.height));
    expected = fminf(1, fmaxf(0.1f, expected));
    if (!mobile_close(expected, candidate.scale)) {
        mobileReason = @"The renderer scale does not match its scene preset; leaving it untouched";
        mobileSynchronized = (MulgForcedSize){0, 0}; // Let the game publish once more before the next check.
        return MulgNativeSceneUnsupported;
    }
    mobileOwned.record = candidate.record; mobileOwned.settings = candidate.settings;
    mobileOwned.original = candidate.size; mobileOwned.replacement = candidate.screen;
    mobileOwned.originalScale = candidate.scale;
    void *record = candidate.record;
    memcpy((uint8_t *)record + scene.recordWidth, &candidate.screen, sizeof candidate.screen);
    mobile.publish();
    float published = 0;
    BOOL accepted = mobile.settings() == mobileOwned.settings &&
        mobile_scale(mobileOwned.settings, &published) && mobile_close(published, 1);
    mobileObservedScale = published;
    if (!accepted) {
        mobileFailed = YES; mobileRetry = 0;
        mobile_restore();
        mobileReason = @"The game did not accept native scene scale; restoration was requested";
        return MulgNativeSceneFailed;
    }
    mobileApplications++;
    mobileReason = @"The game publisher accepted native scene scale; GPU scene-size verification is pending";
    return MulgNativeSceneApplied;
}

/// One line in the system log when the scene's size changes state, so "is it really 4K" has an answer.
static void mobile_log(MulgNativeSceneState state) {
    static MulgNativeSceneState loggedState = (MulgNativeSceneState)-1;
    static NSString *loggedReason;
    static MulgForcedSize loggedScreen;
    if (!mobileSupported || (state == loggedState && mobile_equal(mobileObservedScreen, loggedScreen)
                             && [mobileReason isEqualToString:loggedReason])) return;
    loggedState = state; loggedReason = mobileReason; loggedScreen = mobileObservedScreen;
    float scale = mobileObservedScale;
    os_log(os_log_create("io.mulg", "graphics"),
           "Unity 3D scene: %dx%d of %dx%d (scale %.2f): %{public}@", (int)lroundf(mobileObservedScreen.width * scale),
           (int)lroundf(mobileObservedScreen.height * scale), mobileObservedScreen.width, mobileObservedScreen.height,
           scale, state == MulgNativeSceneApplied ? @"at the picked size" : mobileReason);
}
MulgNativeSceneState mulg_mobile_preset_scene_update(BOOL enabled) {
    MulgNativeSceneState state = scene_update(enabled);
    mobile_log(state);
    return state;
}

NSDictionary *mulg_mobile_preset_scene_report(void) {
    NSString *discovery = mobileSupported ? @"found" : !mobileResolved ? @"searching"
        : searchResult == SceneSearchAmbiguous ? @"ambiguous" : @"not found";
    return @{@"adapter": @"unityMobileScenePreset", @"reason": mobileReason,
        @"discovery": discovery, @"publisherAddress": mobileSupported ? [NSString stringWithFormat:@"0x%llx", scene.publish] : @"",
        @"ownsEngineValues": @(mulg_mobile_preset_scene_owns_values()),
        @"nativeSceneVerified": @NO, @"publishedScale": @(mobileObservedScale),
        @"scaleBefore": @(mobileOwned.originalScale),
        @"engineScreenWidth": @(mobileObservedScreen.width), @"engineScreenHeight": @(mobileObservedScreen.height),
        @"presetWidthBefore": @(mobileOwned.original.width), @"presetHeightBefore": @(mobileOwned.original.height),
        @"presetWidthRequested": @(mobileOwned.replacement.width), @"presetHeightRequested": @(mobileOwned.replacement.height),
        @"requestsAccepted": @(mobileApplications), @"restorations": @(mobileRestorations),
        @"gameFilesModified": @NO, @"gpuResourcesRewritten": @NO};
}
