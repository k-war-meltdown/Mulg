#import <Foundation/Foundation.h>
#import <MulgEngineHooks.h>
#include <assert.h>
#include <unistd.h>
BOOL mulg_engine_is_game_caller(const void *caller) { return YES; }
void mulg_engine_set_frame_start_delay(double delay) {}
void mulg_engine_frame_presented(void) {}
id mulg_engine_frame_start_context(void) { return nil; }
void mulg_engine_frame_presented_in_context(id context) {}
#import <Metal/Metal.h>
#define MTLCopyAllDevices() @[]
#include "../../Sources/MulgGraphicsHooks/MulgGraphicsHooks.m"
#undef MTLCopyAllDevices

@interface CostTexture : NSObject
@property NSUInteger width, height, sampleCount, pixelFormat;
@property(copy) NSString *label;
@property NSUInteger mipmapLevelCount, textureType;
@property(weak) id parentTexture;
@end
@implementation CostTexture
@end

@interface GraphEncoder : NSObject
@end
@implementation GraphEncoder
- (void)setColorStoreAction:(MTLStoreAction)action atIndex:(NSUInteger)index {}
- (void)setFragmentTexture:(id)texture atIndex:(NSUInteger)index {}
- (void)drawPrimitives:(NSUInteger)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count {}
@end

@interface CostBuffer : NSObject
@end
@implementation CostBuffer
- (void)presentDrawable:(id)drawable {}
- (void)presentDrawable:(id)drawable atTime:(CFTimeInterval)time {}
- (void)presentDrawable:(id)drawable afterMinimumDuration:(CFTimeInterval)duration {}
- (void)commit {}
- (id)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)descriptor { return [NSObject new]; }
@end

