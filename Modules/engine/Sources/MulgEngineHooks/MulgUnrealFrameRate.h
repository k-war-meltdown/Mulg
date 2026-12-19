// UE5 on Apple Silicon. Resolve the engine's GetMaxFPS/SetMaxFPS pair once,
// never modify the executable, console variable storage, or a time source.
// Unknown compiler output falls back to the launch settings and display link.
#pragma once
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <math.h>
#include <stdatomic.h>
#include <string.h>

typedef struct {
    float (*get)(void *);
    void (*set)(void *, float);
    void **engine; // Only exported member functions require a live receiver.
    uintptr_t begin, end;
} MulgUEFrameRate;

#if defined(__arm64__) && !defined(__arm64e__)
typedef struct { uintptr_t start; size_t length; } MulgUESection;

static inline bool ue_contains(MulgUESection s, uintptr_t p, size_t n) {
    return p >= s.start && n <= s.length && p - s.start <= s.length - n;
}

static inline MulgUESection ue_section(const struct mach_header_64 *h, const char *segment, const char *name) {
    unsigned long length = 0;
    const void *bytes = getsectiondata(h, segment, name, &length);
    return (MulgUESection){ (uintptr_t)bytes, bytes ? length : 0 };
}

// PC-relative ADRP followed by ADD (address) or LDR (pointer in a global).
static inline uintptr_t ue_reference(const uint32_t *p, unsigned base, unsigned dest, bool load) {
    if ((p[0] & 0x9f00001f) != (0x90000000 | base) ||
        (p[1] & 0xffc003ff) != ((load ? 0xf9400000 : 0x91000000) | base << 5 | dest)) return 0;
    int64_t pages = ((p[0] >> 5) & 0x7ffff) * 4 + ((p[0] >> 29) & 3);
    if (pages & (1 << 20)) pages -= 1 << 21;
    return ((uintptr_t)p & ~(uintptr_t)4095) + pages * 4096 + ((p[1] >> 10) & 4095) * (load ? 8 : 1);
}

static inline bool ue_local_call(MulgUESection code, const uint32_t *p) {
    if ((*p & 0xfc000000) != 0x94000000) return false;
    int64_t delta = *p & 0x03ffffff;
    if (delta & 0x02000000) delta -= 0x04000000;
    return ue_contains(code, (uintptr_t)p + delta * 4, 4);
}

// Identify the actual TAutoConsoleVariable<float> by name, float default,
// registration, constructor and typed data binding. A loose string match is
// insufficient: other modules can read t.MaxFPS or mention it in help text.
static inline uintptr_t ue_max_fps_variable(MulgUESection code, MulgUESection strings, MulgUESection globals) {
    const uint16_t name[] = u"t.MaxFPS";
    const uint32_t *words = (const void *)code.start;
    uintptr_t match = 0;
    for (size_t i = 0; i + 20 <= code.length / 4; ++i) {
        const uint32_t *p = words + i;
        if (p[4] != 0x1e2703e0 || p[5] != 0x52800003 || p[6] != 0xd63f0100 ||
            p[7] != 0xaa0003e1 || p[10] != 0xaa1303e0 || !ue_local_call(code, p + 11)) continue;
        uintptr_t key = ue_reference(p, 1, 1, false);
        uintptr_t help = ue_reference(p + 2, 2, 2, false);
        uintptr_t variable = ue_reference(p + 8, 19, 19, false);
        if (!ue_contains(strings, key, sizeof(name)) || memcmp((const void *)key, name, sizeof(name)) ||
            !ue_contains(strings, help, 2) || (variable & 7) || !ue_contains(globals, variable, 24)) continue;
        // The interface and the per-thread value pointer must be separate slots.
        if (p[14] != 0xf9000268 || p[15] != 0xf9400660 || p[16] != 0xf9400008 ||
            (p[17] & 0xffc003ff) != 0xf9400108 || p[18] != 0xd63f0100 || p[19] != 0xf9000a60) continue;
        if (match) return 0;
        match = variable;
    }
    return match;
}

// Only accept complete, receiver-independent wrappers. The getter reads the
// typed slot and selects the current UE thread. The setter gets the flags
// from that same variable, preserves priority, formats a float and calls Set.
// Do not guess C++ vtable positions or call stripped code that uses 'this'.
static inline bool ue_getter(const uint32_t *p, MulgUESection code, uintptr_t variable) {
    return p[0] == 0xa9be4ff4 && p[1] == 0xa9017bfd && p[2] == 0x910043fd &&
        ue_reference(p + 3, 8, 19, true) == variable + 16 && ue_local_call(code, p + 5) &&
        p[6] == 0x360000c0 && p[7] == 0xd2800008 && p[8] == 0xbc687a60 &&
        p[9] == 0xa9417bfd && p[10] == 0xa8c24ff4 && p[11] == 0xd65f03c0 &&
        ue_local_call(code, p + 12) && p[13] == 0x52000008 && p[14] == p[8] &&
        p[15] == p[9] && p[16] == p[10] && p[17] == p[11];
}

