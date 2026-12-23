// Reversible engine-owned scene scaling. Deliberately separate from legacy forced output
// resolution: a full-size drawable is not proof of a full-size internal scene.
#import "MulgNativeSceneResolution.h"
#include "../../../engine/Sources/MulgEngineHooks/MulgUnityCallPair.h"
#include <dlfcn.h>
#include "../../../engine/Sources/MulgEngineHooks/MulgUnitySymbols.h"
#include <mach/mach_vm.h>
#include <mach/mach.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { TypeVoid = 1, TypeBool = 2, TypeArray = 29, TypeInt32 = 8, TypeFloat = 12, TypeValue = 17, TypeClass = 18, TypeObject = 28, TypeGeneric = 21, MethodStatic = 0x10 };
static struct {
    void *(*domain)(void);
    void *(*attach)(void *);
    void **(*assemblies)(void *, size_t *);
    void *(*image)(void *);
    void *(*klass)(void *, const char *, const char *);
    void *(*method)(void *, const char *, int);
    void *(*parent)(void *);
    void *(*objectClass)(void *);
    void *(*invoke)(void *, void *, void **, void **);
    void *(*unbox)(void *);
    const void *(*returnType)(void *);
    const void *(*paramType)(void *, uint32_t);
    int (*type)(const void *);
    void *(*typeClass)(const void *);
    bool (*byRef)(const void *);
    uint32_t (*flags)(void *, uint32_t *);
    uint32_t (*paramCount)(void *);
    uint32_t (*retain)(void *, bool);
    void *(*target)(uint32_t);
    void (*release)(uint32_t);
    const void *(*classType)(void *);
    void *(*typeObject)(const void *);
    void *(*methods)(void *, void **);
    const char *(*methodName)(void *);
    uintptr_t (*arrayLength)(void *);
} api;

typedef struct { void *get, *set; } ScalarAPI;
typedef struct { void *width, *height, *resize; } DynamicAPI;
// Each setter belongs to the active renderer asset. Resolve exact names and
// signatures only. Some forks expose separate screen-space resolution controls.
typedef struct {
    const char *name, *getter, *setter;
    int type, divisor;
} EffectSpec;
#define EFFECT(name, type, divisor) { #name, "get_" #name, "set_" #name, type, divisor }
static const EffectSpec effects[] = {
    EFFECT(mainLightShadowmapResolution, TypeInt32, 1),
    EFFECT(additionalLightsShadowmapResolution, TypeInt32, 1),
    // A spot light needs one tile and a point light needs six. Keep the
    // renderer's tier ordering and let its atlas packer handle contention.
    EFFECT(additionalLightsShadowResolutionTierHigh, TypeInt32, 2),
    EFFECT(additionalLightsShadowResolutionTierMedium, TypeInt32, 4),
    EFFECT(additionalLightsShadowResolutionTierLow, TypeInt32, 8),
    EFFECT(directionalShadowAtlasResolution, TypeInt32, 1),
    EFFECT(punctualShadowAtlasResolution, TypeInt32, 1),
    EFFECT(areaShadowAtlasResolution, TypeInt32, 1),
    EFFECT(directionalShadowmapResolution, TypeInt32, 1),
    EFFECT(localShadowAtlasResolution, TypeInt32, 1),
    EFFECT(sceneRenderScale, TypeFloat, 1),
    EFFECT(lightingRenderScale, TypeFloat, 1),
    EFFECT(lightBufferRenderScale, TypeFloat, 1),
    EFFECT(gBufferRenderScale, TypeFloat, 1),
    EFFECT(opaqueTextureRenderScale, TypeFloat, 1),
    EFFECT(depthTextureRenderScale, TypeFloat, 1),
    EFFECT(colorTextureRenderScale, TypeFloat, 1),
    EFFECT(motionVectorRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceLightingRenderScale, TypeFloat, 1),
    EFFECT(deferredLightingRenderScale, TypeFloat, 1),
    EFFECT(directLightingRenderScale, TypeFloat, 1),
    EFFECT(indirectLightingRenderScale, TypeFloat, 1),
    EFFECT(globalIlluminationRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceGlobalIlluminationRenderScale, TypeFloat, 1),
    EFFECT(forwardLightingRenderScale, TypeFloat, 1),
    EFFECT(localLightingRenderScale, TypeFloat, 1),
    EFFECT(hdrRenderScale, TypeFloat, 1),
    EFFECT(reflectionRenderScale, TypeFloat, 1),
    EFFECT(planarReflectionRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceReflectionsRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceShadowsRenderScale, TypeFloat, 1),
    EFFECT(contactShadowRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceAmbientOcclusionRenderScale, TypeFloat, 1),
    EFFECT(volumetricShadowRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceReflectionRenderScale, TypeFloat, 1),
    EFFECT(screenSpaceShadowRenderScale, TypeFloat, 1),
    EFFECT(ambientOcclusionRenderScale, TypeFloat, 1),
    EFFECT(volumetricLightingRenderScale, TypeFloat, 1),
    EFFECT(transparentRenderScale, TypeFloat, 1),
    // A renderer may expose a half-size switch instead of a numeric scale.
    // These are resolution policies, never feature-enable or filter switches.
    EFFECT(halfResolutionLighting, TypeBool, 1),
    EFFECT(halfResolutionDeferredLighting, TypeBool, 1),
    EFFECT(halfResolutionVolumetricLighting, TypeBool, 1),
    EFFECT(halfResolutionScreenSpaceReflections, TypeBool, 1),
    EFFECT(halfResolutionScreenSpaceShadows, TypeBool, 1),
    EFFECT(halfResolutionAmbientOcclusion, TypeBool, 1),
    EFFECT(halfResolutionGlobalIllumination, TypeBool, 1),
    EFFECT(halfResolutionHDR, TypeBool, 1),
    EFFECT(lightingHalfResolution, TypeBool, 1),
    EFFECT(screenSpaceReflectionHalfResolution, TypeBool, 1),
    EFFECT(screenSpaceShadowHalfResolution, TypeBool, 1),
    EFFECT(volumetricLightingHalfResolution, TypeBool, 1),
    // The built-in renderer selects an enum, never a pixel dimension.
    EFFECT(shadowResolution, TypeValue, 1),
};
#undef EFFECT
enum { EffectCount = sizeof effects / sizeof *effects, BuiltinShadow = EffectCount - 1 };
typedef struct {
    ScalarAPI property;
    unsigned owner;
    double original, applied, observed;
    BOOL owned, yielded, readable;
} EffectValue;
// Only reference-type settings are reversible. Never edit boxed struct copies.
static const char *const effectOwners[] = {
    "get_lightingSettings", "get_shadowSettings", "get_reflectionSettings",
    "get_renderingSettings", "get_shadowAtlasSettings", "get_renderTextureSettings",
    "get_graphicsSettings", "get_settings", "get_Settings"
};
enum { OwnerCount = sizeof effectOwners / sizeof *effectOwners };
typedef struct { void *getter; uint32_t handle; BOOL checked; } EffectOwner;
static int32_t shadowTarget, effectWidth, effectHeight;
static MulgUnityPassCheck checkPass;
static BOOL recheckPass, needsPassEvidence;

BOOL mulg_native_scene_needs_pass_evidence(void) { return needsPassEvidence; }

// Only collect dependencies if a usable fallback actually consumes them.
// Both the shared Unity path and custom publishers call this on the main thread.
static BOOL matching_pass(void) {
    needsPassEvidence = YES;
    return checkPass(effectWidth, effectHeight);
}

