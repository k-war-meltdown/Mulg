// Shared by display and graphics. Keep one cache per exact signature pair.
// The caller must be on the main thread. No game code is patched.
#pragma once
#import <Foundation/Foundation.h>
#include <mach-o/dyld.h>
#include <stdatomic.h>
#include <string.h>

typedef void *(*ResolveInternalCall)(const char *name);
typedef struct { uintptr_t start; size_t size; } UnityRange;
typedef struct { uintptr_t resolver, cache; } UnityCallSite;
static inline BOOL contains(UnityRange range, uintptr_t address, size_t size) {
    return address >= range.start && size <= range.size && address - range.start <= range.size - size;
}
static inline uintptr_t page_address(uint32_t instruction, uintptr_t pc) {
    int64_t immediate = ((instruction >> 5) & 0x7ffff) * 4 + ((instruction >> 29) & 3);
    if (immediate & (1 << 20)) immediate -= 1 << 21;
    return (pc & ~(uintptr_t)4095) + immediate * 4096;
}

// Accept only IL2CPP's cached-call wrapper: load cache, CBZ to the literal load,
// resolve the exact signature, store the result back to the same slot, tail-call it.
// Both independent wrappers must identify the same resolver. Unknown code is left alone.
static inline UnityCallSite find_call(UnityRange code, UnityRange strings, UnityRange nativeCode,
                               UnityRange data, const char *name, BOOL setter) {
    UnityCallSite found = {0};
    const uint32_t *words = (const uint32_t *)code.start;
    for (size_t i = 6; i + 12 < code.size / 4; ++i) {
        const uint32_t *p = words + i;
        unsigned literalRegister = setter ? 8 : 0;
        if ((p[0] & 0x9f00001f) != (0x90000000 | literalRegister) ||
            (p[1] & 0xffc003ff) != (0x91000000 | (literalRegister << 5) | literalRegister)) continue;
        uintptr_t literal = page_address(p[0], (uintptr_t)p) + ((p[1] >> 10) & 4095);
        size_t length = strlen(name) + 1;
        if (!contains(strings, literal, length) || memcmp((const void *)literal, name, length)) continue;
        unsigned resultRegister = setter ? 1 : 0;
        // CBZ Xresult, literal-load (16 bytes forward), preceded by LDR Xresult,[X19,#slot].
        if (p[-4] != (0xb4000080 | resultRegister) ||
            (p[-5] & 0xffc003ff) != (0xf9400260 | resultRegister) ||
            (p[-6] & 0x9f00001f) != 0x90000013) continue;
        uintptr_t cache = page_address(p[-6], (uintptr_t)(p - 6)) + ((p[-5] >> 10) & 4095) * 8;
        if ((cache & 7) || !contains(data, cache, sizeof(uintptr_t))) continue;
        size_t call = setter ? 4 : 2;
        if (setter && (p[2] != 0xaa0003f4 || p[3] != 0xaa0803e0 ||
                       p[5] != 0xaa0003e1 || p[6] != 0xaa1403e0)) continue;
        if ((p[call] & 0xfc000000) != 0x94000000) continue;
        size_t store = setter ? 7 : 3;
        uint32_t expectedStore = 0xf9000260 | resultRegister | (p[-5] & 0x003ffc00);
        if (p[store] != expectedStore || p[store + 1] != 0xa9417bfd ||
            p[store + 2] != 0xa8c24ff4 || p[store + 3] != (0xd61f0000 | (resultRegister << 5))) continue;
        int64_t offset = p[call] & 0x03ffffff;
        if (offset & (1 << 25)) offset -= 1 << 26;
        uintptr_t resolver = (uintptr_t)(p + call) + offset * 4;
        if (!contains(nativeCode, resolver, 4)) continue;
        // Ambiguity is unsupported, even if another copy appears plausible.
        if (found.resolver) return (UnityCallSite){0};
        found = (UnityCallSite){ resolver, cache };
    }
    return found;
}

