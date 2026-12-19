// Included by MulgGraphicsHooks.m to share its checked IMP dispatch and
// attachment validation. A graph belongs to one classic command buffer.
// Never keep textures, pipelines, encoders or command buffers alive.
enum { GraphSlots = 128, GraphPassLimit = 192, GraphEdgeLimit = 256 };
typedef struct {
    NSUInteger width, height, samples, colors, resolves, draws;
    BOOL valid, depth, full, tiled;
    MTLViewport viewport;
    MTLScissorRect scissor;
} MulgGraphNode;

@interface MulgMetalGraph : NSObject {
@public
    uint64_t generation, target;
    NSMapTable *writers;
    NSMutableOrderedSet *edges;
    NSUInteger count, draws, writes, delayed, decisions, bindings, barriers, invalid;
    BOOL incomplete, connected, unsafe;
}
@end
@implementation MulgMetalGraph
@end

@interface MulgGraphOutput : NSObject {
@public
    MulgGraphNode node;
    NSUInteger ordinal;
    MTLStoreAction actions[10];
    NSMutableOrderedSet *tiles;
}
@end
@implementation MulgGraphOutput
@end

@interface MulgMetalPass : NSObject {
@public
    MulgMetalGraph *graph;
    MulgGraphOutput *output;
    // Each binding identifies a previous writer, not a Metal object.
    NSDictionary *bindings[2][GraphSlots];
    BOOL dirty;
    NSUInteger boundCount[2];
    __weak id<MTLRenderPipelineState> pipeline;
}
@end
@implementation MulgMetalPass
@end

static char graphBufferKey, graphPassKey, graphClassKey;
static _Atomic(uint64_t) graphActive;
static os_unfair_lock graphLock = OS_UNFAIR_LOCK_INIT;
static uint64_t graphTarget, graphGeneration;
static unsigned graphTicks, graphBuffers;
static BOOL graphConnected, graphWindowConnected;
static NSArray *graphEdges;
static NSDictionary *graphCoverage;
static void ensure_pass_hook(void);

// Main thread. Probe in short windows so a menu or delayed scene transition
// does not permanently settle capability discovery. No per-draw logging.
void mulg_graphics_unity_graph(int32_t width, int32_t height) {
    uint64_t target = width > 1 && height > 1 ? ((uint64_t)width << 32) | (uint32_t)height : 0;
    atomic_store(&unityReflectionWanted, target != 0);
    BOOL start = NO;
    os_unfair_lock_lock(&graphLock);
    if (target != graphTarget) {
        graphTarget = target;
        graphConnected = NO;
        graphEdges = nil;
        graphCoverage = nil;
        graphTicks = 0;
        atomic_store(&graphActive, 0);
    }
    if (target) {
        if (graphTicks == 0) {
            graphBuffers = 0;
            graphWindowConnected = NO;
            graphEdges = nil;
            graphCoverage = nil;
            atomic_store(&graphActive, ++graphGeneration);
            start = YES;
        }
        if (++graphTicks == 4) {
            graphConnected = graphWindowConnected;
            atomic_store(&graphActive, 0);
        }
        if (graphTicks >= 30) graphTicks = 0;
    }
    os_unfair_lock_unlock(&graphLock);
    if (start) ensure_pass_hook();
}

static BOOL graph_has_scene(uint64_t target) {
    os_unfair_lock_lock(&graphLock);
    BOOL result = graphConnected && graphTarget == target;
    os_unfair_lock_unlock(&graphLock);
    return result;
}

static NSDictionary *graph_report(void) {
    os_unfair_lock_lock(&graphLock);
    NSArray *edges = graphEdges;
    NSDictionary *coverage = graphCoverage;
    BOOL connected = graphConnected;
    uint64_t target = graphTarget;
    os_unfair_lock_unlock(&graphLock);
    return @{@"width": @(target >> 32), @"height": @((uint32_t)target),
             @"sceneDependency": @(connected), @"coverage": coverage ?: @{}, @"edges": edges ?: @[],
             @"scope": @"Texture bindings at direct draws in one command buffer. Shader reads and effect identity are unverified."};
}