void mulg_native_scene_effect_target(int32_t width, int32_t height) {
    if (checkPass && (width != effectWidth || height != effectHeight)) {
        checkPass(0, 0);
        recheckPass = YES;
    }
    effectWidth = width;
    effectHeight = height;
    shadowTarget = 0;
    if (width < 2 || height < 2 || width > 16384 || height > 16384) return;
    // Square maps use the smallest supported power of two covering the long edge.
    shadowTarget = 256;
    while (shadowTarget < MAX(width, height) && shadowTarget < 8192) shadowTarget *= 2;
}

typedef struct {
    ScalarAPI scale;
    DynamicAPI dynamic;
    void *domain;
    void *pipeline;
    BOOL builtin, usesSceneProperty;
} Capability;
typedef struct {
    ScalarAPI scale;
    DynamicAPI dynamic;
    void *domain;
    uint32_t pipelineHandle;
    float scaleBefore, widthBefore, heightBefore;
    BOOL scaleOwned, dynamicOwned;
    EffectValue values[EffectCount];
    EffectOwner owners[OwnerCount];
} Snapshot;
static Snapshot snapshot;
static BOOL apiReady;
static struct { void *domain, *getter; size_t count; DynamicAPI dynamic; ScalarAPI builtinShadow; } interfaces;
static MulgNativeSceneState state;
static BOOL requested, yielded, failed;
static unsigned int applications, restorations, overrides;
static NSString *reason = @"Not requested";

static BOOL close_value(float a, float b) { return isfinite(a) && isfinite(b) && fabsf(a - b) <= 0.0001f; }
static BOOL valid_scale(float x) { return isfinite(x) && x >= 0.01f && x <= 4.0f; }

static BOOL resolve_api(void) {
    if (apiReady) return YES;
#define LOAD(field, name) api.field = mulg_unity_symbol(name)
    LOAD(domain, "il2cpp_domain_get"); LOAD(attach, "il2cpp_thread_attach");
    LOAD(assemblies, "il2cpp_domain_get_assemblies"); LOAD(image, "il2cpp_assembly_get_image");
    LOAD(klass, "il2cpp_class_from_name"); LOAD(method, "il2cpp_class_get_method_from_name");
    LOAD(parent, "il2cpp_class_get_parent"); LOAD(objectClass, "il2cpp_object_get_class");
    LOAD(invoke, "il2cpp_runtime_invoke"); LOAD(unbox, "il2cpp_object_unbox");
    LOAD(returnType, "il2cpp_method_get_return_type"); LOAD(paramType, "il2cpp_method_get_param");
    LOAD(type, "il2cpp_type_get_type"); LOAD(flags, "il2cpp_method_get_flags");
    LOAD(typeClass, "il2cpp_class_from_type");
    LOAD(byRef, "il2cpp_type_is_byref");
    LOAD(paramCount, "il2cpp_method_get_param_count"); LOAD(retain, "il2cpp_gchandle_new");
    LOAD(target, "il2cpp_gchandle_get_target"); LOAD(release, "il2cpp_gchandle_free");
    LOAD(classType, "il2cpp_class_get_type"); LOAD(typeObject, "il2cpp_type_get_object");
    LOAD(methods, "il2cpp_class_get_methods"); LOAD(methodName, "il2cpp_method_get_name");
    LOAD(arrayLength, "il2cpp_array_length");
#undef LOAD
    apiReady = api.domain && api.attach && api.assemblies && api.image && api.klass && api.method && api.parent
        && api.objectClass && api.invoke && api.unbox && api.returnType && api.paramType && api.type && api.byRef
        && api.flags && api.paramCount && api.retain && api.target && api.release;
    return apiReady;
}

static BOOL typed_signature(void *method, BOOL isStatic, int result, unsigned int arguments, int parameter) {
    if (!method || api.paramCount(method) != arguments) return NO;
    uint32_t implementation = 0;
    if (((api.flags(method, &implementation) & MethodStatic) != 0) != isStatic) return NO;
    const void *type = api.returnType(method);
    if (!type || api.byRef(type) || api.type(type) != result) return NO;
    for (unsigned int i = 0; i < arguments; i++) {
        type = api.paramType(method, i);
        if (!type || api.byRef(type) || api.type(type) != parameter) return NO;
    }
    return !mulg_unity_waits_for_handler(method);
}

static BOOL signature(void *method, BOOL isStatic, int result, unsigned int arguments) {
    return typed_signature(method, isStatic, result, arguments, TypeFloat);
}

// Some IL2CPP players leave a typed property in the metadata but replace its
// implementation with a loop waiting for a managed handler. Calling it from
// the main thread prevents that handler from ever loading. Check only the
// accessor entry at discovery, never invoke the predicate or modify game code.
BOOL mulg_unity_waits_for_handler(const void *method) {
#if defined(__arm64__)
    // MethodInfo begins with methodPointer in these players. Read through
    // Mach so missing or opaque metadata cannot fault the main thread.
    uintptr_t entry = 0;
    mach_vm_size_t copied = 0;
    uint32_t code[16];
    if (!method || mach_vm_read_overwrite(mach_task_self(), (uintptr_t)method, sizeof entry,
            (uintptr_t)&entry, &copied) != KERN_SUCCESS || copied != sizeof entry || !entry || (entry & 3)) return NO;
    if (mach_vm_read_overwrite(mach_task_self(), entry, sizeof code, (uintptr_t)code,
            &copied) != KERN_SUCCESS || copied != sizeof code) return NO;
    for (size_t i = 0; i + 6 < sizeof code / sizeof *code; ++i) {
        const uint32_t *p = code + i;
        if (p[0] == 0xd65f03c0 || (p[0] & 0xfc000000) == 0x14000000) break; // RET or tail call
        // MOV W0,#id; MOV X1,#0; BL check; CBZ W0,back to MOV;
        // same two arguments for BL lookup. No fallback on a missing handler.
        if ((p[0] & 0xffe0001f) == 0x52800000 && p[1] == 0xd2800001 &&
            (p[2] & 0xfc000000) == 0x94000000 && p[3] == 0x34ffffa0 &&
            p[4] == p[0] && p[5] == p[1] && (p[6] & 0xfc000000) == 0x94000000) return YES;
    }
#endif
    return NO;
}

static void *inherited_method(void *klass, const char *name, int count) {
    for (int depth = 0; klass && depth < 16; depth++, klass = api.parent(klass)) {
        void *method = api.method(klass, name, count);
        if (method) return method;
    }
    return NULL;
}

static BOOL read_float(void *method, void *object, float *value) {
    void *exception = NULL;
    void *boxed = api.invoke(method, object, NULL, &exception);
    void *data = boxed && !exception ? api.unbox(boxed) : NULL;
    if (!data) return NO;
    memcpy(value, data, sizeof *value);
    return valid_scale(*value);
}

static BOOL write_float(void *method, void *object, float value) {
    void *arguments[] = { &value }, *exception = NULL;
    api.invoke(method, object, arguments, &exception);
    return exception == NULL;
}

static BOOL read_dynamic(DynamicAPI dynamic, float *width, float *height) {
    return dynamic.resize && read_float(dynamic.width, NULL, width) && read_float(dynamic.height, NULL, height);
}

static BOOL write_dynamic(DynamicAPI dynamic, float width, float height) {
    void *arguments[] = { &width, &height }, *exception = NULL;
    api.invoke(dynamic.resize, NULL, arguments, &exception);
    return exception == NULL;
}