static inline bool ue_setter(const uint32_t *p, MulgUESection code, MulgUESection strings, uintptr_t variable) {
    if (p[0] != 0xd10143ff || p[1] != 0x6d0223e9 || p[2] != 0xa9034ff4 || p[3] != 0xa9047bfd ||
        p[4] != 0x910103fd || p[5] != 0x4ea01c08 || ue_reference(p + 6, 8, 19, true) != variable + 8)
        return false;
    uintptr_t format = ue_reference(p + 17, 0, 0, false);
    uintptr_t empty = ue_reference(p + 23, 10, 10, false);
    return ue_contains(strings, format, 6) && !memcmp((const void *)format, u"%g", 6) &&
        ue_contains(strings, empty, 2) && !(empty & 1) && !*(const uint16_t *)empty &&
        p[8] == 0xf9400268 && (p[9] & 0xffc003ff) == 0xf9400108 && p[10] == 0xaa1303e0 &&
        p[11] == 0xd63f0100 && p[12] == 0x72081c08 && p[13] == 0x52a02009 && p[14] == 0x1a880134 &&
        p[15] == 0x1e22c100 && p[16] == 0xfd0003e0 && p[19] == 0x910043e8 && ue_local_call(code, p + 20) &&
        p[21] == 0xb9401be8 && p[22] == 0xf9400be9 && p[25] == 0x7100011f && p[26] == 0x9a890141 &&
        p[27] == 0xf9400268 && (p[28] & 0xffc003ff) == 0xf9400108 && p[28] != p[9] &&
        p[29] == 0xaa1303e0 && p[30] == 0xaa1403e2 && p[31] == 0xd2800003 && p[32] == 0xd63f0100 &&
        p[33] == 0xf9400be0 && p[34] == 0xb4000040 && ue_local_call(code, p + 35) &&
        p[36] == 0xa9447bfd && p[37] == 0xa9434ff4 && p[38] == 0x6d4223e9 &&
        p[39] == 0x910143ff && p[40] == 0xd65f03c0;
}

static inline MulgUEFrameRate ue_frame_rate_accessors(void) {
    const struct mach_header_64 *h = (const void *)_dyld_get_image_header(0);
    if (!h || h->magic != MH_MAGIC_64 || h->filetype != MH_EXECUTE) return (MulgUEFrameRate){0};
    MulgUESection code = ue_section(h, "__TEXT", "__text");
    MulgUESection strings = ue_section(h, "__TEXT", "__ustring");
    MulgUESection globals = ue_section(h, "__DATA", "__bss");
    if (!code.start || (code.start & 3) || code.length > 1024UL * 1024 * 1024) return (MulgUEFrameRate){0};
    MulgUEFrameRate rate = { .begin = code.start, .end = code.start + code.length };
    // Prefer public C++ symbols when the game retains them.
    void *get = dlsym(RTLD_MAIN_ONLY, "_ZNK7UEngine9GetMaxFPSEv");
    if (!get) get = dlsym(RTLD_MAIN_ONLY, "_ZN7UEngine9GetMaxFPSEv");
    void *set = dlsym(RTLD_MAIN_ONLY, "_ZN7UEngine9SetMaxFPSEf");
    void *engine = dlsym(RTLD_MAIN_ONLY, "GEngine");
    if (get && set && engine && get != set && !((uintptr_t)engine & 7) && ue_contains(code, (uintptr_t)get, 4) &&
        ue_contains(code, (uintptr_t)set, 4) && ue_contains(globals, (uintptr_t)engine, sizeof(void *))) {
        rate.get = get;
        rate.set = set;
        rate.engine = engine;
        return rate;
    }
    if (!strings.length || !globals.length) return (MulgUEFrameRate){0};
    uintptr_t variable = ue_max_fps_variable(code, strings, globals);
    if (!variable) return (MulgUEFrameRate){0};
    const uint32_t *words = (const void *)code.start;
    for (size_t i = 0; i + 18 <= code.length / 4; ++i) {
        const uint32_t *p = words + i;
        if (p[0] == 0xa9be4ff4 && ue_getter(p, code, variable)) {
            if (rate.get) return (MulgUEFrameRate){0};
            rate.get = (void *)p;
        } else if (p[0] == 0xd10143ff && i + 41 <= code.length / 4 && ue_setter(p, code, strings, variable)) {
            if (rate.set) return (MulgUEFrameRate){0};
            rate.set = (void *)p;
        }
    }
    return rate.get && rate.set ? rate : (MulgUEFrameRate){0};
}

// UE sleeps for the long portion of a capped tick, then measures real time
// and yields through the same SleepNoStats helper. Only observe that boundary.
// Never call the engine from an arbitrary library sleep or loading wait.
static inline bool ue_frame_wait(MulgUEFrameRate rate, uintptr_t caller) {
    if ((caller & 3) || caller < rate.begin + 8 || caller >= rate.end || rate.end - caller < 72) return false;
    const uint32_t *p = (const void *)caller;
    // FADD/FSUB s0,remaining,slack. The slack and temporary registers vary.
    if ((p[-2] & 0xffe0e81f) != 0x1e202800 || (p[-1] & 0xfc000000) != 0x94000000 ||
        (p[0] & 0xfc000000) != 0x94000000 || (p[1] & 0xffffffe0) != 0x9e630000) return false;
    for (unsigned i = 5; i <= 15; ++i) {
        // The second pair of BL instructions must call the same two functions.
        if (p[i] == 0x1e2703e0 && (p[i + 1] & 0xfc000000) == 0x94000000 &&
            (p[i + 2] & 0xfc000000) == 0x94000000 &&
            p[i + 1] + i + 2 == p[-1] && p[i + 2] + i + 2 == p[0]) return true;
    }
    return false;
}
#endif
