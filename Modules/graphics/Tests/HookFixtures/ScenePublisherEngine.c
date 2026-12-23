// A stand-in for a stripped Unity player's custom render-scale publisher. It is compiled several
// times with other optimizer settings and field offsets, so every copy has its own addresses,
// registers and layout, like successive game updates. Nothing here is copied from a game.
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#ifndef GAP
#define GAP 0
#endif
#define KEEP __attribute__((noinline, used, visibility("hidden")))
#define COLD __attribute__((noinline, cold, noreturn))

typedef struct { uint8_t before[0xbf + GAP]; uint8_t initialized; } Class;
typedef struct { Class *klass; void *monitor; int32_t width, height; } Record;
typedef struct { Class *klass; void *monitor, *bounds; uint32_t count; Record *items[5]; } Records;
typedef struct { Class *klass; void *monitor; uint8_t gap[8 + GAP]; Records *records; } Device;
typedef struct { Class *klass; void *monitor, *native, *extra; uint8_t gap[GAP]; float scale, maximum; uint8_t rest[8]; void *dynamic; } Settings;
typedef struct { Class *klass; void *monitor; uint8_t gap[12 + GAP]; int32_t quality; } Quality;
typedef struct { uint8_t before[0x33610 + GAP * 8]; Quality *quality; uint8_t gap[0x18]; Quality *override; Device *device; } Globals;
typedef struct { uint8_t before[0x5148 + GAP * 8]; Class *renderer; uint8_t gap[0x3ac8]; Class *screen; } Classes;
typedef struct { uint8_t gap[8]; int32_t natural[2]; uint8_t rest[0x14]; int32_t requested[2]; } Output;

Class recordClass, rendererClass = {.initialized = 1}, screenClass = {.initialized = 1};
Record engineRecords[5] = {{&recordClass, 0, 1280, 720}, {&recordClass, 0, 1408, 792}, {&recordClass, 0, 1536, 864},
                           {&recordClass, 0, 1920, 1080}, {&recordClass, 0, 2560, 1440}};
Records recordArray = {0, 0, 0, 5, {&engineRecords[0], &engineRecords[1], &engineRecords[2], &engineRecords[3], &engineRecords[4]}};
Device device = {.records = &recordArray};
uint8_t dynamicSettings[0x20];
Settings engineSettings = {.native = &device, .scale = 0.5f, .maximum = 2, .dynamic = dynamicSettings};
Quality qualityObject = {.quality = 5};
Globals globalsObject = {.quality = &qualityObject, .device = &device};
Globals *volatile globals = &globalsObject;
Classes volatile classes = {.renderer = &rendererClass, .screen = &screenClass};
uint8_t patches[0xa0000];
Output volatile engineOutput = {.requested = {-1, -1}};
int32_t engineScreen[2] = {1920, 1080}, queued[2];
int enginePlatform = 3, publications, outputRequests, nullErrors;
bool engineReady = true, rejectPublish;

KEEP bool has_patch(int32_t method) { return patches[method]; }
KEEP void class_init(Class *klass) { klass->initialized = 1; __asm__ volatile(""); }
COLD KEEP void null_error(void) { nullErrors++; __builtin_trap(); }
KEEP void patched_call(int32_t method) { __asm__ volatile("" :: "r"(method)); }
KEEP int32_t get_platform(void) { if (has_patch(0x9cea7)) { patched_call(0x9cea7); return 0; } return *(volatile int *)&enginePlatform; }
KEEP Settings *get_settings(void) { if (!classes.renderer->initialized) class_init(classes.renderer); return engineReady ? &engineSettings : 0; }
KEEP bool is_alive(void *object, void *other) { __asm__ volatile("" :: "r"(other)); return object != other; }
#ifdef GETTER_ARGUMENT // A version that made the getter an instance method.
#define QUALITY() get_quality(globals->quality)
KEEP int32_t get_quality(Quality *self) { if (has_patch(0x9cef2)) return 0; if (!self) null_error(); return self->quality; }
#else
#define QUALITY() get_quality()
KEEP int32_t get_quality(void) {
    if (has_patch(0x9cef2)) { patched_call(0x9cef2); return 0; }
#ifdef OPTIONAL_OBJECT // Null in normal play, and the game handles that.
    if (globals->override) return globals->override->quality;
#endif
    Quality *q = globals->quality;
    if (!q) null_error();
    return q->quality;
}
#endif
KEEP bool lower_resolution(void) { if (has_patch(0x9ced4)) return false; return *(volatile int *)&enginePlatform == 3; }
KEEP int32_t clamp_index(int32_t v, int32_t low, int32_t high) { return v < low ? low : v > high ? high : v; }
KEEP float lowest(float a, float b) { return a < b ? a : b; }
KEEP float clamp_float(float v, float low, float high) { return v < low ? low : v > high ? high : v; }
KEEP int32_t get_width(void) { if (has_patch(0x8a4bc)) return 0; if (!classes.screen->initialized) class_init(classes.screen); return ((volatile int32_t *)engineScreen)[0]; }
KEEP int32_t get_height(void) { if (has_patch(0x8a4bd)) return 0; if (!classes.screen->initialized) class_init(classes.screen); return ((volatile int32_t *)engineScreen)[1]; }
KEEP float get_aspect(void) { return (float)((volatile int32_t *)engineScreen)[0] / (float)((volatile int32_t *)engineScreen)[1]; }