// Some renderers give individual lights a positive shadowCustomResolution.
// Those overrides survive changes to the quality tier. Use Unity's own light
// setters, leaving automatic sizes, disabled shadows and atlas packing to Unity.
typedef struct {
    void *klass, *find, *alive, *active, *shadows, *kind, *get, *set;
} LightAPI;
typedef struct {
    uint32_t handle;
    int32_t original, applied;
    BOOL owned, seen, yielded;
} LightOverride;
static LightAPI lightAPI;
static LightOverride *lights;
static size_t lightCount;
static unsigned int visibleShadowLights;

// Overloaded methods (including Array.GetValue) must be selected by type.
static void *light_method(void *klass, const char *name, BOOL isStatic, int result, int input, void *inputClass) {
    void *iterator = NULL, *method;
    while ((method = api.methods(klass, &iterator))) {
        const char *candidate = api.methodName(method);
        if (!candidate || strcmp(name, candidate) || !typed_signature(method, isStatic, result, 1, input)) continue;
        if (!inputClass || api.typeClass(api.paramType(method, 0)) == inputClass) return method;
    }
    return NULL;
}

static void discover_lights(void *engineImage, void *systemType) {
    if (!engineImage || !systemType || !api.typeClass || !api.classType || !api.typeObject ||
        !api.methods || !api.methodName || !api.arrayLength) return;
    void *object = api.klass(engineImage, "UnityEngine", "Object");
    void *light = api.klass(engineImage, "UnityEngine", "Light");
    void *shadow = api.klass(engineImage, "UnityEngine", "LightShadows");
    void *kind = api.klass(engineImage, "UnityEngine", "LightType");
    if (!object || !light || !shadow || !kind) return;
    LightAPI found = {
        .klass = light,
        .find = light_method(object, "FindObjectsOfType", YES, TypeArray, TypeClass, systemType),
        .alive = light_method(object, "op_Implicit", YES, TypeBool, TypeClass, object),
        .active = inherited_method(light, "get_isActiveAndEnabled", 0),
        .shadows = api.method(light, "get_shadows", 0),
        .kind = api.method(light, "get_type", 0),
        .get = api.method(light, "get_shadowCustomResolution", 0),
        .set = api.method(light, "set_shadowCustomResolution", 1)
    };
    if (found.find && found.alive && signature(found.active, NO, TypeBool, 0) &&
        signature(found.shadows, NO, TypeValue, 0) && api.typeClass(api.returnType(found.shadows)) == shadow &&
        signature(found.kind, NO, TypeValue, 0) && api.typeClass(api.returnType(found.kind)) == kind &&
        signature(found.get, NO, TypeInt32, 0) && typed_signature(found.set, NO, TypeVoid, 1, TypeInt32))
        lightAPI = found;
}

static BOOL light_value(void *method, void *object, void **arguments, void *out, size_t size) {
    void *error = NULL;
    void *value = api.invoke(method, object, arguments, &error);
    void *bytes = value && !error ? api.unbox(value) : NULL;
    if (!bytes) return NO;
    memcpy(out, bytes, size);
    return YES;
}

static BOOL set_light_size(void *light, int32_t size, int32_t *observed) {
    void *args[] = { &size }, *error = NULL;
    api.invoke(lightAPI.set, light, args, &error);
    return light_value(lightAPI.get, light, NULL, observed, sizeof *observed) && !error && *observed == size;
}

static BOOL restore_light(LightOverride *entry) {
    if (!entry->owned) return YES;
    void *light = api.target(entry->handle);
    if (!light) return NO;
    void *args[] = { light };
    bool alive = false;
    if (!light_value(lightAPI.alive, NULL, args, &alive, sizeof alive)) return NO;
    if (alive) {
        int32_t current;
        if (!light_value(lightAPI.get, light, NULL, &current, sizeof current)) return NO;
        if (current == entry->applied && current != entry->original) {
            if (!set_light_size(light, entry->original, &entry->applied)) return NO;
            restorations++;
        }
    }
    entry->owned = NO;
    return YES;
}

static BOOL release_lights(BOOL all, BOOL expiredDomain) {
    size_t kept = 0;
    BOOL success = YES;
    for (size_t i = 0; i < lightCount; ++i) {
        LightOverride entry = lights[i];
        if (expiredDomain) continue;
        if (all || !entry.seen) {
            if (restore_light(&entry)) { api.release(entry.handle); continue; }
            success = NO;
        }
        lights[kept++] = entry;
    }
    lightCount = kept;
    if (!kept) { free(lights); lights = NULL; }
    if (all) visibleShadowLights = 0;
    return success;
}

// Scale only explicit punctual tiles in proportion to an accepted additional-
// lights atlas enlargement. The normalized area of every face can only stay
// the same or shrink. Keep Unity's verified high tier as an upper bound.
// Directional lights can have cascade layouts we cannot derive from Light.
static int32_t punctual_tile(int32_t original, int32_t kind) {
    const EffectValue *atlas = &snapshot.values[1], *high = &snapshot.values[2];
    if (!atlas->owned || !atlas->readable || atlas->yielded || atlas->observed != atlas->applied ||
        atlas->original <= 0 || atlas->applied <= atlas->original ||
        high->owner != atlas->owner || !high->readable || high->yielded || high->observed <= 0 ||
        original <= 0 || (original & (original - 1))) return 0;
    // Unity LightType.Spot and Point. Six square faces need at least a
    // three-by-three grid, rounded down to power-of-two shadow tiles.
    if (kind != 0 && kind != 2) return 0;
    int32_t limit = (int32_t)MIN(high->observed, atlas->applied / (kind == 2 ? 4 : 2));
    int32_t scaled = original;
    while (scaled <= limit / 2 && (double)scaled * 2 * atlas->original <= original * atlas->applied)
        scaled *= 2;
    return scaled > original ? scaled : 0;
}

static BOOL update_light(void *light) {
    bool active;
    int32_t shadows, size, kind;
    if (!light_value(lightAPI.active, light, NULL, &active, sizeof active) || !active ||
        !light_value(lightAPI.shadows, light, NULL, &shadows, sizeof shadows) ||
        (shadows != 1 && shadows != 2)) return YES;
    visibleShadowLights++;
    if (!light_value(lightAPI.kind, light, NULL, &kind, sizeof kind) ||
        !light_value(lightAPI.get, light, NULL, &size, sizeof size)) return YES;
    LightOverride *entry = NULL;
    for (size_t i = 0; i < lightCount; ++i) {
        if (api.target(lights[i].handle) == light) { entry = &lights[i]; break; }
    }
    int32_t wanted = punctual_tile(entry ? entry->original : size, kind);
    if (entry) {
        entry->seen = YES;
        if (entry->yielded) return YES;
        if (size != entry->applied) {
            entry->owned = NO;
            entry->yielded = YES;
            return YES;
        }
        if (size == wanted) return YES;
        if (!restore_light(entry)) return NO;
        size = entry->original;
    }
    if (!wanted || size >= wanted) return YES;
    if (!entry) {
        LightOverride *more = realloc(lights, (lightCount + 1) * sizeof *lights);
        if (!more) return YES;
        lights = more;
        uint32_t handle = api.retain(light, false);
        if (!handle) return YES;
        entry = &lights[lightCount++];
        *entry = (LightOverride){ .handle = handle, .original = size, .seen = YES };
    }
    entry->owned = YES;
    entry->applied = wanted;
    if (set_light_size(light, wanted, &entry->applied)) return YES;
    entry->yielded = YES;
    return restore_light(entry);
}