static void graph_commit(id buffer) {
    if (!atomic_load_explicit(&graphActive, memory_order_relaxed)) return;
    MulgMetalGraph *g = objc_getAssociatedObject(buffer, &graphBufferKey);
    if (!g) return;
    objc_setAssociatedObject(buffer, &graphBufferKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    os_unfair_lock_lock(&graphLock);
    if (g->generation == atomic_load(&graphActive) && g->target == graphTarget) {
        if (!g->incomplete && !g->unsafe && g->connected) graphWindowConnected = graphConnected = YES;
        // Preserve partial observations for diagnosis only. An incomplete
        // graph must never qualify a request to change the renderer.
        if (!graphCoverage || g->edges.count > graphEdges.count ||
            (g->edges.count == graphEdges.count && g->count > [graphCoverage[@"passes"] unsignedIntegerValue])) {
            graphEdges = [g->edges.array copy];
            graphCoverage = @{@"passes": @(g->count), @"directDraws": @(g->draws),
                @"attachments": @(g->writes), @"deferredStores": @(g->delayed),
                @"storeDecisions": @(g->decisions), @"textureBindings": @(g->bindings),
                @"unsupportedPasses": @(g->invalid), @"barriers": @(g->barriers),
                @"missingHooks": @(g->unsafe), @"incomplete": @(g->incomplete)};
        }
        if (++graphBuffers >= 32) {
            graphConnected = graphWindowConnected;
            atomic_store(&graphActive, 0);
        }
    }
    os_unfair_lock_unlock(&graphLock);
}

static MulgMetalPass *graph_pass(id encoder) {
    uint64_t generation = atomic_load_explicit(&graphActive, memory_order_relaxed);
    if (!generation) return nil;
    MulgMetalPass *pass = objc_getAssociatedObject(encoder, &graphPassKey);
    return pass && pass->graph->generation == generation ? pass : nil;
}

static void graph_viewport(id encoder, MTLViewport viewport) {
    MulgMetalPass *pass = graph_pass(encoder);
    if (pass) { pass->output->node.viewport = viewport; pass->dirty = YES; }
}

static void graph_scissor(id encoder, MTLScissorRect rect) {
    MulgMetalPass *pass = graph_pass(encoder);
    if (pass) { pass->output->node.scissor = rect; pass->dirty = YES; }
}

static void graph_viewports(id e, SEL cmd, const MTLViewport *values, NSUInteger count) {
    ((__typeof__(&graph_viewports))ORIGINAL(e, cmd, graph_viewports))(e, cmd, values, count);
    MulgMetalPass *p = graph_pass(e);
    if (!p) return;
    if (count != 1 || !values) p->output->node.valid = NO;
    else graph_viewport(e, *values);
}

static void graph_scissors(id e, SEL cmd, const MTLScissorRect *values, NSUInteger count) {
    ((__typeof__(&graph_scissors))ORIGINAL(e, cmd, graph_scissors))(e, cmd, values, count);
    MulgMetalPass *p = graph_pass(e);
    if (!p) return;
    if (count != 1 || !values) p->output->node.valid = NO;
    else graph_scissor(e, *values);
}

static void graph_pipeline(id encoder, SEL cmd, id<MTLRenderPipelineState> pipeline) {
    ((void (*)(id, SEL, id))ORIGINAL(encoder, cmd, graph_pipeline))(encoder, cmd, pipeline);
    MulgMetalPass *pass = graph_pass(encoder);
    if (pass) { pass->pipeline = pipeline; pass->dirty = YES; }
}

static void graph_bind(MulgMetalPass *pass, BOOL fragment, id texture, NSUInteger slot) {
    if (slot >= GraphSlots) { pass->graph->incomplete = YES; return; }
    if (texture) pass->graph->bindings++;
    if (texture) pass->boundCount[fragment] = MAX(pass->boundCount[fragment], slot + 1);
    pass->bindings[fragment][slot] = texture ? [pass->graph->writers objectForKey:texture] : nil;
    pass->dirty = YES;
}

static void graph_texture(id encoder, SEL cmd, id texture, NSUInteger slot) {
    ((void (*)(id, SEL, id, NSUInteger))ORIGINAL(encoder, cmd, graph_texture))(encoder, cmd, texture, slot);
    MulgMetalPass *pass = graph_pass(encoder);
    if (pass) graph_bind(pass, cmd == @selector(setFragmentTexture:atIndex:), texture, slot);
}

static void graph_textures(id encoder, SEL cmd, const id __unsafe_unretained *textures, NSRange range) {
    ((void (*)(id, SEL, const id __unsafe_unretained *, NSRange))ORIGINAL(encoder, cmd, graph_textures))(encoder, cmd, textures, range);
    MulgMetalPass *pass = graph_pass(encoder);
    if (!pass) return;
    if (!textures || range.location > GraphSlots || range.length > GraphSlots - range.location) {
        pass->graph->incomplete = YES;
        return;
    }
    for (NSUInteger i = 0; i < range.length; ++i)
        graph_bind(pass, cmd == @selector(setFragmentTextures:withRange:), textures[i], range.location + i);
}

// Only expose fixed semantic terms. A texture name or label does not give
// permission to change a buffer offset or a game's projection matrix.
static NSString *graph_semantic(id<MTLRenderPipelineState> pipeline, BOOL fragment, NSUInteger slot, BOOL *sceneInput) {
    if (!pipeline) return nil;
    NSDictionary *slots = objc_getAssociatedObject(pipeline, &unityBindingKey);
    NSString *name = slots[@((fragment ? GraphSlots : 0) + slot)];
    if (!slots && [pipeline respondsToSelector:@selector(reflection)]) {
        MTLRenderPipelineReflection *r = pipeline.reflection;
        for (id<MTLBinding> binding in (fragment ? r.fragmentBindings : r.vertexBindings)) {
            if (binding.type != MTLBindingTypeTexture || binding.index != slot || !binding.isUsed ||
                binding.access != MTLBindingAccessReadOnly || !binding.name.length) continue;
            name = binding.name.lowercaseString;
            break;
        }
    }
    if (name.length) {
        *sceneInput = ([name isEqual:@"_cameraopaquetexture"] || [name isEqual:@"_cameracolortexture"] ||
             [name isEqual:@"_cameracolorattachment"] || [name isEqual:@"_cameracolorattachment0"]);
        for (NSString *term in @[@"blur", @"bloom", @"history", @"shadow", @"reflection", @"lighting",
                                  @"occlusion", @"gbuffer", @"depth", @"hdr", @"ssr", @"ssao"])
            if ([name containsString:term]) return term;
    }
    return nil;
}

static void graph_draw(id encoder) {
    MulgMetalPass *p = graph_pass(encoder);
    if (!p || p->graph->incomplete) return;
    MulgGraphNode *n = &p->output->node;
    n->draws++;
    p->graph->draws++;
    if (!p->dirty) return;
    p->dirty = NO;
    MTLViewport v = n->viewport;
    MTLScissorRect s = n->scissor;
    BOOL full = v.originX == 0 && v.originY == 0 && v.width == n->width && v.height == n->height &&
        !s.x && !s.y && s.width == n->width && s.height == n->height;
    n->full |= full;
    n->tiled |= !full;
    if (!full && n->depth && !n->colors && p->output->tiles.count < 64 &&
        isfinite(v.originX) && isfinite(v.originY) && isfinite(v.width) && isfinite(v.height)) {
        if (!p->output->tiles) p->output->tiles = [NSMutableOrderedSet orderedSet];
        [p->output->tiles addObject:@{@"viewport": @[@(v.originX), @(v.originY), @(v.width), @(v.height)],
                                      @"scissor": @[@(s.x), @(s.y), @(s.width), @(s.height)]}];
    }
    MulgMetalGraph *g = p->graph;
    if (!n->valid) return;
    for (NSUInteger stage = 0; stage < 2; ++stage) {
        for (NSUInteger slot = 0; slot < p->boundCount[stage]; ++slot) {
            NSDictionary *writer = p->bindings[stage][slot];
            if (!writer) continue;
            MulgGraphOutput *source = writer[@"pass"];
            if (source == p->output || !source->node.draws || !source->node.valid) continue;
            // Unity can create the pass with an unknown store action and
            // finalize it just before endEncoding. Consult the final action
            // for this exact attachment, including the independent resolve.
            MTLStoreAction action = source->actions[[writer[@"index"] unsignedIntegerValue]];
            BOOL resolve = [writer[@"resolve"] boolValue];
            if (action != MTLStoreActionStoreAndMultisampleResolve &&
                action != (resolve ? MTLStoreActionMultisampleResolve : MTLStoreActionStore)) continue;
            MulgGraphNode a = source->node;
            BOOL sceneInput = NO;
            NSString *term = graph_semantic(p->pipeline, stage, slot, &sceneInput);
            BOOL filtered = [term isEqual:@"blur"] || [term isEqual:@"bloom"] || [term isEqual:@"history"];
            BOOL target = n->width == (g->target >> 32) && n->height == (uint32_t)g->target;
            if (stage && sceneInput && [writer[@"attachment"] hasPrefix:@"color"] &&
                full && target && n->colors && a.colors && a.depth && a.full && !a.tiled &&
                !filtered && a.width <= n->width && a.height <= n->height &&
                a.width * n->height == a.height * n->width) g->connected = YES;
            if (g->edges.count >= GraphEdgeLimit) { g->incomplete = YES; return; }
            NSDictionary *edge = @{@"producer": @(source->ordinal), @"consumer": @(p->output->ordinal),
                @"sourceWidth": @(a.width), @"sourceHeight": @(a.height), @"width": @(n->width),
                @"height": @(n->height), @"sourceColors": @(a.colors), @"sourceDepth": @(a.depth),
                @"samples": @(a.samples), @"resolves": @(a.resolves), @"attachment": writer[@"attachment"],
                @"reflectedSceneInput": @(sceneInput), @"sourceTiled": @(a.tiled), @"depthTiles": source->tiles.array ?: @[], @"fullConsumer": @(full), @"stage": stage ? @"fragment" : @"vertex",
                @"slot": @(slot), @"reflectionHint": term ?: @"unknown"};
            if (![g->edges.lastObject isEqual:edge]) [g->edges addObject:edge];
        }
    }
}

#define GRAPH_DRAW(name, signature, args, nonzero) \
    static void name signature { \
        if (nonzero) graph_draw(e); \
        ((__typeof__(&name))ORIGINAL(e, cmd, name))args; \
    }
#define START id e, SEL cmd, NSUInteger type
#define INDEXED START, NSUInteger count, NSUInteger indexType, id buffer, NSUInteger offset
GRAPH_DRAW(graph_plain, (START, NSUInteger start, NSUInteger count), (e,cmd,type,start,count), count)
GRAPH_DRAW(graph_instances, (START, NSUInteger start, NSUInteger count, NSUInteger instances),
           (e,cmd,type,start,count,instances), count && instances)
GRAPH_DRAW(graph_base, (START, NSUInteger start, NSUInteger count, NSUInteger instances, NSUInteger base),
           (e,cmd,type,start,count,instances,base), count && instances)
GRAPH_DRAW(graph_indexed, (INDEXED), (e,cmd,type,count,indexType,buffer,offset), count)
GRAPH_DRAW(graph_indexed_instances, (INDEXED, NSUInteger instances),
           (e,cmd,type,count,indexType,buffer,offset,instances), count && instances)
GRAPH_DRAW(graph_indexed_base, (INDEXED, NSUInteger instances, NSInteger vertex, NSUInteger base),
           (e,cmd,type,count,indexType,buffer,offset,instances,vertex,base), count && instances)
#undef INDEXED
#undef START
#undef GRAPH_DRAW

static void graph_set_action(id encoder, NSUInteger index, MTLStoreAction action) {
    MulgMetalPass *p = graph_pass(encoder);
    if (!p || index >= 10) return;
    p->output->actions[index] = action;
    p->graph->decisions++;
}

static void graph_color_store(id encoder, SEL cmd, MTLStoreAction action, NSUInteger index) {
    ((__typeof__(&graph_color_store))ORIGINAL(encoder, cmd, graph_color_store))(encoder, cmd, action, index);
    if (index < 8) graph_set_action(encoder, index, action);
}

static void graph_depth_store(id encoder, SEL cmd, MTLStoreAction action) {
    ((__typeof__(&graph_depth_store))ORIGINAL(encoder, cmd, graph_depth_store))(encoder, cmd, action);
    graph_set_action(encoder, cmd == @selector(setDepthStoreAction:) ? 8 : 9, action);
}

static BOOL graph_install(Class cls) {
    NSNumber *installed = objc_getAssociatedObject(cls, &graphClassKey);
    if (installed) return installed.boolValue;
    @synchronized (mulg_lock(cls)) {
        installed = objc_getAssociatedObject(cls, &graphClassKey);
        if (installed) return installed.boolValue;
        BOOL complete = YES;
#define GRAPH_HOOK(methodName, function, ...) complete &= mulg_swizzle_checked_owned("graphics", cls, @selector(methodName), \
        (IMP)function, NULL, @encode(void), @[__VA_ARGS__]) == MulgSwizzleResultReplaced
#define U @(@encode(NSUInteger))
#define O @(@encode(id))
        GRAPH_HOOK(setColorStoreAction:atIndex:, graph_color_store, @(@encode(MTLStoreAction)),U);
        GRAPH_HOOK(setDepthStoreAction:, graph_depth_store, @(@encode(MTLStoreAction)));
        GRAPH_HOOK(setStencilStoreAction:, graph_depth_store, @(@encode(MTLStoreAction)));
        GRAPH_HOOK(setViewport:, observe_viewport, @(@encode(MTLViewport)));
        GRAPH_HOOK(setScissorRect:, observe_scissor, @(@encode(MTLScissorRect)));
        GRAPH_HOOK(setViewports:count:, graph_viewports, @(@encode(const MTLViewport *)),U);
        GRAPH_HOOK(setScissorRects:count:, graph_scissors, @(@encode(const MTLScissorRect *)),U);
        GRAPH_HOOK(setRenderPipelineState:, graph_pipeline, O);
        GRAPH_HOOK(setFragmentTexture:atIndex:, graph_texture, O,U);
        GRAPH_HOOK(setVertexTexture:atIndex:, graph_texture, O,U);
        GRAPH_HOOK(setFragmentTextures:withRange:, graph_textures, @(@encode(const id __unsafe_unretained *)), @(@encode(NSRange)));
        GRAPH_HOOK(setVertexTextures:withRange:, graph_textures, @(@encode(const id __unsafe_unretained *)), @(@encode(NSRange)));
        GRAPH_HOOK(drawPrimitives:vertexStart:vertexCount:, graph_plain, U,U,U);
        GRAPH_HOOK(drawPrimitives:vertexStart:vertexCount:instanceCount:, graph_instances, U,U,U,U);
        GRAPH_HOOK(drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:, graph_base, U,U,U,U,U);
        GRAPH_HOOK(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:, graph_indexed, U,U,U,O,U);
        GRAPH_HOOK(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:, graph_indexed_instances, U,U,U,O,U,U);
        GRAPH_HOOK(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:,
                   graph_indexed_base, U,U,U,O,U,U,@(@encode(NSInteger)),U);
#undef O
#undef U
#undef GRAPH_HOOK
        objc_setAssociatedObject(cls, &graphClassKey, @(complete), OBJC_ASSOCIATION_RETAIN);
        return complete;
    }
}

