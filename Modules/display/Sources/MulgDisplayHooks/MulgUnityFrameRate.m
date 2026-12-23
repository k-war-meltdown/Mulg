// Unity targetFrameRate access, including ARM64 players that strip IL2CPP exports.
#import "MulgDisplayHooks.h"
#include <dlfcn.h>
#include "../../../engine/Sources/MulgEngineHooks/MulgUnitySymbols.h"
#include "../../../engine/Sources/MulgEngineHooks/MulgUnityCallPair.h"

static void (*set_target_frame_rate)(int32_t);
static int32_t (*get_target_frame_rate)(void);
static const char *const setterName = "UnityEngine.Application::set_targetFrameRate(System.Int32)";
static const char *const getterName = "UnityEngine.Application::get_targetFrameRate()";

BOOL mulg_display_unity_frame_rate_resolve(void) {
    if (set_target_frame_rate && get_target_frame_rate) return YES;
    ResolveInternalCall resolve = (ResolveInternalCall)mulg_unity_symbol("il2cpp_resolve_icall");
    static MulgUnityCallPair pair;
    if (!resolve) resolve = mulg_unity_pair_resolver(&pair, setterName, getterName);
    if (!resolve) return NO;
    void *set = resolve(setterName), *get = resolve(getterName);
    if (!set || !get) return NO;
    set_target_frame_rate = (void (*)(int32_t))set;
    get_target_frame_rate = (int32_t (*)(void))get;
    return YES;
}

int32_t mulg_display_unity_target_frame_rate(void) {
    return get_target_frame_rate ? get_target_frame_rate() : INT32_MIN;
}
BOOL mulg_display_set_unity_target_frame_rate(int32_t framesPerSecond) {
    if (!set_target_frame_rate) return NO;
    set_target_frame_rate(framesPerSecond);
    return YES;
}
int32_t mulg_display_unity_unlock_target(int32_t current, int32_t target) {
    if (target <= 60 || current == INT32_MIN) return 0;
    return current < target ? target : 0;
}
