#import <Foundation/Foundation.h>
#include <assert.h>
#include <dlfcn.h>
#include <stdbool.h>

#include <mach-o/dyld.h>
static void *fake_symbol(void *scope, const char *name);
static uint32_t loadedImages = 1, lookups;
static uint32_t fake_images(void) { return loadedImages; }
#define dlsym fake_symbol
#define _dyld_image_count fake_images
#include "MulgNativeSceneResolution.m"
#undef dlsym
#undef _dyld_image_count

typedef struct { float scale; int32_t main, extra, high, medium, low; float hdr, lighting, reflection, bloom; } Pipeline;
static Pipeline first = {0.65f}, second = {0.8f};
static Pipeline *current = &first;
static float width = 0.55f, height = 0.7f, boxed;
static BOOL sceneOnly;
static BOOL exportsReady, domainReady, rejectDynamic, invalidParameter, coupledScale;
static unsigned int writes;
static void *handles[8];
static int graphicsClass, buffersClass, pipelineClass, assembly;
static const int floatType = TypeFloat, voidType = TypeVoid, classType = TypeClass, intType = 8;
typedef struct { uintptr_t id; const int *result; uint32_t count, flags; } FakeMethod;
static int qualityClass, enumClass, tier;
typedef struct { bool active, alive; int32_t shadows, size, kind; } FakeLight;
static FakeMethod aliveLight = {25}, activeLight = {26}, lightShadows = {27}, lightSize = {28}, setLightSize = {29}, lightKind = {30};
static const int enumType = TypeValue;
static FakeMethod getTier = {23, &enumType, 0, MethodStatic}, setTier = {24, &voidType, 1, MethodStatic};
static void *type_class(const void *value) { return value == &enumType ? &enumClass : NULL; }
static const int boolType = TypeBool;
static bool halfLighting;
static FakeMethod getHalf = {32, &boolType}, setHalf = {33, &voidType, 1};
static FakeMethod nestedGetter = {31, &classType, 0, 0};
static int nestedClass;
static Pipeline nestedA, nestedB, *nested;
static FakeMethod pipelineGetter = {1, &classType, 0, MethodStatic};
static FakeMethod getScale = {2, &floatType, 0, 0}, setScale = {3, &voidType, 1, 0};
static FakeMethod getWidth = {4, &floatType, 0, MethodStatic}, getHeight = {5, &floatType, 0, MethodStatic};
static FakeMethod getMain = {7, &intType, 0, 0}, setMain = {8, &voidType, 1, 0};
static FakeMethod getExtra = {9, &intType, 0, 0}, setExtra = {10, &voidType, 1, 0};
static BOOL clampMain, wrongShadowType, failExtra, failRestore;
static FakeMethod getHigh = {11, &intType}, setHigh = {12, &voidType, 1};
static FakeMethod getMedium = {13, &intType}, setMedium = {14, &voidType, 1};
static FakeMethod getLow = {15, &intType}, setLow = {16, &voidType, 1};
static FakeMethod getHDR = {17, &floatType}, setHDR = {18, &voidType, 1};
static FakeMethod getLighting = {19, &floatType}, setLighting = {20, &voidType, 1};
static FakeMethod getReflection = {21, &floatType}, setReflection = {22, &voidType, 1};
static FakeMethod setBuffers = {6, &voidType, 2, MethodStatic};