static BOOL update_lights(void) {
    if (!shadowTarget || !lightAPI.find || !snapshot.values[1].owned || !snapshot.values[2].readable)
        return release_lights(YES, NO);
    const void *type = api.classType(lightAPI.klass);
    void *args[] = { type ? api.typeObject(type) : NULL }, *error = NULL;
    if (!args[0]) return release_lights(YES, NO);
    void *array = api.invoke(lightAPI.find, NULL, args, &error);
    if (!array || error) return release_lights(YES, NO);
    uint32_t root = api.retain(array, false);
    if (!root) return release_lights(YES, NO);
    uintptr_t count = api.arrayLength(array);
    void *get = NULL, *klass = api.objectClass(array);
    for (unsigned depth = 0; depth < 8 && klass && !get; ++depth, klass = api.parent(klass))
        get = light_method(klass, "GetValue", NO, TypeObject, TypeInt32, NULL);
    visibleShadowLights = 0;
    for (size_t i = 0; i < lightCount; ++i) lights[i].seen = NO;
    BOOL success = YES;
    if (get && count <= INT32_MAX) {
        for (int32_t i = 0; i < (int32_t)count; ++i) {
            void *index[] = { &i };
            void *items = api.target(root);
            if (!items) break;
            void *light = api.invoke(get, items, index, &error);
            if (error) break;
            if (light && api.objectClass(light) == lightAPI.klass && !update_light(light)) { success = NO; break; }
        }
    }
    api.release(root);
    return release_lights(NO, NO) && success;
}

typedef enum { NativeScene, EffectsOnly, ForcedEffects } SceneMode;

static MulgNativeSceneState discover(Capability *capability, SceneMode mode) {
    memset(capability, 0, sizeof *capability);
    if (!resolve_api()) { reason = @"No complete, typed engine API is available"; return MulgNativeSceneUnsupported; }
    void *domain = api.domain();
    if (!domain) { reason = @"Waiting for the engine domain"; return MulgNativeSceneWaiting; }
    size_t count = 0;
    void **assemblies = api.assemblies(domain, &count);
    if (!assemblies || !count) { reason = @"Waiting for engine assemblies"; return MulgNativeSceneWaiting; }
    if (count > 16384 || !api.attach(domain)) { reason = @"Invalid engine assembly state"; return MulgNativeSceneUnsupported; }
    capability->domain = domain;
    if (interfaces.domain != domain || interfaces.count != count) {
        if (checkPass) { checkPass(0, 0); recheckPass = YES; }
        memset(&interfaces, 0, sizeof interfaces);
        interfaces.domain = domain; interfaces.count = count;
        void *lightImage = NULL, *systemType = NULL;
        if (snapshot.domain && snapshot.domain != domain) release_lights(YES, YES);
        if (!lightCount) lightAPI = (LightAPI){0};
        for (size_t i = 0; i < count; i++) {
            void *image = api.image(assemblies[i]);
            if (!image) continue;
            if (api.classType && !lightCount) {
                if (!systemType) systemType = api.klass(image, "System", "Type");
                if (!lightImage && api.klass(image, "UnityEngine", "Light")) lightImage = image;
            }
            void *klass = api.klass(image, "UnityEngine.Rendering", "GraphicsSettings");
            void *getter = klass ? api.method(klass, "get_currentRenderPipeline", 0) : NULL;
            if (!getter && klass) getter = api.method(klass, "get_renderPipelineAsset", 0);
            if (getter && api.paramCount(getter) == 0) {
                uint32_t impl = 0;
                const void *type = api.returnType(getter);
                int result = type ? api.type(type) : -1;
                if (type && !api.byRef(type) && (api.flags(getter, &impl) & MethodStatic)
                    && (result == TypeClass || result == TypeObject || result == TypeGeneric)
                    && !mulg_unity_waits_for_handler(getter))
                    interfaces.getter = getter;
            }
            // Optional. A value-type signature alone could be a struct with a
            // different size, so require the actual UnityEngine.ShadowResolution.
            if (api.typeClass) {
                void *quality = api.klass(image, "UnityEngine", "QualitySettings");
                void *shadow = quality ? api.klass(image, "UnityEngine", "ShadowResolution") : NULL;
                if (shadow) {
                    ScalarAPI pair = { api.method(quality, "get_shadowResolution", 0), api.method(quality, "set_shadowResolution", 1) };
                    if (signature(pair.get, YES, TypeValue, 0) && typed_signature(pair.set, YES, TypeVoid, 1, TypeValue)
                        && api.typeClass(api.returnType(pair.get)) == shadow && api.typeClass(api.paramType(pair.set, 0)) == shadow)
                        interfaces.builtinShadow = pair;
                }
            }
            klass = api.klass(image, "UnityEngine", "ScalableBufferManager");
            if (klass) {
                DynamicAPI candidate = { api.method(klass, "get_widthScaleFactor", 0), api.method(klass, "get_heightScaleFactor", 0),
                    api.method(klass, "ResizeBuffers", 2) };
                if (signature(candidate.width, YES, TypeFloat, 0) && signature(candidate.height, YES, TypeFloat, 0)
                    && signature(candidate.resize, YES, TypeVoid, 2)) interfaces.dynamic = candidate;
            }
        }
        if (!lightCount) discover_lights(lightImage, systemType);
    }
    capability->dynamic = interfaces.dynamic;
    // A stripped SRP can retain the complete scalable-buffer API without
    // GraphicsSettings. Missing metadata does not prove a built-in pipeline.
    if (!interfaces.getter && mode == ForcedEffects && capability->dynamic.resize && checkPass) {
        float w, h;
        if (!read_dynamic(capability->dynamic, &w, &h)) return MulgNativeSceneUnsupported;
        if (((snapshot.dynamicOwned && recheckPass) || (w <= 1 && h <= 1 && (w < 1 || h < 1))) &&
            !matching_pass()) {
            reason = @"No matching Metal color/depth group at forced output";
            return MulgNativeSceneWaiting;
        }
        recheckPass = NO;
        return MulgNativeSceneReady;
    }
    if (checkPass && mode == ForcedEffects) checkPass(0, 0);
    if (!interfaces.getter) { reason = @"No verified active-renderer interface"; return MulgNativeSceneUnsupported; }
    void *exception = NULL;
    capability->pipeline = api.invoke(interfaces.getter, NULL, NULL, &exception);
    if (exception) { reason = @"The active-renderer query failed"; return MulgNativeSceneFailed; }
    if (mode != NativeScene) {
        capability->builtin = !capability->pipeline;
        if (mode == EffectsOnly) capability->dynamic = (DynamicAPI){0};
        return MulgNativeSceneReady;
    }
    if (capability->pipeline) {
        void *klass = api.objectClass(capability->pipeline);
        ScalarAPI candidate = { inherited_method(klass, "get_renderScale", 0), inherited_method(klass, "set_renderScale", 1) };
        // Some custom SRPs expose only a scene-specific property. Require
        // a complete pair on the same asset, never mix different properties.
        if (!candidate.get && !candidate.set) {
            capability->usesSceneProperty = YES;
            candidate = (ScalarAPI){ inherited_method(klass, "get_sceneRenderScale", 0),
                                     inherited_method(klass, "set_sceneRenderScale", 1) };
        }
        if (!signature(candidate.get, NO, TypeFloat, 0) || !signature(candidate.set, NO, TypeVoid, 1)) {
            reason = @"The active renderer has no reversible, typed scene-scale property";
            return MulgNativeSceneUnsupported;
        }
        float value;
        if (!read_float(candidate.get, capability->pipeline, &value)) {
            reason = @"The renderer's scene scale could not be read"; return MulgNativeSceneFailed;
        }
        capability->scale = candidate;
    } else {
        capability->builtin = YES;
        if (!capability->dynamic.resize) { reason = @"The built-in renderer exposes no reversible scaling API"; return MulgNativeSceneUnsupported; }
    }
    float width, height;
    if (capability->dynamic.resize && !read_dynamic(capability->dynamic, &width, &height)) {
        reason = @"Dynamic-resolution factors could not be read"; return MulgNativeSceneFailed;
    }
    reason = capability->builtin ? @"Unity dynamic-resolution API available" : @"Unity renderer scene-scale API available";
    return MulgNativeSceneReady;
}

