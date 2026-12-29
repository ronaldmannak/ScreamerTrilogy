// SPDX-License-Identifier: GPL-3.0-only
// The two road games use different asset tables. Identify materials from
// the batches that actually draw them, never the order of the texture bank.
static bool roadScene(NSString *title){
    return [title isKindOfClass:NSString.class] &&
        ([title hasPrefix:@"Screamer (1995): original track "] ||
         [title isEqual:@"Screamer 2: captured original track"] ||
         [title hasPrefix:@"Screamer 2: original "]);
}

static NSSet *roadVehicles(NSDictionary *cars,bool first){
    NSMutableSet *result=[NSMutableSet set];
    NSArray *models=cars[first?@"instances":@"dynamic_instances"];
    if(![models isKindOfClass:NSArray.class])return result;
    for(NSDictionary *part in models){
        if(![part isKindOfClass:NSDictionary.class] || ![part[@"id"] isKindOfClass:NSString.class])continue;
        NSArray *names=part[@"part_names"];
        if(![names isKindOfClass:NSArray.class])continue;
        if([names containsObject:@"MV_mauto"] || (first && names.count==1 &&
           [@[@"fauto",@"rauto",@"fai",@"rli",@"rri",@"fli",@"fri",@"blx",@"brx",@"flx",@"frx"]
              containsObject:names.firstObject]))[result addObject:part[@"id"]];
    }
    return result;
}

static RallyScenery prepareRoadMaterials(NSDictionary *scene,NSDictionary *cars,
        const std::vector<Batch> &batches,NSMutableArray<id<MTLTexture>> *textures,
        id<MTLCommandQueue> queue,id<MTLLibrary> library,MTKTextureLoader *loader,NSUInteger &carCount){
    bool first=[scene[@"title"] hasPrefix:@"Screamer (1995)"];
    NSSet *vehicles=roadVehicles(cars,first);
    NSArray *actors=cars[@"dynamic_instances"];
    MaterialRequests scenery,paint;
    std::set<NSUInteger> protectedSlots;
    NSUInteger worldCount=[scene[@"textures"] count];
    for(const auto &b:batches){
        bool dynamic=b.instance>=0;
        bool vehicle=dynamic && (NSUInteger)b.instance<actors.count &&
            [vehicles containsObject:actors[b.instance][@"id"]];
        auto visit=[&](NSInteger slot){
            if(slot<0 || (NSUInteger)slot>=textures.count)return;
            auto tex=textures[slot];
            if(tex.pixelFormat==MTLPixelFormatR8Uint || !validRallyExtent(tex.width,tex.height))return;
            // A shared face used for lighting or environment mapping must
            // retain its source values even if another batch is opaque.
            if(b.s1Reflection || (b.blend && b.rallyEffect==ChinaRole::None)){
                protectedSlots.insert(slot);
                return;
            }
            if(dynamic && (NSUInteger)slot<worldCount)return;
            if(b.rallyEffect!=ChinaRole::None){
                if(hdTracksRequested)scenery[slot]=b.rallyEffect;
            }else if(vehicle){
                if(hdCarsRequested)paint[slot]=b.alphaTest?ChinaRole::Rim:ChinaRole::Paint;
            }else if(hdTracksRequested && !b.blend && std::max(tex.width,tex.height)>=16){
                scenery.emplace(slot,b.alphaTest?ChinaRole::Cutout:
                    b.groundDetail?ChinaRole::Road:ChinaRole::Surface);
            }
        };
        visit(b.texture);
        for(NSInteger slot:b.animationTextures)visit(slot);
        for(NSInteger slot:b.reflectionTextures)if(slot>=0)protectedSlots.insert(slot);
    }
    for(auto slot:protectedSlots){scenery.erase(slot);paint.erase(slot);}
    for(const auto &entry:paint)scenery.erase(entry.first);
    // Background and vehicle upgrades have independent memory limits and
    // commits. No partially generated bank is published on allocation failure.
    RallyScenery result;
    int track=-1;
    if(first)track=[[[scene[@"title"] componentsSeparatedByString:@" "] lastObject] intValue]-1;
    else if([scene[@"track_id"] isKindOfClass:NSNumber.class])track=[scene[@"track_id"] intValue];
    if(track<0 || track>6)track=-1;
    result.track=track;
    NSString *chart=track==2 || track==5?@"badlands.png":
                    track==1 || track==4?@"hinterland.png":@"woodlands.png";
    auto detail=rallyTile(chart,loader,false,true);
    if(!detail)return result;
    NSArray *art=@[detail,detail,detail,detail,detail];
    if(bakeMaterials(scenery,textures,queue,library,art,7,track>=3,192*1024*1024)){
        for(const auto &entry:scenery){
            if(entry.second==ChinaRole::Dust || entry.second==ChinaRole::Shadow ||
               entry.second==ChinaRole::Beam || entry.second==ChinaRole::Rubber)++result.effects;
            else ++result.materials;
        }
    }
    if(bakeMaterials(paint,textures,queue,library,art,7,0,64*1024*1024))carCount=paint.size();
    return result;
}

// S1 stores three adjacent horizontal spans including the original row
// spill. S2 uses a single repeating strip. Preserve the exact UV domains.
static id<MTLTexture> roadPanorama(id<MTLTexture> base,id<MTLCommandQueue> queue,
                                  id<MTLComputePipelineState> pipeline){
    if(base.height!=256 || (base.width!=256 && base.width!=1536))return base;
    auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:base.width*4 height:base.height*4 mipmapped:YES];
    desc.storageMode=MTLStorageModePrivate;
    desc.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
    auto texture=[queue.device newTextureWithDescriptor:desc];
    if(!texture)return base;
    auto command=[queue commandBuffer];
    auto encoder=[command computeCommandEncoder];
    if(!encoder)return base;
    [encoder setComputePipelineState:pipeline];
    [encoder setTexture:base atIndex:0];[encoder setTexture:texture atIndex:1];
    [encoder dispatchThreads:MTLSizeMake(texture.width,texture.height,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [encoder endEncoding];
    auto blit=[command blitCommandEncoder];
    if(!blit)return base;
    [blit generateMipmapsForTexture:texture];
    [blit endEncoding];
    [command commit];[command waitUntilCompleted];
    return command.status==MTLCommandBufferStatusCompleted?texture:base;
}
