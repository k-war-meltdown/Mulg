// Games mark temporary images purgeable several thousand times a second. The driver refuses views,
// memoryless, heap and small shared allocations, and logs each refusal. Mulg answers those itself,
// with the driver's own answer, and must never touch a request the driver accepts.
#import <Foundation/Foundation.h>
#import <MulgEngineHooks.h>
#include <time.h>
static BOOL gameCaller;
BOOL mulg_engine_is_game_caller(const void *caller) { return gameCaller; }
void mulg_engine_set_frame_start_delay(double delay) {}
void mulg_engine_frame_presented(void) {}
id mulg_engine_frame_start_context(void) { return nil; }
void mulg_engine_frame_presented_in_context(id context) {}
#include "../../Sources/MulgGraphicsHooks/MulgGraphicsHooks.m"

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "line %d: %s\n", __LINE__, #condition); exit(1); } } while (0)
static int driverCalls;
static IMP driver;
static MTLPurgeableState counted(id self, SEL _cmd, MTLPurgeableState state) {
    driverCalls++;
    return ((MTLPurgeableState (*)(id, SEL, MTLPurgeableState))driver)(self, _cmd, state);
}
/// Whether the driver itself keeps a purgeable state for this resource.
static BOOL accepts(id<MTLResource> resource) {
    MTLPurgeableState (*set)(id, SEL, MTLPurgeableState) = (void *)driver;
    set(resource, @selector(setPurgeableState:), MTLPurgeableStateNonVolatile);
    set(resource, @selector(setPurgeableState:), MTLPurgeableStateEmpty);
    return set(resource, @selector(setPurgeableState:), MTLPurgeableStateNonVolatile) == MTLPurgeableStateEmpty;
}

int main(void) { @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) { puts("no Metal device"); return 0; }
    NSMutableArray<id<MTLResource>> *resources = [NSMutableArray array];
    for (NSUInteger length = 4; length < 300000; length *= 2) {
        [resources addObject:[device newBufferWithLength:length options:MTLResourceStorageModeShared]];
        [resources addObject:[device newBufferWithLength:length options:MTLResourceStorageModePrivate]];
    }
    MTLHeapDescriptor *space = [MTLHeapDescriptor new];
    space.size = 32 << 20; space.storageMode = MTLStorageModePrivate;
    id<MTLHeap> heap = [device newHeapWithDescriptor:space];
    for (NSUInteger width = 1; width <= 1024; width *= 2) {
        MTLTextureDescriptor *image = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:width height:width mipmapped:NO];
        image.storageMode = MTLStorageModePrivate; image.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
        id<MTLTexture> texture = [device newTextureWithDescriptor:image];
        [resources addObject:texture];
        [resources addObject:[texture newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm]];
        [resources addObject:[heap newTextureWithDescriptor:image]];
        image.storageMode = MTLStorageModeMemoryless; image.usage = MTLTextureUsageRenderTarget;
        [resources addObject:[device newTextureWithDescriptor:image]];
    }
    Class owner = objc_lookUpClass("IOGPUMetalResource");
    CHECK(owner);
    Method method = class_getInstanceMethod(owner, @selector(setPurgeableState:));
    driver = method_setImplementation(method, (IMP)counted);
    discover_presentation_device(device);

    int accepted = 0, refused = 0;
    for (id<MTLResource> resource in resources) {
        BOOL keeps = accepts(resource);
        int before = driverCalls;
        CHECK([resource setPurgeableState:MTLPurgeableStateEmpty] == MTLPurgeableStateNonVolatile);
        CHECK(driverCalls - before == (keeps ? 1 : 0)); // Refused requests never reach the driver.
        CHECK([resource setPurgeableState:MTLPurgeableStateNonVolatile] ==
              (keeps ? MTLPurgeableStateEmpty : MTLPurgeableStateNonVolatile));
        if (keeps) accepted++; else refused++;
    }
    CHECK(accepted > 10 && refused > 10);
    id<MTLResource> view = resources[resources.count - 3];
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 100000; i++) [view setPurgeableState:MTLPurgeableStateEmpty];
    printf("ok: %d accepted, %d refused, %.3f us per refused call\n", accepted, refused,
           (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e8);
} }