static BOOL read_effect(size_t i, void *pipeline) {
    EffectValue *value = &snapshot.values[i];
    void *exception = NULL;
    value->readable = NO;
    void *boxed = api.invoke(value->property.get, pipeline, NULL, &exception);
    void *data = boxed && !exception ? api.unbox(boxed) : NULL;
    if (!data) return NO;
    if (effects[i].type == TypeFloat) value->observed = *(float *)data;
    else if (effects[i].type == TypeBool) {
        uint8_t flag = *(uint8_t *)data;
        if (flag > 1) return NO;
        value->observed = flag;
    } else value->observed = *(int32_t *)data;
    value->readable = isfinite(value->observed);
    return value->readable;
}

static BOOL write_effect(size_t i, void *pipeline, double wanted) {
    EffectValue *value = &snapshot.values[i];
    float scale = (float)wanted;
    int32_t pixels = (int32_t)wanted;
    bool half = wanted != 0;
    void *arguments[] = { effects[i].type == TypeFloat ? (void *)&scale :
                          effects[i].type == TypeBool ? (void *)&half : (void *)&pixels };
    void *exception = NULL;
    api.invoke(value->property.set, pipeline, arguments, &exception);
    return read_effect(i, pipeline) && !exception && value->observed == wanted;
}

static BOOL restore_effect(size_t i, void *pipeline) {
    EffectValue *value = &snapshot.values[i];
    if (!value->owned) return YES;
    if ((!pipeline && i != BuiltinShadow) || !read_effect(i, pipeline)) return NO;
    if (value->observed == value->applied && value->observed != value->original) {
        if (!write_effect(i, pipeline, value->original)) {
            // Preserve a subsequent game change even after partial restoration.
            if (value->readable && value->observed != value->original) value->applied = value->observed;
            return NO;
        }
    }
    value->owned = NO;
    value->applied = 0;
    return YES;
}

static void *effect_object(void *pipeline, unsigned owner) {
    return owner ? api.target(snapshot.owners[owner - 1].handle) : pipeline;
}

static BOOL refresh_effect_owners(void *pipeline) {
    for (unsigned i = 0; i < OwnerCount; ++i) {
        EffectOwner *slot = &snapshot.owners[i];
        if (!slot->checked) {
            slot->checked = YES;
            void *getter = inherited_method(api.objectClass(pipeline), effectOwners[i], 0);
            if (signature(getter, NO, TypeClass, 0)) slot->getter = getter;
        }
        if (!slot->getter) continue;
        void *error = NULL;
        void *current = api.invoke(slot->getter, pipeline, NULL, &error);
        if (error || current == pipeline) current = NULL;
        void *previous = slot->handle ? api.target(slot->handle) : NULL;
        if (previous == current) continue;
        // Quality changes may swap a nested asset without swapping the SRP.
        if (slot->handle) {
            if (snapshot.values[1].owner == i + 1 && !release_lights(YES, NO)) return NO;
            for (size_t j = BuiltinShadow; j-- > 0;) {
                if (snapshot.values[j].owner != i + 1) continue;
                if (!restore_effect(j, previous)) return NO;
                snapshot.values[j] = (EffectValue){0};
            }
            api.release(slot->handle);
            slot->handle = 0;
        }
        if (!current) continue;
        // Reject getters that manufacture temporary configuration copies.
        error = NULL;
        if (api.invoke(slot->getter, pipeline, NULL, &error) != current || error) continue;
        slot->handle = api.retain(current, false);
        if (slot->handle) {
            for (size_t j = 0; j < BuiltinShadow; ++j)
                if (!snapshot.values[j].property.get) snapshot.values[j].yielded = NO;
        }
    }
    return YES;
}

static BOOL update_effect(size_t i, void *pipeline) {
    EffectValue *value = &snapshot.values[i];
    const EffectSpec *spec = &effects[i];
    void *root = pipeline;
    pipeline = effect_object(root, value->owner);
    if (value->owner && !pipeline) return NO;
    if (!shadowTarget) {
        if (!restore_effect(i, pipeline)) return NO;
        *value = (EffectValue){0};
        return YES;
    }
    if (spec->divisor > 1) {
        EffectValue *atlas = &snapshot.values[1];
        // An atlas can appear later on a replacement settings object. Never
        // carry a tier getter across that change or bind a tier in isolation.
        if (!atlas->property.get || (value->property.get && value->owner != atlas->owner)) {
            if (!restore_effect(i, pipeline)) return NO;
            *value = (EffectValue){0};
            if (!atlas->property.get) return YES;
        }
    }
    if (value->yielded) return YES;
    if (i == BuiltinShadow && !value->property.get) {
        if (!interfaces.builtinShadow.get) return YES;
        value->property = interfaces.builtinShadow;
    }
    if (!value->property.get) {
        for (unsigned owner = 0; owner <= OwnerCount; ++owner) {
            if (owner && !snapshot.owners[owner - 1].handle) continue;
            // Keep the tier setters and their atlas on the same settings object.
            if (spec->divisor > 1 && owner != snapshot.values[1].owner) continue;
            if (owner && !strcmp(spec->name, "sceneRenderScale")) continue;
            void *candidate = effect_object(root, owner);
            if (!candidate) continue;
            void *klass = api.objectClass(candidate);
            ScalarAPI property = { inherited_method(klass, spec->getter, 0), inherited_method(klass, spec->setter, 1) };
            if (!signature(property.get, NO, spec->type, 0) ||
                !typed_signature(property.set, NO, TypeVoid, 1, spec->type)) continue;
            value->property = property;
            value->owner = owner;
            pipeline = candidate;
            break;
        }
        if (!value->property.get) { value->yielded = YES; return YES; }
    }
    if (!read_effect(i, pipeline)) return !value->owned;
    double wanted = spec->type == TypeBool ? 0 : spec->type == TypeFloat ? 1 : shadowTarget / spec->divisor;
    if (i == BuiltinShadow) {
        // QualitySettings.shadowResolution is a relative quality tier.
        wanted = shadowTarget >= 4096 ? 3 : shadowTarget >= 2048 ? 2 : 1;
    }
    if (spec->divisor > 1) {
        // Never request larger tiles when the atlas is absent, disabled or clamped.
        EffectValue *atlas = &snapshot.values[1];
        if (!atlas->readable || atlas->yielded || atlas->observed < shadowTarget) wanted = 0;
        if (spec->divisor > 2) {
            EffectValue *higher = &snapshot.values[i - 1];
            if (!higher->readable || higher->yielded || higher->observed < wanted) wanted = 0;
        }
    }
    if (value->owned) {
        if (value->observed != value->applied) {
            value->owned = NO;
            value->applied = 0;
            value->yielded = YES;
            return YES;
        }
        if (value->applied == wanted) return YES;
        if (!restore_effect(i, pipeline)) return NO;
    }
    if (spec->type == TypeBool) {
        if (value->observed == 0) return YES;
    } else if (wanted <= 0 || value->observed >= wanted) return YES;
    else if (spec->type == TypeFloat) {
        if (value->observed < 0.1 || value->observed >= 0.999) return YES;
    } else if (i == BuiltinShadow) {
        if (value->observed < 0 || value->observed > 3) return YES;
    } else {
        int32_t edge = (int32_t)value->observed;
        if (edge < 128 || (edge & (edge - 1))) return YES;
    }
    value->original = value->observed;
    value->owned = YES;
    value->applied = wanted;
    if (write_effect(i, pipeline, wanted)) return YES;
    value->yielded = YES;
    // A clamped setter may leave a third value. Only claim that value if
    // observed directly after the setter, never on a later restoration tick.
    if (value->readable) value->applied = value->observed;
    return restore_effect(i, pipeline);
}