#ifdef BRANCHED_INDEX // The same choice, compiled to branches instead of a conditional select.
#define LOWER_INDEX() ({ int32_t i; if (lower_resolution()) { __asm__ volatile("mov %w0, #3" : "=r"(i)); __asm__ volatile(""); i = 3; __asm__ volatile("" ::: "memory"); } \
    else { __asm__ volatile("" ::: "cc"); i = 4; } i; })
#else
#define LOWER_INDEX() (lower_resolution() ? 3 : 4)
#endif
#define PUBLISHER(NAME) \
KEEP void NAME(void) { \
    if (has_patch(0x9ced0)) { patched_call(0x9ced0); return; } \
    int32_t platform = get_platform(); \
    if ((platform & ~1) != 2) return; \
    if (!classes.renderer->initialized) class_init(classes.renderer); \
    Settings *settings = get_settings(); \
    if (!settings || !is_alive(settings->native, 0)) return; \
    int32_t quality = QUALITY(); \
    Device *current = globals->device; \
    if (!current) null_error(); \
    Records *list = current->records; \
    if (!list) null_error(); \
    int32_t index = clamp_index(quality - 1, 0, (int32_t)list->count - 1); \
    if (platform == 3 && index == 4) index = LOWER_INDEX();  \
    current = globals->device; \
    if (!current) null_error(); \
    list = current->records; \
    if (!list || (uint32_t)index >= list->count) null_error(); \
    Record *record = list->items[index]; \
    float scale; \
    if (platform == 3) { \
        if (!classes.screen->initialized) class_init(classes.screen); \
        if (get_aspect() < 1.4f) { \
            if (!record) null_error(); \
            int32_t area = record->width * record->height; \
            int32_t w = get_width(); \
            scale = sqrtf((float)area / (float)(w * get_height())); \
            goto store; \
        } \
    } \
    if (!record) null_error(); \
    int32_t recordWidth = record->width; \
    if (!classes.screen->initialized) class_init(classes.screen); \
    float across = (float)recordWidth / (float)get_width(); \
    int32_t recordHeight = record->height; \
    float down = (float)recordHeight / (float)get_height(); \
    scale = lowest(down, across); \
store: \
    *(volatile int *)&publications += 1; \
    if (*(volatile bool *)&rejectPublish) return; \
    settings->scale = clamp_float(scale, 0.1f, 1); \
}
#ifndef NO_PUBLISHER
PUBLISHER(publish)
#else
void publish(void) {}
#endif
#ifdef TWO_PUBLISHERS
PUBLISHER(publish_again)
#endif

typedef struct { void *slots[2]; void (*request)(void *, uint32_t, uint32_t, int, int); } ManagerTable;
typedef struct { const ManagerTable *table; } Manager;
KEEP void manager_request(void *self, uint32_t w, uint32_t h, int mode, int rate) {
    (void)self; (void)mode; (void)rate; queued[0] = (int32_t)w; queued[1] = (int32_t)h; outputRequests++;
}
static const ManagerTable managerTable = {{0, 0}, manager_request};
static Manager managerObject = {&managerTable};
Manager *volatile screenManager = &managerObject;
KEEP Manager *get_manager(void) { return screenManager; }
KEEP void engine_log(const char *format, ...) { __asm__ volatile("" :: "r"(format)); }
KEEP void request_output(uint32_t width, uint32_t height) {
    if (width && height) engine_log("Requesting Resolution: %ux%u\n", width, height);
    else engine_log("Requesting Native Resolution\n");
    Manager *manager = get_manager();
    manager->table->request(manager, width, height, 1, -1);
}
KEEP void rendering_size(int32_t *width, int32_t *height) {
    int32_t w = engineOutput.requested[0], nw = engineOutput.natural[0];
    *width = w > 0 ? w : nw;
    int32_t h = engineOutput.requested[1], nh = engineOutput.natural[1];
    *height = h > 0 ? h : nh;
}

// One engine frame: the queued size becomes the screen. The game does not republish its scale.
void engine_frame(void) {
    engineOutput.requested[0] = queued[0]; engineOutput.requested[1] = queued[1];
    rendering_size(&engineScreen[0], &engineScreen[1]);
}
void engine_start(void) {
    engineOutput.natural[0] = engineScreen[0]; engineOutput.natural[1] = engineScreen[1];
    publish(); publications = 0;
}
float engine_scale(void) { return engineSettings.scale; }
void engine_set_ready(bool ready) { engineReady = ready; rendererClass.initialized = ready; }
void engine_set_device(bool present) { globals->quality = present ? &qualityObject : 0; }
void engine_patch(int32_t method, bool on) { patches[method] = on; }