static inline UnityRange section_range(const struct mach_header_64 *header, intptr_t slide, const char *section) {
    const struct load_command *command = (const void *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const void *)command;
            const struct section_64 *s = (const void *)(segment + 1);
            for (uint32_t j = 0; j < segment->nsects; ++j, ++s)
                if (!strcmp(s->segname, "__TEXT") && !strcmp(s->sectname, section) &&
                    (segment->initprot & VM_PROT_READ))
                    return (UnityRange){ s->addr + slide, (size_t)s->size };
        }
        command = (const void *)((const char *)command + command->cmdsize);
    }
    return (UnityRange){0};
}

typedef struct {
    uint32_t scannedImages;
    UnityCallSite setter, getter;
    UnityRange nativeCode;
    void *set, *get;
} MulgUnityCallPair;

static inline ResolveInternalCall mulg_unity_pair_resolver(MulgUnityCallPair *pair,
                                                           const char *setterName, const char *getterName) {
#if defined(__arm64__) && !defined(__arm64e__)
    // Only repeat the scan when dyld has loaded another image. Calls stay on the main thread.
    uint32_t count = _dyld_image_count();
    if (!pair->setter.resolver && count != pair->scannedImages) {
        pair->scannedImages = count;
        for (uint32_t i = 0; i < count; ++i) {
            const struct mach_header_64 *header = (const void *)_dyld_get_image_header(i);
            if (!header || header->magic != MH_MAGIC_64) continue;
            intptr_t slide = _dyld_get_image_vmaddr_slide(i);
            UnityRange code = section_range(header, slide, "il2cpp");
            if (!code.size) continue;
            UnityRange strings = section_range(header, slide, "__cstring");
            UnityRange text = section_range(header, slide, "__text");
            UnityRange data = {0};
            const struct load_command *command = (const void *)(header + 1);
            for (uint32_t j = 0; j < header->ncmds; ++j) {
                if (command->cmd == LC_SEGMENT_64) {
                    const struct segment_command_64 *segment = (const void *)command;
                    if (!strcmp(segment->segname, "__DATA") && (segment->initprot & VM_PROT_WRITE))
                        data = (UnityRange){ segment->vmaddr + slide, (size_t)segment->vmsize };
                }
                command = (const void *)((const char *)command + command->cmdsize);
            }
            // Avoid walking executable pages for absent or stripped calls.
            if (!strings.size || !memmem((const void *)strings.start, strings.size, setterName, strlen(setterName) + 1) ||
                !memmem((const void *)strings.start, strings.size, getterName, strlen(getterName) + 1)) continue;
            UnityCallSite s = find_call(code, strings, text, data, setterName, YES);
            UnityCallSite g = find_call(code, strings, text, data, getterName, NO);
            if (s.resolver && s.resolver == g.resolver && s.cache != g.cache) {
                pair->setter = s;
                pair->getter = g;
                pair->nativeCode = text;
                break;
            }
        }
    }
    UnityCallSite setter = pair->setter;
    UnityRange nativeCode = pair->nativeCode;
    if (!setter.resolver) return NULL;
    // A populated game cache proves Unity has registered its calls. Do not invoke a
    // private resolver during startup or execute addresses outside this player's code.
    uintptr_t cached = atomic_load_explicit((_Atomic(uintptr_t) *)setter.cache, memory_order_relaxed);
    uintptr_t cachedGet = atomic_load_explicit((_Atomic(uintptr_t) *)pair->getter.cache, memory_order_relaxed);
    if (!contains(nativeCode, cached, 4) ||
        (cachedGet && !contains(nativeCode, cachedGet, 4))) return NULL;
    ResolveInternalCall resolve = (ResolveInternalCall)setter.resolver;
    void *set = resolve(setterName), *get = resolve(getterName);
    if (!contains(nativeCode, (uintptr_t)set, 4) || !contains(nativeCode, (uintptr_t)get, 4) ||
        (cached && (uintptr_t)set != cached)) return NULL;
    if (get == set || (cachedGet && cachedGet != (uintptr_t)get)) return NULL;
    pair->set = set;
    pair->get = get;
    return resolve;
#else
    return NULL;
#endif
}