// A stripped player can retain Unity's native QualitySettings calls without
// exposing reflection or a managed pipeline asset. The enum is a quality
// request only. An SRP can ignore it or implement its own atlas policy.
static struct {
    int32_t (*get)(void);
    void (*set)(int32_t);
    int32_t original, applied, observed;
    BOOL owned, yielded;
} nativeShadow;

static BOOL resolve_shadow_calls(void) {
    if (nativeShadow.get && nativeShadow.set) return YES;
    const char *setter = "UnityEngine.QualitySettings::set_shadowResolution(UnityEngine.ShadowResolution)";
    const char *getter = "UnityEngine.QualitySettings::get_shadowResolution()";
    static MulgUnityCallPair pair;
    ResolveInternalCall resolve = (ResolveInternalCall)mulg_unity_symbol("il2cpp_resolve_icall");
    void *get = NULL, *set = NULL;
    if (resolve) {
        get = resolve(getter);
        set = resolve(setter);
    } else if (mulg_unity_pair_resolver(&pair, setter, getter)) {
        get = pair.get;
        set = pair.set;
    }
    if (!get || !set || get == set) return NO;
    nativeShadow.get = (int32_t (*)(void))get;
    nativeShadow.set = (void (*)(int32_t))set;
    return YES;
}

static BOOL restore_native_shadow(void) {
    if (nativeShadow.owned && nativeShadow.get() == nativeShadow.applied) {
        nativeShadow.set(nativeShadow.original);
        nativeShadow.observed = nativeShadow.get();
        if (nativeShadow.observed != nativeShadow.original) return NO;
        restorations++;
    }
    nativeShadow.owned = NO;
    return YES;
}

static BOOL update_native_shadow(void) {
    if (nativeShadow.yielded) { restore_native_shadow(); return NO; }
    if (!nativeShadow.get) return NO;
    int32_t current = nativeShadow.observed = nativeShadow.get();
    if (current < 0 || current > 3 || (nativeShadow.owned && current != nativeShadow.applied)) {
        nativeShadow.owned = NO;
        nativeShadow.yielded = YES;
        return NO;
    }
    int32_t tier = shadowTarget >= 4096 ? 3 : shadowTarget >= 2048 ? 2 : 1;
    if (!nativeShadow.owned) nativeShadow.original = current;
    int32_t wanted = MAX(tier, nativeShadow.original);
    if (current == wanted) return YES;
    nativeShadow.set(wanted);
    nativeShadow.applied = nativeShadow.observed = nativeShadow.get();
    nativeShadow.owned = nativeShadow.applied != nativeShadow.original;
    if (nativeShadow.applied != wanted) {
        nativeShadow.yielded = YES;
        restore_native_shadow();
        return NO;
    }
    applications++;
    return YES;
}

// Some players export only the public internal-call resolver. Never probe
// arbitrary names through a private resolver: missing registrations may throw.
// Unity owns all scalable MRTs, resolves, viewport/scissor and shader updates.
static struct {
    float (*width)(void), (*height)(void);
    void (*resize)(float, float);
    float originalW, originalH, appliedW, appliedH;
    BOOL owned, yielded;
} nativeBuffers;

static BOOL resolve_buffer_calls(void) {
    if (nativeBuffers.resize) return YES;
    ResolveInternalCall resolve = (ResolveInternalCall)mulg_unity_symbol("il2cpp_resolve_icall");
    if (!resolve) return NO;
    void *w = resolve("UnityEngine.ScalableBufferManager::get_widthScaleFactor()");
    void *h = resolve("UnityEngine.ScalableBufferManager::get_heightScaleFactor()");
    void *resize = resolve("UnityEngine.ScalableBufferManager::ResizeBuffers(System.Single,System.Single)");
    if (!w || !h || !resize || w == h || w == resize || h == resize) return NO;
    nativeBuffers.width = (float (*)(void))w;
    nativeBuffers.height = (float (*)(void))h;
    nativeBuffers.resize = (void (*)(float, float))resize;
    return YES;
}

static BOOL restore_native_buffers(void) {
    if (!nativeBuffers.owned) return YES;
    float w = nativeBuffers.width(), h = nativeBuffers.height();
    if (!valid_scale(w) || !valid_scale(h)) return NO;
    if (close_value(w, nativeBuffers.appliedW) && close_value(h, nativeBuffers.appliedH)) {
        nativeBuffers.resize(nativeBuffers.originalW, nativeBuffers.originalH);
        if (!close_value(nativeBuffers.width(), nativeBuffers.originalW) ||
            !close_value(nativeBuffers.height(), nativeBuffers.originalH)) return NO;
        restorations++;
    }
    nativeBuffers.owned = NO;
    return YES;
}

static BOOL update_native_buffers(void) {
    if (nativeBuffers.yielded) { restore_native_buffers(); return NO; }
    if (!nativeBuffers.resize) return NO;
    float w = nativeBuffers.width(), h = nativeBuffers.height();
    if (!valid_scale(w) || !valid_scale(h)) return NO;
    if (nativeBuffers.owned) {
        if (close_value(w, 1) && close_value(h, 1)) return YES;
        nativeBuffers.owned = NO;
        nativeBuffers.yielded = YES;
        return NO;
    }
    if (w > 1 || h > 1 || (close_value(w, 1) && close_value(h, 1))) return NO;
    nativeBuffers.originalW = w;
    nativeBuffers.originalH = h;
    nativeBuffers.resize(1, 1);
    nativeBuffers.appliedW = nativeBuffers.width();
    nativeBuffers.appliedH = nativeBuffers.height();
    nativeBuffers.owned = YES;
    if (!valid_scale(nativeBuffers.appliedW) || !valid_scale(nativeBuffers.appliedH)) {
        // Readback failed in this call. Undo immediately, before the game can
        // change its policy, and never retry against an unknown scale.
        nativeBuffers.resize(w, h);
        nativeBuffers.owned = NO;
        nativeBuffers.yielded = YES;
        return NO;
    }
    if (!close_value(nativeBuffers.appliedW, 1) || !close_value(nativeBuffers.appliedH, 1)) {
        nativeBuffers.yielded = YES;
        restore_native_buffers();
        return NO;
    }
    applications++;
    return YES;
}

BOOL mulg_native_scene_owns_values(void) {
    for (size_t i = 0; i < lightCount; ++i) if (lights[i].owned) return YES;
    for (size_t i = 0; i < EffectCount; ++i) if (snapshot.values[i].owned) return YES;
    return snapshot.scaleOwned || snapshot.dynamicOwned || nativeShadow.owned || nativeBuffers.owned;
}

static void release_snapshot(void) {
    for (unsigned i = 0; i < OwnerCount; ++i)
        if (snapshot.owners[i].handle) api.release(snapshot.owners[i].handle);
    if (snapshot.pipelineHandle) api.release(snapshot.pipelineHandle);
    memset(&snapshot, 0, sizeof snapshot);
}