static void graph_attachment(MulgMetalPass *p, MTLRenderPassAttachmentDescriptor *a,
                             NSUInteger index, NSString *name) {
    MulgMetalGraph *g = p->graph;
    if (!a.texture && !a.resolveTexture) return;
    g->writes++;
    p->output->actions[index] = a.storeAction;
    if (a.storeAction == MTLStoreActionUnknown) g->delayed++;
    if (a.texture) [g->writers removeObjectForKey:a.texture];
    if (a.resolveTexture) [g->writers removeObjectForKey:a.resolveTexture];
    if (!p->output->node.valid) return;
    if (a.texture)
        [g->writers setObject:@{@"pass": p->output, @"attachment": name, @"index": @(index), @"resolve": @NO}
                       forKey:a.texture];
    if (a.resolveTexture) {
        p->output->node.resolves++;
        [g->writers setObject:@{@"pass": p->output, @"attachment": [name stringByAppendingString:@"Resolve"],
                               @"index": @(index), @"resolve": @YES} forKey:a.resolveTexture];
    }
}

// Compute, parallel and blit work can replace a texture without a render
// attachment. Never connect writers across these unobserved operations.
static void graph_barrier(id buffer) {
    if (!atomic_load_explicit(&graphActive, memory_order_relaxed)) return;
    MulgMetalGraph *g = objc_getAssociatedObject(buffer, &graphBufferKey);
    if (g) { g->barriers++; [g->writers removeAllObjects]; }
}