static void *domain(void) { return domainReady ? &assembly : NULL; }
static void *attach(void *value) { return value; }
static void **assemblies(void *value, size_t *count) {
    static void *items[] = { &assembly }; *count = 1; return items;
}
static void *image(void *value) { return value; }
static void *klass(void *value, const char *space, const char *name) {
    if (!strcmp(name, "QualitySettings")) return &qualityClass;
    if (!strcmp(name, "ShadowResolution")) return &enumClass;
    if (!strcmp(name, "GraphicsSettings")) return &graphicsClass;
    if (!strcmp(name, "ScalableBufferManager")) return &buffersClass;
    return NULL;
}
static void *parent(void *value) { return NULL; }
static void *object_class(void *value) {
    if (value == &nestedA || value == &nestedB) return &nestedClass;
    return value ? &pipelineClass : NULL;
}
static void *method(void *value, const char *name, int count) {
    if (value == &pipelineClass && nested && !strcmp(name, "get_lightingSettings")) return &nestedGetter;
    if (value == &nestedClass && !strcmp(name, "get_halfResolutionLighting")) return &getHalf;
    if (value == &nestedClass && !strcmp(name, "set_halfResolutionLighting")) return &setHalf;
    if (value == &nestedClass && !strcmp(name, "get_directLightingRenderScale")) return &getLighting;
    if (value == &nestedClass && !strcmp(name, "set_directLightingRenderScale")) return &setLighting;
    if (value == &qualityClass && !strcmp(name, "get_shadowResolution")) return &getTier;
    if (value == &qualityClass && !strcmp(name, "set_shadowResolution")) return &setTier;
    if (value == &pipelineClass && !strcmp(name, "get_mainLightShadowmapResolution")) return &getMain;
    if (value == &pipelineClass && !strcmp(name, "set_mainLightShadowmapResolution")) return &setMain;
    if (value == &pipelineClass && !strcmp(name, "get_additionalLightsShadowmapResolution")) return &getExtra;
    if (value == &pipelineClass && !strcmp(name, "set_additionalLightsShadowmapResolution")) return &setExtra;
    if (value == &pipelineClass) {
#define PROPERTY(key, suffix) if (!strcmp(name, "get_" #key)) return &get##suffix; if (!strcmp(name, "set_" #key)) return &set##suffix
        PROPERTY(additionalLightsShadowResolutionTierHigh, High);
        PROPERTY(additionalLightsShadowResolutionTierMedium, Medium);
        PROPERTY(additionalLightsShadowResolutionTierLow, Low);
        PROPERTY(hdrRenderScale, HDR);
        PROPERTY(lightingRenderScale, Lighting);
        PROPERTY(screenSpaceReflectionRenderScale, Reflection);
        assert(!strstr(name, "bloom") && !strstr(name, "blur"));
#undef PROPERTY
    }
    if (value == &graphicsClass && !strcmp(name, "get_currentRenderPipeline")) return &pipelineGetter;
    if (value == &pipelineClass && !strcmp(name, sceneOnly ? "get_sceneRenderScale" : "get_renderScale")) return &getScale;
    if (value == &pipelineClass && !strcmp(name, sceneOnly ? "set_sceneRenderScale" : "set_renderScale")) return &setScale;
    if (value == &buffersClass && !strcmp(name, "get_widthScaleFactor")) return &getWidth;
    if (value == &buffersClass && !strcmp(name, "get_heightScaleFactor")) return &getHeight;
    if (value == &buffersClass && !strcmp(name, "ResizeBuffers")) return &setBuffers;
    return NULL;
}
static void *invoke(void *value, void *object, void **args, void **exception) {
    switch (((FakeMethod *)value)->id) {
        case 1: return current;
        case 2: boxed = ((Pipeline *)object)->scale; return &boxed;
        case 3:
            ((Pipeline *)object)->scale = *(float *)args[0]; writes++;
            if (coupledScale) { width = 0.9f; height = 0.85f; }
            break;
        case 4: boxed = width; return &boxed;
        case 5: boxed = height; return &boxed;
        case 6:
            width = *(float *)args[0]; height = *(float *)args[1]; writes++;
            if (rejectDynamic && width == 1 && height == 1) width = 0.875f;
            break;
        case 7: return &((Pipeline *)object)->main;
        case 8:
            if (failRestore && *(int32_t *)args[0] == 512) { *exception = &assembly; break; }
            ((Pipeline *)object)->main = clampMain && *(int32_t *)args[0] == 4096 ? 2048 : *(int32_t *)args[0];
            writes++; break;
        case 9: if (failExtra) { *exception = &assembly; break; } return &((Pipeline *)object)->extra;
        case 10: ((Pipeline *)object)->extra = *(int32_t *)args[0]; writes++; break;
#define ACCESS(id, field, type) case id: return &((Pipeline *)object)->field; case id+1: ((Pipeline *)object)->field = *(type *)args[0]; writes++; break
        ACCESS(11, high, int32_t);
        ACCESS(13, medium, int32_t);
        ACCESS(15, low, int32_t);
        ACCESS(17, hdr, float);
        ACCESS(19, lighting, float);
        ACCESS(21, reflection, float);
#undef ACCESS
        case 23: assert(!object); return &tier;
        case 24: assert(!object); tier = *(int32_t *)args[0]; writes++; break;
        case 25: return &((FakeLight *)args[0])->alive;
        case 26: return &((FakeLight *)object)->active;
        case 27: return &((FakeLight *)object)->shadows;
        case 28: return &((FakeLight *)object)->size;
        case 29: ((FakeLight *)object)->size = *(int32_t *)args[0]; break;
        case 30: return &((FakeLight *)object)->kind;
        case 31: return nested;
        case 32: return &halfLighting;
        case 33: halfLighting = *(bool *)args[0]; break;
        default: assert(false);
    }
    return NULL;
}
static void *unbox(void *value) { return value; }
static const void *return_type(void *value) { return ((FakeMethod *)value)->result; }
static const void *param_type(void *value, uint32_t index) { if (value == &setHalf) return &boolType; if (value == &setTier) return &enumType; return (value == &setScale && invalidParameter) || (value == &setMain && !wrongShadowType) || value == &setExtra || value == &setHigh || value == &setMedium || value == &setLow ? &intType : &floatType; }
static int type(const void *value) { return *(const int *)value; }
static bool by_ref(const void *value) { return false; }
static uint32_t flags(void *value, uint32_t *impl) { *impl = 0; return ((FakeMethod *)value)->flags; }
static uint32_t count(void *value) { return ((FakeMethod *)value)->count; }
static uint32_t retain(void *value, bool pin) {
    for (uint32_t i = 1; i < 8; i++) if (!handles[i]) { handles[i] = value; return i; }
    return 0;
}
static void *target(uint32_t handle) { assert(handle < 8); return handles[handle]; }
static void release(uint32_t handle) { assert(handle > 0 && handle < 8 && handles[handle]); handles[handle] = NULL; }
static void *fake_symbol(void *scope, const char *name) {
    lookups++;
    if (!exportsReady) return NULL;
#define MAP(symbol, function) if (!strcmp(name, symbol)) return (void *)function
    MAP("il2cpp_class_from_type", type_class);
    MAP("il2cpp_domain_get", domain); MAP("il2cpp_thread_attach", attach);
    MAP("il2cpp_domain_get_assemblies", assemblies); MAP("il2cpp_assembly_get_image", image);
    MAP("il2cpp_class_from_name", klass); MAP("il2cpp_class_get_method_from_name", method);
    MAP("il2cpp_class_get_parent", parent); MAP("il2cpp_object_get_class", object_class);
    MAP("il2cpp_runtime_invoke", invoke); MAP("il2cpp_object_unbox", unbox);
    MAP("il2cpp_method_get_return_type", return_type); MAP("il2cpp_method_get_param", param_type);
    MAP("il2cpp_type_get_type", type); MAP("il2cpp_type_is_byref", by_ref);
    MAP("il2cpp_method_get_flags", flags); MAP("il2cpp_method_get_param_count", count);
    MAP("il2cpp_gchandle_new", retain); MAP("il2cpp_gchandle_get_target", target); MAP("il2cpp_gchandle_free", release);
#undef MAP
    return NULL;
}