int main(void) { @autoreleasepool {
    CostTexture *scene = [CostTexture new], *half = [CostTexture new];
    scene.width = 4092; scene.height = 2160;
    half.width = 2046; half.height = 1080;
    record_pass((id)scene, YES, NO); record_pass((id)half, NO, NO);
    // Alternating known sizes must not acquire the discovery lock again.
    // A regression terminates this fixture, rather than hanging the test runner.
    alarm(3);
    os_unfair_lock_lock(&pass_lock);
    for (int i = 0; i < 1000; i++) { record_pass((id)scene, YES, NO); record_pass((id)half, NO, NO); }
    os_unfair_lock_unlock(&pass_lock);
    alarm(0);
    NSArray *counts = mulg_graphics_render_pass_sizes();
    assert([counts containsObject:@"4092x2160: 1001 passes"]);
    assert([counts containsObject:@"2046x1080: 1001 passes"]);
    // Independent render threads discover/cache the same immutable slots.
    dispatch_apply(100, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t i) {
        record_pass((id)scene, YES, NO); record_pass((id)half, NO, NO);
    });
    counts = mulg_graphics_render_pass_sizes();
    assert([counts containsObject:@"4092x2160: 1101 passes"]);
    assert([counts containsObject:@"2046x1080: 1101 passes"]);
    NSArray *sizes = mulg_graphics_recent_render_pass_sizes()[@"sizes"];
    assert(sizes.count == 2);
    for (NSDictionary *size in sizes) {
        assert([size[@"colorDepthPasses"] intValue] == ([size[@"width"] intValue] == 4092 ? 1101 : 0));
    }

    // Normal launch discovers presentation support without interposing encoders.
    Class bufferClass = objc_lookUpClass("CostBuffer");
    SEL encoderSelector = @selector(renderCommandEncoderWithDescriptor:);
    IMP original = class_getMethodImplementation(bufferClass, encoderSelector);
    assert(!(install_buffer(bufferClass) & MulgGraphicsHookRenderPassSizes));
    assert(class_getMethodImplementation(bufferClass, encoderSelector) == original);
    mulg_graphics_set_diagnostics_enabled(YES);
    assert(class_getMethodImplementation(bufferClass, encoderSelector) != original);
    CostBuffer *buffer = [CostBuffer new];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = (id)scene;
    assert([buffer renderCommandEncoderWithDescriptor:pass]);
    assert([mulg_graphics_render_pass_sizes() containsObject:@"4092x2160: 1102 passes"]);
    mulg_graphics_set_diagnostics_enabled(NO);
    assert([buffer renderCommandEncoderWithDescriptor:pass]);
    assert([mulg_graphics_render_pass_sizes() containsObject:@"4092x2160: 1102 passes"]);

    mulg_graphics_set_scene_trace_enabled(YES);
    scene.sampleCount = half.sampleCount = 1;
    scene_allocation_count = 1;
    scene_allocations[0].observedColorPass = YES;
    scene_allocations[0].observedSameSizeDepth = YES;
    tag_scene_texture(scene, scene_trace_generation, 0);
    MulgSceneAllocationTag *tag = objc_getAssociatedObject(scene, &sceneAllocationKey);
    assert(!atomic_load(&tag->complete));
    MTLRenderPassDescriptor *descriptor = [MTLRenderPassDescriptor renderPassDescriptor];
    descriptor.colorAttachments[0].texture = (id)scene;
    record_scene_pass(descriptor, NULL);
    assert(atomic_load(&tag->complete));
    uint64_t revision = scene_trace_revision;
    record_scene_pass(descriptor, NULL);
    assert(scene_trace_revision == revision);
    mulg_graphics_set_forced_resolution(YES, 3840, 2160);
    scene.width = 3840;
    descriptor.depthAttachment.texture = (id)scene;
    record_scene_pass(descriptor, NULL);
    NSArray *pairs = mulg_graphics_scene_trace()[@"colorDepthPassesAtForcedSize"];
    assert(pairs.count == 1 && [pairs[0][@"width"] intValue] == 3840);
    mulg_graphics_recent_render_pass_sizes();
    mulg_graphics_set_diagnostics_enabled(YES);
    half.label = @"_MainLightShadowmapTexture";
    pass.colorAttachments[0].texture = nil;
    pass.depthAttachment.texture = (id)half;
    assert([buffer renderCommandEncoderWithDescriptor:pass]);
    pass.colorAttachments[1].texture = (id)half;
    assert([buffer renderCommandEncoderWithDescriptor:pass]);
    NSDictionary *report = mulg_graphics_recent_render_pass_sizes();
    assert([[report[@"textureLabelHints"] valueForKey:@"term"] containsObject:@"shadow"]);
    NSDictionary *row = [report[@"sizes"] firstObject];
    assert([row[@"depthOnlyPasses"] intValue] == 1 && [row[@"colorDepthPasses"] intValue] == 1);
    mulg_graphics_set_scene_trace_enabled(NO);
    mulg_graphics_set_diagnostics_enabled(NO);
    mulg_graphics_unity_graph(3176, 1412);
    uint64_t generation = atomic_load(&graphActive);
    CostTexture *depth = [CostTexture new];
    scene.width = 3176; scene.height = 1412;
    half.width = depth.width = 1588; half.height = depth.height = 706;
    depth.sampleCount = 1;
    scene.mipmapLevelCount = half.mipmapLevelCount = depth.mipmapLevelCount = 1;
    scene.textureType = half.textureType = depth.textureType = MTLTextureType2D;
    MTLRenderPassDescriptor *producer = [MTLRenderPassDescriptor renderPassDescriptor];
    producer.colorAttachments[0].texture = (id)half;
    producer.colorAttachments[0].storeAction = MTLStoreActionStore;
    producer.depthAttachment.texture = (id)depth;
    MTLRenderPassDescriptor *consumer = [MTLRenderPassDescriptor renderPassDescriptor];
    consumer.colorAttachments[0].texture = (id)scene;
    GraphEncoder *a = [GraphEncoder new], *b = [GraphEncoder new];
    graph_begin(buffer, a, producer, generation);
    [a drawPrimitives:3 vertexStart:0 vertexCount:3];
    graph_begin(buffer, b, consumer, generation);
    [b setFragmentTexture:half atIndex:1];
    [b setFragmentTexture:nil atIndex:1];
    [b drawPrimitives:3 vertexStart:0 vertexCount:3];
    assert(graph_pass(b)->graph->edges.count == 0);
    [b setFragmentTexture:half atIndex:1];
    [b drawPrimitives:3 vertexStart:0 vertexCount:3];
    graph_commit(buffer);
    assert([graph_report()[@"edges"] count] == 1);
    assert(![graph_report()[@"sceneDependency"] boolValue]); // no reflection
    producer.colorAttachments[0].storeAction = MTLStoreActionUnknown;
    graph_begin(buffer, a, producer, generation);
    [a drawPrimitives:3 vertexStart:0 vertexCount:3];
    [a setColorStoreAction:MTLStoreActionStore atIndex:0];
    graph_begin(buffer, b, consumer, generation);
    [b setFragmentTexture:half atIndex:1];
    [b drawPrimitives:3 vertexStart:0 vertexCount:3];
    assert(graph_pass(b)->graph->edges.count == 1 && graph_pass(b)->graph->decisions == 1);
    graph_commit(buffer);
    graph_begin(buffer, a, producer, generation);
    [a drawPrimitives:3 vertexStart:0 vertexCount:3];
    [a setColorStoreAction:MTLStoreActionDontCare atIndex:0];
    graph_begin(buffer, b, consumer, generation);
    [b setFragmentTexture:half atIndex:1];
    [b drawPrimitives:3 vertexStart:0 vertexCount:3];
    assert(graph_pass(b)->graph->edges.count == 0);
    producer.colorAttachments[0].storeAction = MTLStoreActionStore;
    graph_begin(buffer, a, producer, generation);
    [a drawPrimitives:3 vertexStart:0 vertexCount:3];
    graph_barrier(buffer);
    graph_begin(buffer, b, consumer, generation);
    [b setFragmentTexture:half atIndex:1];
    [b drawPrimitives:3 vertexStart:0 vertexCount:3];
    assert(graph_pass(b)->graph->edges.count == 0);
    mulg_graphics_unity_graph(0, 0);
    assert(!graph_pass(b) && [graph_report()[@"edges"] count] == 0);
} return 0; }