static id graph_other(id buffer, SEL cmd) {
    graph_barrier(buffer);
    return ((__typeof__(&graph_other))ORIGINAL(buffer, cmd, graph_other))(buffer, cmd);
}

static id graph_other_descriptor(id buffer, SEL cmd, id descriptor) {
    graph_barrier(buffer);
    return ((__typeof__(&graph_other_descriptor))ORIGINAL(buffer, cmd, graph_other_descriptor))(buffer, cmd, descriptor);
}

static id graph_dispatch(id buffer, SEL cmd, MTLDispatchType type) {
    graph_barrier(buffer);
    return ((__typeof__(&graph_dispatch))ORIGINAL(buffer, cmd, graph_dispatch))(buffer, cmd, type);
}

static char graphBarriersKey;
static void graph_install_barriers(Class cls) {
    if (!atomic_load(&graphActive) || objc_getAssociatedObject(cls, &graphBarriersKey)) return;
    BOOL complete = YES;
    for (NSString *name in @[@"blitCommandEncoder", @"computeCommandEncoder", @"computeCommandEncoderWithDescriptor:",
                             @"blitCommandEncoderWithDescriptor:", @"parallelRenderCommandEncoderWithDescriptor:",
                             @"computeCommandEncoderWithDispatchType:"]) {
        SEL cmd = NSSelectorFromString(name);
        if (!class_getInstanceMethod(cls, cmd)) continue;
        BOOL dispatch = cmd == @selector(computeCommandEncoderWithDispatchType:);
        BOOL argument = [name hasSuffix:@":"];
        IMP replacement = dispatch ? (IMP)graph_dispatch : argument ? (IMP)graph_other_descriptor : (IMP)graph_other;
        NSArray *types = dispatch ? @[@(@encode(MTLDispatchType))] : argument ? @[@(@encode(id))] : @[];
        complete &= mulg_swizzle_checked_owned("graphics", cls, cmd, replacement, NULL, @encode(id), types) == MulgSwizzleResultReplaced;
    }
    objc_setAssociatedObject(cls, &graphBarriersKey, @(complete), OBJC_ASSOCIATION_RETAIN);
}