static int32_t acceptedWidth, acceptedHeight;
static BOOL matching_group(int32_t w, int32_t h) {
    return w && h && w == acceptedWidth && h == acceptedHeight;
}

static int32_t shadow_tier(void) { return tier; }
static void set_shadow_tier(int32_t value) { tier = value; }
static float buffer_w(void) { return width; }
static float buffer_h(void) { return height; }
static void resize_buffers(float w, float h) { width = w; height = h; }

int main(void) { @autoreleasepool {
    assert(mulg_native_scene_probe() == MulgNativeSceneUnsupported && writes == 0);
    mulg_native_scene_effect_target(3840, 2160);
    assert(!mulg_native_scene_forced_effects(matching_group, YES));
    assert(!mulg_native_scene_needs_pass_evidence());
    assert(mulg_native_scene_effects_only(NO));
    nativeShadow.get = shadow_tier;
    nativeShadow.set = set_shadow_tier;
    nativeBuffers.width = buffer_w;
    nativeBuffers.height = buffer_h;
    nativeBuffers.resize = resize_buffers;
    mulg_native_scene_effect_target(3840, 2160);
    assert(!mulg_native_scene_forced_effects(matching_group, NO));
    assert(width == 0.55f && height == 0.7f && tier == 0);
    assert(mulg_native_scene_needs_pass_evidence());
    acceptedWidth = 3840; acceptedHeight = 2160;
    assert(mulg_native_scene_forced_effects(matching_group, YES));
    assert(width == 0.55f && height == 0.7f && tier == 3);
    assert(mulg_native_scene_forced_effects(matching_group, NO));
    assert(width == 1 && height == 1);
    tier = 1; // Preserve a game override.
    assert(mulg_native_scene_effects_only(NO));
    assert(width == 0.55f && height == 0.7f && tier == 1);
    assert(!mulg_native_scene_needs_pass_evidence());
    tier = 0;
    // A player without exports: once a second is far too often to search every loaded image.
    uint32_t searched = lookups;
    for (int second = 0; second < 60; second++) { mulg_native_scene_probe(); mulg_native_scene_effects_only(YES); }
    assert(lookups - searched <= 2);
    mulg_native_scene_effects_only(NO);
    mulg_native_scene_effect_target(0, 0);
    exportsReady = YES; loadedImages++; // UnityFramework was loaded.
    assert(mulg_native_scene_probe() == MulgNativeSceneWaiting && writes == 0);
    domainReady = YES; invalidParameter = YES;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneUnsupported && writes == 0);
    invalidParameter = NO;
    assert(mulg_native_scene_probe() == MulgNativeSceneReady && writes == 0);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(first.scale == 1 && width == 1 && height == 1 && writes == 2);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && writes == 2);
    assert(![mulg_native_scene_report()[@"nativeSceneVerified"] boolValue]);
    // Transfer the trial across a pipeline recreation, restoring the outgoing object first.
    current = &second;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && first.scale == 0.65f && second.scale == 1);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    assert(second.scale == 0.8f && width == 0.55f && height == 0.7f && !mulg_native_scene_owns_values());
    // A partial write must not leave one setting at 1.0 if the engine clamps the other.
    rejectDynamic = YES;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneFailed);
    assert(second.scale == 0.8f && width == 0.55f && height == 0.7f && !mulg_native_scene_owns_values());
    unsigned int before = writes;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneFailed && writes == before);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    rejectDynamic = NO;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    second.scale = 0.62f;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored && second.scale == 0.62f);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    second.scale = 0.62f; assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    second.scale = 0.61f; assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    second.scale = 0.60f; assert(mulg_native_scene_update(YES) == MulgNativeSceneOverridden);
    assert(second.scale == 0.60f && width == 0.55f && height == 0.7f);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    coupledScale = YES;
    width = 1; height = 1;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && width == 1 && height == 1);
    width = 0.92f; height = 0.89f; // A later engine choice must survive the pipeline setter's side effects.
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    assert(second.scale == 0.60f && width == 0.92f && height == 0.89f);
    coupledScale = NO; width = 0.55f; height = 0.7f;
    // Built-in Unity can expose a reversible dynamic-resolution API with no SRP asset.
    current = NULL;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && width == 1 && height == 1);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored && width == 0.55f && height == 0.7f);
    current = &first;
    first = (Pipeline){1, 1024, 2048};
    second = (Pipeline){1, 512, 0};
    width = height = 1;
    mulg_native_scene_effect_target(3840, 2160);
