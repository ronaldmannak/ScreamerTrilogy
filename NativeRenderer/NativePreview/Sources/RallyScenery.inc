// SPDX-License-Identifier: GPL-3.0-only

struct RallyScenery {
    id<MTLTexture> day=nil,night=nil;
    NSUInteger materials=0,effects=0;
    int track=-1;
    bool pairedSky=false;
};

// The world ID belongs to the loaded bank. Never infer the course from
// material order or from the currently requested weather transition.
static int rallyTrack(NSDictionary *scene) {
    id sky=scene[@"sky"];
    if(!hdTracksRequested || ![scene[@"title"] isEqual:@"Screamer Rally: captured original track"] ||
       ![sky isKindOfClass:NSDictionary.class] ||
       ![sky[@"source"] isEqual:@"original-owned-Rally-DAT-BCK-low16"])return -1;
    id index=sky[@"track_id"];
    if(![index isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)index)==CFBooleanGetTypeID())return -1;
    double value=[index doubleValue];
    return value>=0 && value<=6 && value==std::floor(value)?int(value):-1;
}

static bool validRallyExtent(NSUInteger w,NSUInteger h) {
    return w>=4 && h>=4 && w<=256 && h<=256;
}

static NSUInteger rallyScale(ChinaRole role,NSUInteger w,NSUInteger h) {
    if(role==ChinaRole::Paint || role==ChinaRole::Rim)return std::max(w,h)>128?4:8;
    if(role==ChinaRole::Rubber)return 16;
    if(role==ChinaRole::Road || role==ChinaRole::Forest || role==ChinaRole::Surface)return 4;
    return std::max(w,h)>128?4:8;
}

static NSUInteger detailCost(NSUInteger w,NSUInteger h,NSUInteger scale) {
    // Include the full mip chain, even for narrow images.
    NSUInteger total=0;
    for(w*=scale,h*=scale;;w=std::max<NSUInteger>(1,w/2),h=std::max<NSUInteger>(1,h/2)){
        total+=4*w*h;
        if(w==1 && h==1)return total;
    }
}

// Course order is the original zero-based race index. Each outdoor
// painting contains its day bank above the corresponding night bank.
struct CourseArt {
    NSString *sky;
    NSString *materials;
    unsigned row;
};
static CourseArt courseArt(int track) {
    switch(track){
        case 0:return {@"downs.png",@"hinterland.png",0};
        case 1:return {@"alpine.png",@"hinterland.png",1};
        case 2:return {@"karst.png",@"outdoors.png",0};
        case 3:return {@"rockies.png",@"woodlands.png",0};
        case 4:return {@"lowlands.png",@"woodlands.png",1};
        case 5:return {@"mesas.png",@"badlands.png",0};
        case 6:return {@"floodlights.png",@"badlands.png",1};
        default:return {nil,nil,0};
    }
}

static ChinaRole rallyWorldRole(int track,NSString *digest,const Batch &b) {
    if(track<0 || track>6 || b.instance>=0 || b.blend || b.s1Reflection)return ChinaRole::None;
    // Only hand-mapped China images get new silhouettes and buildings.
    // Other tracks keep their own outlines, lettering, palette and seams.
    if(track==2)return chinaRole(digest);
    if(b.alphaTest>0)return ChinaRole::Cutout;
    return b.groundDetail?ChinaRole::Road:ChinaRole::Surface;
}

static ChinaRole rallyEffectRole(NSString *effect,BlendMode mode) {
    if([effect isEqual:@"smoke"] && mode==BlendMode::Alpha)return ChinaRole::Dust;
    if([effect isEqual:@"shadow"] && mode==BlendMode::Alpha)return ChinaRole::Shadow;
    if([effect isEqual:@"mark"] && mode==BlendMode::Opaque)return ChinaRole::Rubber;
    if(!effect && mode==BlendMode::Modulate2x)return ChinaRole::Beam;
    return ChinaRole::None;
}

using MaterialRequests=std::map<NSUInteger,ChinaRole>;
static bool bakeMaterials(const MaterialRequests &requests,NSMutableArray<id<MTLTexture>> *textures,
                          id<MTLCommandQueue> queue,id<MTLLibrary> library,NSArray *art,
                          uint32_t course,uint32_t row,NSUInteger budget);