static BOOL has_snapshot(void) { return snapshot.domain != NULL; }

/// Restore only values still owned by this feature. During immediate failure rollback,
/// restore a partial/clamped setter result too; no other engine call runs in between.
static BOOL restore(BOOL rollback) {
    if (has_snapshot()) {
        void *domain = api.domain();
        if (!domain) return NO;
        // A different runtime domain has no ownership of the old domain's managed handles.
        if (domain != snapshot.domain) {
            release_lights(YES, YES);
            memset(&snapshot, 0, sizeof snapshot);
            return YES;
        }
    }
    BOOL success = release_lights(YES, NO);
    if (!restore_effect(BuiltinShadow, NULL)) success = NO;
    if (snapshot.pipelineHandle) {
        void *pipeline = api.target(snapshot.pipelineHandle);
        for (size_t i = BuiltinShadow; i-- > 0;)
            if (!restore_effect(i, effect_object(pipeline, snapshot.values[i].owner))) success = NO;
    }
    // Read dynamic ownership before restoring the pipeline: the engine's pipeline setter
    // may itself resize the dynamic buffers, which is not an external game override.
    BOOL restoreDynamic = snapshot.dynamicOwned;
    if (restoreDynamic && !rollback) {
        float width = 0, height = 0;
        if (!read_dynamic(snapshot.dynamic, &width, &height)) { success = NO; restoreDynamic = NO; }
        else if (!close_value(width, 1) || !close_value(height, 1)) {
            // If the game replaced our scale, preserve its latest choice through any
            // side effects of restoring the pipeline's own scale below.
            snapshot.widthBefore = width; snapshot.heightBefore = height;
        }
    }
    if (snapshot.scaleOwned) {
        void *pipeline = api.target(snapshot.pipelineHandle);
        float current = 0;
        if (!pipeline || (!rollback && !read_float(snapshot.scale.get, pipeline, &current))) success = NO;
        else if (!rollback && !close_value(current, 1)) snapshot.scaleOwned = NO;
        else if (write_float(snapshot.scale.set, pipeline, snapshot.scaleBefore)
            && read_float(snapshot.scale.get, pipeline, &current) && close_value(current, snapshot.scaleBefore)) {
            snapshot.scaleOwned = NO; restorations++;
        } else success = NO;
    }
    if (restoreDynamic) {
        float width = 0, height = 0;
        if ((read_dynamic(snapshot.dynamic, &width, &height)
             && close_value(width, snapshot.widthBefore) && close_value(height, snapshot.heightBefore))
            || (write_dynamic(snapshot.dynamic, snapshot.widthBefore, snapshot.heightBefore)
            && read_dynamic(snapshot.dynamic, &width, &height)
            && close_value(width, snapshot.widthBefore) && close_value(height, snapshot.heightBefore))) {
            snapshot.dynamicOwned = NO; restorations++;
        } else success = NO;
    }
    if (!mulg_native_scene_owns_values()) release_snapshot();
    return success;
}

MulgNativeSceneState mulg_native_scene_probe(void) {
    Capability capability;
    return state = discover(&capability, NativeScene);
}

static MulgNativeSceneState update_scene(BOOL enabled, SceneMode mode) {
    BOOL effectsOnly = mode != NativeScene;
    NSCAssert(NSThread.isMainThread, @"Scene resolution changes require the main thread");
    requested = enabled && !effectsOnly;
    if (!enabled) {
        BOOL hadValues = mulg_native_scene_owns_values();
        if (has_snapshot() && !restore(failed)) {
            failed = YES;
            reason = @"Restoration pending: the engine rejected its previous value"; return state = MulgNativeSceneFailed;
        }
        yielded = failed = NO; overrides = 0;
        reason = hadValues ? @"Previous engine values restored" : @"Off";
        return state = MulgNativeSceneRestored;
    }
    if (failed) { reason = @"An engine setter failed; switch off to retry restoration"; return state = MulgNativeSceneFailed; }
    if (yielded) { reason = @"The game repeatedly chose its own scale; switch off and on to retry"; return state = MulgNativeSceneOverridden; }
    Capability capability;
    MulgNativeSceneState available = discover(&capability, mode);
    if (available != MulgNativeSceneReady) {
        NSString *unavailableReason = reason;
        if (has_snapshot() && !restore(NO)) {
            failed = YES;
            reason = @"The renderer changed and restoration is pending"; return state = MulgNativeSceneFailed;
        }
        reason = unavailableReason; return state = available;
    }
    if (has_snapshot() && snapshot.domain != capability.domain) {
        if (!restore(NO)) { failed = YES; reason = @"Previous engine domain restoration is pending"; return state = MulgNativeSceneFailed; }
    }
    void *oldPipeline = snapshot.pipelineHandle ? api.target(snapshot.pipelineHandle) : NULL;
    if (has_snapshot() && oldPipeline != capability.pipeline) {
        if (!restore(NO)) { failed = YES; reason = @"Previous renderer restoration is pending"; return state = MulgNativeSceneFailed; }
    }
    float scale = 1, width = 1, height = 1;
    if ((capability.scale.get && !read_float(capability.scale.get, capability.pipeline, &scale))
        || (capability.dynamic.resize && !read_dynamic(capability.dynamic, &width, &height))) {
        reason = @"Engine state changed before the request"; return state = MulgNativeSceneFailed;
    }
    if (mulg_native_scene_owns_values() && ((!close_value(scale, 1) && snapshot.scaleOwned)
        || ((!close_value(width, 1) || !close_value(height, 1)) && snapshot.dynamicOwned))) {
        // Retain the game's newest choice for the Off path, rather than restoring a stale preference.
        if (snapshot.scaleOwned && !close_value(scale, 1)) snapshot.scaleBefore = scale;
        if (snapshot.dynamicOwned && (!close_value(width, 1) || !close_value(height, 1))) {
            snapshot.widthBefore = width; snapshot.heightBefore = height;
        }
        if (++overrides >= 3) {
            yielded = YES;
            if (!restore(NO)) { failed = YES; reason = @"Restoration pending after a game override"; return state = MulgNativeSceneFailed; }
            reason = @"The game kept its own resolution policy"; return state = MulgNativeSceneOverridden;
        }
    }
    BOOL changeScale = capability.scale.set && !close_value(scale, 1);
    // Forced output uses Unity's own dynamic attachment group. Only undo
    // downscaling. Leave supersampling and mixed-axis policies alone.
    if (mode == ForcedEffects && (width > 1 || height > 1)) {
        snapshot.dynamicOwned = NO;
        capability.dynamic = (DynamicAPI){0};
    }
    BOOL changeDynamic = capability.dynamic.resize && (!close_value(width, 1) || !close_value(height, 1));
    float widthBefore = width, heightBefore = height;
    if (changeScale || changeDynamic) snapshot.domain = capability.domain;
    if ((changeScale || changeDynamic) && !snapshot.pipelineHandle && capability.pipeline) {
        snapshot.pipelineHandle = api.retain(capability.pipeline, false);
        if (!snapshot.pipelineHandle) { reason = @"The renderer could not be retained safely"; return state = MulgNativeSceneFailed; }
    }
    BOOL success = YES;
    if (changeScale) {
        snapshot.scale = capability.scale;
        snapshot.scaleBefore = scale; snapshot.scaleOwned = YES;
        success = write_float(capability.scale.set, capability.pipeline, 1)
            && read_float(capability.scale.get, capability.pipeline, &scale) && close_value(scale, 1);
        if (capability.dynamic.resize) {
            BOOL readable = read_dynamic(capability.dynamic, &width, &height);
            if (!readable || !close_value(width, widthBefore) || !close_value(height, heightBefore)) {
                if (!snapshot.dynamicOwned) {
                    snapshot.widthBefore = widthBefore; snapshot.heightBefore = heightBefore;
                }
                snapshot.dynamic = capability.dynamic; snapshot.dynamicOwned = YES;
            }
            success = success && readable;
            changeDynamic = readable && (!close_value(width, 1) || !close_value(height, 1));
        }
    }
    if (success && changeDynamic) {
        snapshot.dynamic = capability.dynamic;
        if (!snapshot.dynamicOwned) {
            snapshot.widthBefore = widthBefore; snapshot.heightBefore = heightBefore;
        }
        snapshot.dynamicOwned = YES;
        success = write_dynamic(capability.dynamic, 1, 1) && read_dynamic(capability.dynamic, &width, &height)
            && close_value(width, 1) && close_value(height, 1);
    }
    if (success && capability.builtin && (shadowTarget || snapshot.values[BuiltinShadow].property.get)) {
        snapshot.domain = capability.domain;
        success = update_effect(BuiltinShadow, NULL);
    }
    // Give back the outgoing tiles before asking the packer for a smaller atlas.
    if (success && lightCount && snapshot.values[1].applied > shadowTarget)
        success = release_lights(YES, NO);
    if (success && capability.pipeline && (shadowTarget || snapshot.pipelineHandle)) {
        if (!snapshot.pipelineHandle) {
            snapshot.domain = capability.domain;
            snapshot.pipelineHandle = api.retain(capability.pipeline, false);
        }
        if (snapshot.pipelineHandle) {
            if (shadowTarget) success = refresh_effect_owners(capability.pipeline);
            for (size_t i = 0; i < BuiltinShadow && success; ++i) {
                if ((effectsOnly || capability.usesSceneProperty) && !strcmp(effects[i].name, "sceneRenderScale")) continue;
                success = update_effect(i, capability.pipeline);
            }
        }
    }
    if (success && (lightCount || (shadowTarget && lightAPI.find && snapshot.values[1].owned))) {
        snapshot.domain = capability.domain;
        success = update_lights();
    }
    if (!success) {
        failed = YES;
        BOOL rolledBack = restore(YES);
        reason = rolledBack ? @"Engine rejected the request; previous values restored" : @"Engine rejected the request; restoration pending";
        return state = MulgNativeSceneFailed;
    }
    if (!mulg_native_scene_owns_values() && !shadowTarget) release_snapshot();
    if (changeScale || changeDynamic) applications++;
    reason = mode == ForcedEffects && snapshot.dynamicOwned ? @"Unity accepted full-size scalable buffers" :
        effectsOnly ? @"Checked optional lighting controls without changing scene scale" :
        @"Engine accepted full-output scaling; internal scene dimensions are not yet verified";
    return state = MulgNativeSceneApplied;
}