#if defined(__arm64__)
    // A renderer can advertise the correct typed setter yet spin forever
    // waiting for an unavailable handler. Never call it, and keep siblings,
    // scene scale, and restoration working at both fixed output sizes.
    uint32_t stub[16] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0103f3, 0xaa0003f4,
        0x52814c00, 0xd2800001, 0x94046190, 0x34ffffa0, 0x52814c00, 0xd2800001, 0x940461c6};
    setMain.id = (uintptr_t)stub;
    assert(mulg_unity_waits_for_handler(&setMain));
    stub[8] = 0x340000a0; // forward branch to a working fallback
    assert(!mulg_unity_waits_for_handler(&setMain));
    stub[8] = 0x34ffffa0;
    first.scale = 0.75f;
    for (int height = 2160; height <= 2880; height += 720) {
        mulg_native_scene_effect_target(height == 2160 ? 3840 : 5120, height);
        assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
        assert(first.scale == 1 && first.main == 1024 && first.extra == (height == 2160 ? 4096 : 8192));
        assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
        assert(first.scale == 0.75f && first.main == 1024 && first.extra == 2048);
    }
    first.scale = 1;
    setMain.id = 8;
    mulg_native_scene_effect_target(3840, 2160);
#endif
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(first.main == 4096 && first.extra == 4096);
    before = writes;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && writes == before);
    first.extra = 1024;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && first.extra == 1024);
    current = &second;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(first.main == 1024 && first.extra == 1024 && second.main == 4096 && !second.extra);
    mulg_native_scene_effect_target(0, 0);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && second.main == 512);
    mulg_native_scene_effect_target(3840, 2160);
    clampMain = YES;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && second.main == 512);
    before = writes;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && writes == before);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    clampMain = NO; wrongShadowType = YES;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && second.main == 512);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    wrongShadowType = NO;
    second = (Pipeline){1, 512, 1024, 512, 256, 128, 0.5f, 0.75f, 1.25f, 0.25f};
    mulg_native_scene_effect_target(1920, 1080);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(second.main == 2048 && second.extra == 2048);
    assert(second.high == 1024 && second.medium == 512 && second.low == 256);
    assert(second.hdr == 1 && second.lighting == 1 && second.reflection == 1.25f && second.bloom == 0.25f);
    mulg_native_scene_effect_target(3840, 2160);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(second.high == 2048 && second.medium == 1024 && second.low == 512);
    second.high = 512;
    second.lighting = 0.6f;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(second.high == 512 && second.medium == 256 && second.low == 128);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    assert(second.hdr == 0.5f && second.lighting == 0.6f && second.main == 512 && second.extra == 1024);
    second.extra = 4096;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && second.high == 2048);
    failExtra = YES;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && second.high == 512);
    failExtra = NO;
    failRestore = YES;
    assert(mulg_native_scene_update(NO) == MulgNativeSceneFailed);
    second.main = 1024;
    failRestore = NO;
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored && second.main == 1024);
    current = NULL;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && tier == 3);
    mulg_native_scene_effect_target(1920, 1080);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && tier == 2);
    current = &first;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied && tier == 0);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    first = (Pipeline){0.7f, 512, 512, 256, 128, 128, 0.5f, 0.5f};
    width = height = 0.8f;
    invalidParameter = YES; // No usable scene-scale setter, but lighting is available.
    assert(mulg_native_scene_effects_only(YES));
    assert(first.main == 2048 && first.hdr == 1 && first.scale == 0.7f && width == 0.8f);
    invalidParameter = NO;
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(first.main == 2048 && first.scale == 1 && width == 1);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    assert(first.main == 512 && first.hdr == 0.5f && first.scale == 0.7f && width == 0.8f);
    for (unsigned int i = 1; i < 8; i++) assert(!handles[i]);
    nestedA.lighting = 0.5f; nestedB.lighting = 0.75f;
    halfLighting = true;
    nested = &nestedA;
    assert(mulg_native_scene_effects_only(YES) && nestedA.lighting == 1 && !halfLighting);
    nested = &nestedB;
    assert(mulg_native_scene_effects_only(YES) && nestedA.lighting == 0.5f && nestedB.lighting == 1);
    assert(mulg_native_scene_effects_only(NO) && nestedB.lighting == 0.75f && halfLighting);
    nested = NULL;
    for (unsigned int i = 1; i < 8; ++i) assert(!handles[i]);
    sceneOnly = YES;
    mulg_native_scene_effect_target(3072, 1728);
    assert(mulg_native_scene_update(YES) == MulgNativeSceneApplied);
    assert(first.scale == 1 && first.lighting == 1 && width == 1 && height == 1);
    assert(mulg_native_scene_update(NO) == MulgNativeSceneRestored);
    assert(first.scale == 0.7f && first.lighting == 0.5f && width == 0.8f);
    sceneOnly = NO;
    // A renderer without GraphicsSettings must wait for Metal evidence,
    // revalidate on resize, and return both independent scale factors.
    interfaces.getter = NULL;
    width = 0.6f; height = 0.75f;
    mulg_native_scene_effect_target(3176, 1412);
    assert(!mulg_native_scene_forced_effects(matching_group, NO));
    assert(width == 0.6f && height == 0.75f);
    acceptedWidth = 3176; acceptedHeight = 1412;
    assert(mulg_native_scene_forced_effects(matching_group, NO));
    assert(width == 1 && height == 1 && !snapshot.pipelineHandle);
    mulg_native_scene_effect_target(5120, 2880);
    assert(!mulg_native_scene_forced_effects(matching_group, NO));
    assert(width == 0.6f && height == 0.75f);
    acceptedWidth = 5120; acceptedHeight = 2880;
    assert(mulg_native_scene_forced_effects(matching_group, NO));
    assert(mulg_native_scene_effects_only(NO));
    assert(width == 0.6f && height == 0.75f && !mulg_native_scene_owns_values());
    lightAPI = (LightAPI){ .alive = &aliveLight, .active = &activeLight, .shadows = &lightShadows, .kind = &lightKind,
        .get = &lightSize, .set = &setLightSize };
    FakeLight key = { true, true, 2, 512, 0 }, fill = { true, true, 1, 512, 2 };
    FakeLight automatic = { true, true, 1, -1 }, unlit = { true, true, 0, 512 };
    mulg_native_scene_effect_target(3840, 2160);
    assert(update_light(&key) && key.size == 512 && !lightCount);
    snapshot.values[1] = (EffectValue){ .owned = YES, .readable = YES, .original = 1024, .applied = 4096, .observed = 4096 };
    snapshot.values[2] = (EffectValue){ .readable = YES, .observed = 2048 };
    assert(!punctual_tile(512, 1) && !punctual_tile(0, 2));
    assert(update_light(&key) && update_light(&fill) && update_light(&automatic) && update_light(&unlit));
    assert(key.size == 2048 && fill.size == 1024 && automatic.size == -1 && unlit.size == 512 && lightCount == 2);
    mulg_native_scene_effect_target(1600, 900);
    snapshot.values[1].observed = snapshot.values[1].applied = 2048;
    snapshot.values[2].observed = 1024;
    assert(update_light(&key) && key.size == 1024);
    fill.size = 256;
    assert(update_light(&fill) && fill.size == 256);
    assert(release_lights(YES, NO) && key.size == 512 && fill.size == 256 && !lightCount);
    assert(update_light(&key));
    key.alive = false;
    assert(release_lights(YES, NO) && !lightCount);
    for (unsigned int i = 1; i < 8; i++) assert(!handles[i]);
    puts("PASS: typed capability checks, reversible scene and dynamic scale, rollback, pipeline replacement, bounded ownership");
    return 0;
} }