// The scene loader runs on its own queue. Only publish the replacement
// set once both the compute pass and mip generation have completed.
static RallyScenery prepareRallyScenery(NSDictionary *scene,const std::vector<Batch> &batches,
          NSMutableArray<id<MTLTexture>> *textures,id<MTLCommandQueue> queue,
          id<MTLLibrary> library,MTKTextureLoader *loader) {
    int track=rallyTrack(scene);
    if(track<0)return {};
    NSArray *metadata=scene[@"textures"];
    std::map<NSUInteger,ChinaRole> requests;
    auto visit=[](const Batch &b,const auto &fn){
        fn(b.texture);
        for(NSInteger i:b.animationTextures)fn(i);
    };
    for(const auto &b:batches){
        if(b.instance>=0)continue;
        visit(b,[&](NSInteger index){
            if(index<0 || (NSUInteger)index>=metadata.count || (NSUInteger)index>=textures.count)return;
            id item=metadata[index];
            if(![item isKindOfClass:NSDictionary.class])return;
            auto tex=textures[index];
            if(!validRallyExtent(tex.width,tex.height) || std::max(tex.width,tex.height)<16)return;
            auto role=rallyWorldRole(track,item[@"sha256"],b);
            if(role!=ChinaRole::None)requests.emplace(index,role);
        });
    }
    if(requests.empty())return {};
    RallyScenery result;
    const NSUInteger worldCount=requests.size();
    // Keep the original particle roster, visibility and animation clocks.
    for(const auto &b:batches){
        if(b.instance<0 || b.rallyEffect==ChinaRole::None)continue;
        visit(b,[&](NSInteger index){
            if(index<(NSInteger)metadata.count || index>=(NSInteger)textures.count)return;
            auto tex=textures[index];
            bool accepted=b.rallyEffect==ChinaRole::Rubber ? tex.width==8 && tex.height==8 :
                          b.rallyEffect==ChinaRole::Beam ? tex.width==64 && tex.height==140 :
                          tex.width==64 && tex.height==64;
            if(accepted)requests.emplace(index,b.rallyEffect);
        });
    }
    const auto spec=courseArt(track);
    result.day=rallyTile(spec.sky,loader,false);
    result.pairedSky=track!=2 && track!=6;
    if(result.pairedSky)result.night=result.day;
    else if(track==2)result.night=rallyTile(@"moonlight.png",loader);
    if(!result.day || (track!=6 && !result.night))return {};
    // Bind the current course's charts. Only China uses the building,
    // silhouette and spectator replacement paths.
    auto ground=rallyTile(spec.materials,loader,false);
    if(!ground)return {};
    NSMutableArray *art=[NSMutableArray array];
    for(NSString *name in @[@"courtyard.png",spec.materials,@"hillside.png",@"woodland.png",@"spectators.png"]){
        auto tex=track!=2 || [name isEqual:spec.materials]?ground:rallyTile(name,loader,false);
        if(!tex)return {};
        [art addObject:tex];
    }
    if(!bakeMaterials(requests,textures,queue,library,art,track,spec.row,256*1024*1024))return {};
    result.track=track;
    result.materials=worldCount;
    result.effects=requests.size()-worldCount;
    return result;
}

static bool bakeMaterials(const MaterialRequests &requests,NSMutableArray<id<MTLTexture>> *textures,
                          id<MTLCommandQueue> queue,id<MTLLibrary> library,NSArray *art,
                          uint32_t course,uint32_t row,NSUInteger budget) {
    if(requests.empty() || art.count!=5)return false;
    auto kernel=[library newFunctionWithName:@"rallyMaterial"];
    if(!kernel)return {};
    auto pipeline=[queue.device newComputePipelineStateWithFunction:kernel error:nil];
    auto command=[queue commandBuffer];
    if(!pipeline || !command)return {};
    auto encoder=[command computeCommandEncoder];
    if(!encoder)return {};
    [encoder setComputePipelineState:pipeline];
    for(NSUInteger n=0;n<art.count;++n)[encoder setTexture:art[n] atIndex:n+2];
    uint32_t chart[2]={course,row};
    [encoder setBytes:chart length:sizeof(chart) atIndex:1];
    NSMutableDictionary<NSNumber *,id<MTLTexture>> *pending=[NSMutableDictionary dictionary];
    // Reserve a 2x mip chain for every later slot before spending spare
    // memory on a larger image. Otherwise one large early cutout can
    // force the entire bank to fall back, even when all slots fit at 2x.
    NSUInteger reserved=0;
    for(const auto &entry:requests){
        auto tex=textures[entry.first];
        if(!validRallyExtent(tex.width,tex.height)){[encoder endEncoding];return false;}
        reserved+=detailCost(tex.width,tex.height,2);
    }
    if(reserved>budget){[encoder endEncoding];return false;}
    NSUInteger bytes=0;
    for(const auto &[index,role]:requests){
        id<MTLTexture> base=textures[index];
        reserved-=detailCost(base.width,base.height,2);
        // Road detail is also projected at render time. Reserve the
        // highest resolution for close cutouts and architectural details.
        NSUInteger scale=rallyScale(role,base.width,base.height);
        if(bytes+reserved+detailCost(base.width,base.height,scale)>budget)scale=2;
        NSUInteger w=base.width*scale,h=base.height*scale;
        if(bytes+detailCost(base.width,base.height,scale)>budget){[encoder endEncoding];return false;}
        auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                    width:w height:h mipmapped:YES];
        d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
        d.storageMode=MTLStorageModePrivate;
        auto tex=[queue.device newTextureWithDescriptor:d];
        if(!tex){[encoder endEncoding];return {};}
        [encoder setTexture:base atIndex:0];[encoder setTexture:tex atIndex:1];
        uint32_t kind=static_cast<uint32_t>(role);
        [encoder setBytes:&kind length:sizeof(kind) atIndex:0];
        [encoder dispatchThreads:MTLSizeMake(w,h,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
        pending[@(index)]=tex;
        bytes+=detailCost(base.width,base.height,scale);
    }
    [encoder endEncoding];
    if(!pending.count)return {};
    auto blit=[command blitCommandEncoder];
    if(!blit)return {};
    for(NSNumber *index in pending)[blit generateMipmapsForTexture:pending[index]];
    [blit endEncoding];
    [command commit];[command waitUntilCompleted];
    if(command.status!=MTLCommandBufferStatusCompleted)return {};
    for(NSNumber *index in pending)textures[index.unsignedIntegerValue]=pending[index];
    return true;
}
