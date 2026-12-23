// Unity's exported IL2CPP functions, looked up without cost once they are known to be missing.
#pragma once
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <string.h>

/// dlsym for an IL2CPP export. A player that strips its exports never gets them, but a miss searches
/// every loaded image: 25 of them once a second froze the game each time. A name is searched
/// again only after another image was loaded. Main thread only; `name` must be a literal.
static inline void *mulg_unity_symbol(const char *name) {
    static struct { const char *name; uint32_t images; } missing[64];
    static unsigned count;
    uint32_t images = _dyld_image_count();
    unsigned i = 0;
    while (i < count && missing[i].name != name && strcmp(missing[i].name, name)) i++;
    if (i < count && missing[i].images == images) return NULL;
    void *found = dlsym(RTLD_DEFAULT, name);
    if (found) return found;
    if (i == count && count < sizeof missing / sizeof *missing) missing[count++].name = name;
    if (i < count) missing[i].images = images;
    return NULL;
}