// The legacy Unity scale path and the native scene adapter must never both
// own scale. Lighting-only checks use the same validated snapshot and release
// it before handing over to any native adapter.
static BOOL standalone;
static BOOL standalone_update(BOOL enabled, SceneMode mode) {
    needsPassEvidence = NO;
    if (enabled && checkPass && !has_snapshot() && !resolve_api()) {
        standalone = YES;
        BOOL canScale = mode == ForcedEffects && resolve_buffer_calls();
        BOOL canShadow = resolve_shadow_calls();
        if (!canScale && !canShadow) checkPass(0, 0);
        if ((!canScale && !canShadow) || !matching_pass()) {
            BOOL restored = restore_native_shadow();
            if (!restore_native_buffers() || !restored) {
                state = MulgNativeSceneFailed;
                reason = @"Native Unity restoration pending";
            } else {
                state = MulgNativeSceneWaiting;
                reason = @"Waiting for Unity controls and matching Metal attachments";
            }
            return NO;
        }
        if (mode == EffectsOnly && !restore_native_buffers()) return NO;
        BOOL buffers = canScale && update_native_buffers();
        BOOL shadows = update_native_shadow();
        BOOL accepted = buffers || shadows;
        reason = buffers ? @"Unity accepted native scalable buffers. Individual effects unverified" :
            shadows ? @"Unity accepted native shadow quality. Atlas dimensions unverified" :
            @"Waiting for matching Metal attachments and Unity shadow controls";
        state = accepted ? MulgNativeSceneApplied : MulgNativeSceneWaiting;
        return accepted;
    }
    BOOL restored = restore_native_shadow();
    if (!restore_native_buffers() || !restored) return NO;
    if (!enabled) nativeShadow.yielded = nativeBuffers.yielded = NO;
    if (!enabled && checkPass) { checkPass(0, 0); checkPass = NULL; }
    if (!enabled && !standalone) return YES;
    if (enabled && !standalone && has_snapshot()) return NO;
    standalone = YES;
    MulgNativeSceneState result = update_scene(enabled, mode);
    if (!enabled && result == MulgNativeSceneRestored) standalone = NO;
    return enabled ? result == MulgNativeSceneApplied : !standalone;
}

BOOL mulg_native_scene_effects_only(BOOL enabled) {
    return standalone_update(enabled, EffectsOnly);
}

BOOL mulg_native_scene_forced_effects(MulgUnityPassCheck check, BOOL lightingOnly) {
    if (!shadowTarget || (!standalone && has_snapshot())) return NO;
    checkPass = check;
    return standalone_update(YES, lightingOnly ? EffectsOnly : ForcedEffects);
}

MulgNativeSceneState mulg_native_scene_update(BOOL enabled) {
    if (standalone && !mulg_native_scene_effects_only(NO)) return MulgNativeSceneFailed;
    return update_scene(enabled, NativeScene);
}

NSDictionary *mulg_native_scene_report(void) {
    NSMutableDictionary *controls = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < EffectCount; ++i) {
        EffectValue value = snapshot.values[i];
        if (value.property.get) controls[@(effects[i].name)] = @{@"observed": value.readable ? @(value.observed) : NSNull.null,
            @"applied": @(value.applied), @"owned": @(value.owned), @"yielded": @(value.yielded), @"nested": @(value.owner != 0)};
    }
    if (lightAPI.find) {
        NSUInteger owned = 0;
        for (size_t i = 0; i < lightCount; ++i) if (lights[i].owned) owned++;
        controls[@"shadowCustomResolution"] = @{@"activeShadowLights": @(visibleShadowLights),
            @"owned": @(owned), @"atlasEdge": @(snapshot.values[1].observed)};
    }
    if (nativeBuffers.resize && standalone && !apiReady) {
        controls[@"nativeScalableBuffers"] = @{@"owned": @(nativeBuffers.owned), @"yielded": @(nativeBuffers.yielded)};
    }
    if (nativeShadow.get && standalone && !apiReady) {
        controls[@"nativeShadowResolution"] = @{@"observed": @(nativeShadow.observed),
            @"owned": @(nativeShadow.owned), @"yielded": @(nativeShadow.yielded)};
    }
    return @{@"adapter": @"Unity typed scene-scale APIs", @"state": @(state), @"requested": @(requested),
        @"reason": reason, @"ownsEngineValues": @(mulg_native_scene_owns_values()), @"requestsAccepted": @(applications),
        @"shadowAtlasTarget": @(shadowTarget),
        @"effectControls": controls, @"mainLightAtlasApplied": @(snapshot.values[0].applied),
        @"additionalLightsAtlasApplied": @(snapshot.values[1].applied),
        @"valuesRestored": @(restorations), @"gameOverrides": @(overrides), @"nativeSceneVerified": @NO};
}