static void graph_begin(id buffer, id encoder, MTLRenderPassDescriptor *d, uint64_t generation) {
    MulgMetalGraph *g = objc_getAssociatedObject(buffer, &graphBufferKey);
    if (!g || g->generation != generation) {
        os_unfair_lock_lock(&graphLock);
        uint64_t target = generation == atomic_load(&graphActive) ? graphTarget : 0;
        os_unfair_lock_unlock(&graphLock);
        if (!target) return;
        g = [MulgMetalGraph new];
        g->generation = generation;
        g->unsafe = ![objc_getAssociatedObject(object_getClass(buffer), &graphBarriersKey) boolValue];
        g->target = target;
        g->writers = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                          valueOptions:NSPointerFunctionsStrongMemory];
        g->edges = [NSMutableOrderedSet orderedSet];
        objc_setAssociatedObject(buffer, &graphBufferKey, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (++g->count > GraphPassLimit) g->incomplete = YES;
    if (g->incomplete) return;
    if (!graph_install(object_getClass(encoder))) g->unsafe = YES;
    MulgMetalPass *p = [MulgMetalPass new];
    p->output = [MulgGraphOutput new];
    p->output->ordinal = g->count;
    p->graph = g;
    p->dirty = YES;
    MulgGraphNode *n = &p->output->node;
    id<MTLTexture> base = d.depthAttachment.texture ?: d.colorAttachments[0].texture;
    n->width = base.width;
    n->height = base.height;
    n->samples = base.sampleCount;
    n->depth = d.depthAttachment.texture != nil;
    n->viewport = (MTLViewport){0, 0, n->width, n->height, 0, 1};
    n->scissor = (MTLScissorRect){0, 0, n->width, n->height};
    n->valid = n->width && n->height && n->samples && d.renderTargetArrayLength <= 1 && !d.rasterizationRateMap &&
        (!d.renderTargetWidth || d.renderTargetWidth == n->width) &&
        (!d.renderTargetHeight || d.renderTargetHeight == n->height) &&
        unity_attachment(d.depthAttachment, n->width, n->height, n->samples) &&
        unity_attachment(d.stencilAttachment, n->width, n->height, n->samples);
    for (NSUInteger i = 0; i < 8; ++i) {
        if (d.colorAttachments[i].texture) n->colors++;
        n->valid &= unity_attachment(d.colorAttachments[i], n->width, n->height, n->samples);
    }
    if (!n->valid) g->invalid++;
    graph_attachment(p, d.stencilAttachment, 9, @"stencil");
    graph_attachment(p, d.depthAttachment, 8, @"depth");
    for (NSUInteger i = 0; i < 8; ++i)
        if (d.colorAttachments[i].texture || d.colorAttachments[i].resolveTexture)
            graph_attachment(p, d.colorAttachments[i], i, [NSString stringWithFormat:@"color%lu", (unsigned long)i]);
    objc_setAssociatedObject(encoder, &graphPassKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
