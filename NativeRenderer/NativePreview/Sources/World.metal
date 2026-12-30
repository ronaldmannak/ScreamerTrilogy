// Native Metal preview renderer. Game data is supplied separately from owned assets.
#include <metal_stdlib>
using namespace metal;
struct VertexIn {
    float3 position [[attribute(0)]];
    float2 uv [[attribute(1)]];
    float4 color [[attribute(2)]];
    float3 normal [[attribute(3)]];
};
// Must match ConditionsUniforms in Conditions.inc. These are presentation-only.
struct ConditionsUniforms {
    float4 weights; // night haze, original fog, reserved, Glide W scale
    float4 fogColor;
    float4 nightTable[16];
    float4 fogTable[16];
};
struct Uniforms {
    float4x4 relativeWorldToClip;
    float4 eye;
    float4 options; // textured, alpha threshold, original blend equation, S1 A0 reflection
    float4x4 localToWorld;
    float4x4 reflectionWorldToView;
    float4 reflectionScroll;
    ConditionsUniforms conditions;
};
struct VertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float3 relativeWorld;
    float viewDepth;
};
// Original S1 C2270/C24E0 and DBB raster path. Preserve signed UVs
// through interpolation; the repeating sampler wraps only at texture access.
float2 originalS1ReflectionUV(float3 view, float3 normal, float2 scroll) {
    float3 incident = view * rsqrt(max(dot(view, view), 1.0e-20));
    float3 reflected = 2.0 * dot(normal, incident) * normal - incident;
    // FNINIT + FIST rounds nearest with ties-to-even; source normals stay unnormalized.
    return (127.0 + rint(127.0 * reflected.xz)) / 256.0 - scroll;
}
vertex VertexOut worldVertex(VertexIn v [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    VertexOut o;
    o.relativeWorld = (u.localToWorld * float4(v.position, 1.0)).xyz - u.eye.xyz;
    o.position = u.relativeWorldToClip * float4(o.relativeWorld, 1.0);
    o.viewDepth = o.position.w;
    // Only adjust clip depth. UV projection and original W fog remain intact.
    float pull = u.reflectionScroll.z;
    if (pull != 0.0 && o.position.w > 128.0)
        o.position.z -= min(o.position.z, pull * 128.0 / max(o.position.w - pull, 128.0));
    o.uv = v.uv;
    o.color = v.color;
    if(u.reflectionScroll.w>0.f){
        // Only opaque, flat-shaded tire barrels carry these coordinates.
        o.uv=v.position.yz;
        o.color.a=abs(v.position.x)/u.reflectionScroll.w;
    }
    if (u.options.w > 0.5) {
        float3 world = (u.localToWorld * float4(v.position, 1.0)).xyz;
        float3 view = (u.reflectionWorldToView * float4(world, 1.0)).xyz;
        float3 n = (u.reflectionWorldToView * u.localToWorld * float4(v.normal, 0.0)).xyz;
        o.uv = originalS1ReflectionUV(view, n, u.reflectionScroll.xy);
    }
    return o;
}
// Night artwork is selected from the owned original texture/model banks.
// Preserve its colors; the original 3dfx night mode only adds black distance haze.
float originalFogAmount(float depth, constant float4 *table) {
    // Original Glide table coordinates (guFogTableIndexToW), interpolated in
    // camera W depth. World-space radial distance is a different fog model.
    float w=clamp(depth,1.0,52428.0);
    float exponent=floor(log2(w)),mantissa=w/exp2(exponent);
    uint lane=mantissa>=1.6?3u:mantissa>=4.0/3.0?2u:mantissa>=8.0/7.0?1u:0u;
    uint a=min(uint(exponent)*4u+lane,62u),b=a+1u;
    float wa=exp2(3.0+float(a/4u))/float(8u-a%4u);
    float wb=exp2(3.0+float(b/4u))/float(8u-b%4u);
    return mix(table[a/4u][a%4u],table[b/4u][b%4u],saturate((w-wa)/(wb-wa)));
}
float3 conditionsWorldRGB(float3 color, float viewDepth, constant ConditionsUniforms &conditions) {
    float night=saturate(conditions.weights.x),fog=saturate(conditions.weights.y);
    if(night<=0 && fog<=0)return color; // Preserve the original Day result exactly.
    if(night>0)color*=1-originalFogAmount(viewDepth,conditions.nightTable)*night;
    if(fog>0){
        float amount=originalFogAmount(viewDepth*conditions.weights.w,conditions.fogTable)*fog;
        color=mix(color,conditions.fogColor.rgb,amount);
    }
    return color;
}
float3 conditionsSkyRGB(float3 color, constant ConditionsUniforms &conditions) {
    // Original Fog disables the sky and draws RGB565 BDF7 as a flat fill.
    // That quantized fill is distinct from Glide's B8B8B8 fog blend color.
    return conditions.weights.y>0 ? float3(184.0,188.0,184.0)/255.0 : color;
}
fragment float4 worldFragment(VertexOut v [[stage_in]], constant Uniforms &u [[buffer(1)]],
                              texture2d<float> tex [[texture(0)]], sampler sampling [[sampler(0)]]) {
    float4 color = v.color;
    if (u.options.x > 0.5) color *= tex.sample(sampling, v.uv);
    if(u.reflectionScroll.w>0.f){
        float width=saturate(color.a);
        float2 phase=u.reflectionScroll.xy;
        float2 local=float2(dot(v.uv,phase),dot(v.uv,float2(-phase.y,phase.x)));
        float radius=length(local);
        float angle=atan2(local.y,local.x+.00001f);
        // A whole number of herringbone blocks around the circumference.
        // Use position derivatives to avoid a discontinuity at ±pi.
        float footprint=max(length(dfdx(local)),length(dfdy(local)))/max(radius,1.f);
        float fade=1.f-smoothstep(.035f,.14f,footprint);
        float rib=abs(fract(width*4.f)-.5f);
        float joint=abs(fract(angle*(28.f/6.2831853f)+abs(width-.5f)*1.55f)-.5f);
        float groove=max(1.f-smoothstep(.04f,.12f,rib),1.f-smoothstep(.06f,.15f,joint));
        float tread=fade*smoothstep(70.f,92.f,radius);
        color.rgb*=1.f+tread*(.16f-.55f*groove);
        color.a=1.f;
    }
    if (color.a < u.options.y) discard_fragment();
    // Original textures contain authored shading. Opaque and keyed world
    // materials both write an opaque result after the key test.
    // Original mode 7 grey light cones use 2*source*destination and disable fog.
    float3 rgb=abs(u.options.z-2.0)<0.1?color.rgb:conditionsWorldRGB(color.rgb,v.viewDepth,u.conditions);
    return float4(rgb, u.options.z > 0.5 ? color.a : 1.0);
}
// Original Screamer E0 programmable blending. The destination is the
// current render attachment, so sorted overlapping effects compose in order.
struct S1PaletteTable {
    uchar nearest[64*64*64];
    uchar4 rgba[64*256];
};
float4 s1Shade(uint row,uint index,float4 destination,device const S1PaletteTable &table) {
    // These zero-strength rows are identity maps in all six tracks.
    if(row==0u || row==32u || row==48u)return destination;
    return float4(table.rgba[row*256u+index])/255.0f;
}
fragment float4 s1PaletteFragment(VertexOut v [[stage_in]], float4 destination [[color(0)]],
                                  texture2d<uint,access::read> mask [[texture(0)]],
                                  constant Uniforms &u [[buffer(1)]],
                                  device const S1PaletteTable &table [[buffer(2)]]) {
    uint2 extent=uint2(mask.get_width(),mask.get_height());
    float2 pos=saturate(v.uv)*float2(extent);
    uint3 rgb=uint3(saturate(destination.rgb)*63.0f+0.5f);
    uint index=table.nearest[(rgb.r*64u+rgb.g)*64u+rgb.b];
    if(u.options.x<1.5f)
        return s1Shade(mask.read(min(uint2(pos),extent-1u)).r,index,destination,table);
    // Resolve the four destination-dependent colors first. Interpolating
    // mask indices across a ramp boundary can turn smoke into a shadow.
    pos=clamp(pos-.5f,float2(0.f),float2(extent-1u));
    uint2 lo=uint2(pos),hi=min(lo+1u,extent-1u);
    float2 f=fract(pos);
    float4 a=s1Shade(mask.read(lo).r,index,destination,table);
    float4 b=s1Shade(mask.read(uint2(hi.x,lo.y)).r,index,destination,table);
    float4 c=s1Shade(mask.read(uint2(lo.x,hi.y)).r,index,destination,table);
    float4 d=s1Shade(mask.read(hi).r,index,destination,table);
    return mix(mix(a,b,f.x),mix(c,d,f.x),f.y);
}
struct FramebufferOut { float4 position [[position]]; float2 uv; };
struct FramebufferUniforms { float4 destination;float4 source; };
vertex FramebufferOut framebufferVertex(uint id [[vertex_id]],constant FramebufferUniforms &u [[buffer(0)]]) {
    const float2 positions[6]={float2(-1,-1),float2(1,-1),float2(-1,1),float2(-1,1),float2(1,-1),float2(1,1)};
    FramebufferOut result;result.position=float4(u.destination.xy+positions[id]*u.destination.zw,0,1);
    result.uv=u.source.xy+float2((positions[id].x+1)*.5,(1-positions[id].y)*.5)*u.source.zw;return result;
}
fragment float4 framebufferFragment(FramebufferOut v [[stage_in]],texture2d<float> tex [[texture(0)]],sampler sampling [[sampler(0)]]) {
    return float4(tex.sample(sampling,v.uv).rgb,1);
}
fragment float4 overlayFragment(FramebufferOut v [[stage_in]],texture2d<float> tex [[texture(0)]],sampler sampling [[sampler(0)]]) {
    return tex.sample(sampling,v.uv);
}
// Outside the 4:3 cockpit, continue a few columns of the original trim.
// Alpha follows the live silhouette. Curve and darken it towards the doors
// without copying a dial or stretching the center of the dashboard.
fragment float4 dashboardSideFragment(FramebufferOut v [[stage_in]],
                                       texture2d<float> tex [[texture(0)]],
                                       sampler sampling [[sampler(0)]]) {
    bool left = v.uv.x < 0.0;
    float distance = saturate(left ? -v.uv.x : v.uv.x - 1.0);
    float inset = (0.5 + 5.0 * smoothstep(0.0, 0.65, distance)) / 640.0;
    float2 uv = float2(left ? inset : 1.0 - inset, v.uv.y - 0.04 * distance * distance);
    float4 trim = tex.sample(sampling, uv);
    trim.rgb *= 1.0 - 0.60 * smoothstep(0.0, 1.0, distance);
    return trim;
}
// Blend the two ends over the same longitude in both views. A small
// vertical inset keeps the horizon and clouds inside the chosen bank.
float3 courseSky(texture2d<float> tex,float2 uv,float bank) {
    constexpr sampler sky(coord::normalized,filter::linear,address::clamp_to_edge);
    float x=fract(uv.x+.5f)-.5f;
    float y=clamp(uv.y,.002f,.998f);
    if(bank==3.f || bank==4.f){
        // The original backdrop is square with the top ~40% off screen
        // at level pitch. Each new strip is a 2:1 landscape.
        y=(bank==3.f?0.f:.5f)+.009f+.482f*powr(y,1.7f);
    }else if(bank==5.f)y=clamp((y-.30f)/.70f,.002f,.998f);
    float3 left=tex.sample(sky,float2(.966f+.932f*x,y),level(0.f)).rgb;
    float3 right=tex.sample(sky,float2(.034f+.932f*x,y),level(0.f)).rgb;
    return mix(left,right,smoothstep(-.036f,.036f,x));
}

fragment float4 backgroundFragment(FramebufferOut v [[stage_in]],constant float4 &color [[buffer(0)]],constant Uniforms &u [[buffer(1)]],texture2d<float> tex [[texture(0)]],sampler sampling [[sampler(0)]]) {
    float4 result=color.a>=0 ? color : float4(tex.sample(sampling,v.uv).rgb,1);
    if(color.a< -1.5f)result.rgb=courseSky(tex,v.uv,-color.a);
    return float4(conditionsSkyRGB(result.rgb,u.conditions),result.a);
}

// The private Rally pack supplies straight-alpha glass paint plus a repeating
// environment. Interpolate normals, not already reflected texture coordinates.
// Save only opaque scenery. Alpha is positive linear view depth in game
// units, with zero reserved for the sky and distant terrain.
kernel void rallyCaptureScenery(texture2d<float,access::read> color [[texture(0)]],
        depth2d<float,access::read> depth [[texture(1)]],texture2d<half,access::write> map [[texture(2)]],
        constant float2 &terms [[buffer(0)]],constant uint &firstRow [[buffer(1)]],
        uint2 threadId [[thread_position_in_grid]]) {
    uint2 id=threadId+uint2(0,firstRow);
    uint2 p=min(id*2u+1u,uint2(color.get_width(),color.get_height())-1u);
    float d=depth.read(p);
    float z=d<1.f ? terms.x/(d+terms.y):0.f;
    map.write(half4(half3(color.read(p).rgb),half(z>0.f && z<60000.f?z:0.f)),id);
}

// Trace the reflected world direction against the current camera only.
// Stop at the first crossing. Reject silhouettes, sky and off-screen rays,
// allowing the scrolling environment to cover those directions.
float4 sceneryHit(texture2d<float> map,float4 region,float4 origin,float4 ray) {
    float previous=0.f;
    for(int step=0;step<13;step++){
        float distance=105.f*exp2(float(step)*.58f);
        float4 p=origin+distance*ray;
        if(p.w<128.f)break;
        float2 uv=p.xy/p.w*float2(.5f,-.5f)+.5f;
        float edge=min(min(uv.x,uv.y),min(1.f-uv.x,1.f-uv.y));
        if(edge<.007f)break;
        float2 pixel=region.xy+region.zw*uv;
        if(any(pixel<region.xy+1.f) || any(pixel>=region.xy+region.zw-1.f))break;
        float4 surface=map.read(uint2(pixel*.5f));
        if(surface.a==0.f){previous=0.f;continue;}
        float behind=p.w-surface.a;
        if(behind>=0.f){
            float tolerance=110.f+.24f*(distance-previous);
            float confidence=(1.f-smoothstep(.25f*tolerance,tolerance,behind))*smoothstep(.008f,.095f,edge);
            return float4(surface.rgb,confidence);
        }
        previous=distance;
    }
    return 0.f;
}
struct RallyPane {
    float4 position [[position]];
    float2 uv;
    float3 normal;
    float3 view;
    float3 relative;
    float3 tint;
};
vertex RallyPane rallyGlassVertex(VertexIn v [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float4 world=u.localToWorld*float4(v.position,1);
    RallyPane out;
    out.relative=world.xyz-u.eye.xyz;
    out.position=u.relativeWorldToClip*float4(out.relative,1);
    out.uv=v.uv;
    out.normal=(u.reflectionWorldToView*u.localToWorld*float4(v.normal,0)).xyz;
    out.view=(u.reflectionWorldToView*world).xyz;
    out.tint=v.color.rgb;
    if(u.options.w>.5f){
        out.uv=originalS1ReflectionUV(out.view,out.normal,u.reflectionScroll.xy);
        float pull=u.reflectionScroll.z;
        if(pull!=0.f && out.position.w>128.f)
            out.position.z-=min(out.position.z,pull*128.f/max(out.position.w-pull,128.f));
    }
    return out;
}
fragment float4 rallyGlassFragment(RallyPane in [[stage_in]], constant Uniforms &u [[buffer(1)]],
        texture2d<float> paint [[texture(0)]],texture2d<float> sky [[texture(1)]],
        texture2d<float> panorama [[texture(2)]],texture2d<float> scene [[texture(3)]],
        constant float4 &region [[buffer(2)]],sampler surface [[sampler(0)]], sampler wrap [[sampler(1)]]) {
    float3 v=in.view*rsqrt(max(dot(in.view,in.view),1e-10f));
    float3 n=in.normal*rsqrt(max(dot(in.normal,in.normal),1e-10f));
    float3 ray=2.f*dot(n,v)*n-v;
    if(u.options.w>.5f){
        // A0 uses the original quantized UVs and the unmodified active
        // environment. Offscreen rays and invalid normals keep that color.
        float3 base=paint.sample(wrap,in.uv).rgb;
        if(dot(n,n)>.5f && region.z>0.f){
            float3 worldRay=(float4(-ray,0.f)*u.reflectionWorldToView).xyz;
            float4 hit=sceneryHit(scene,region,u.relativeWorldToClip*float4(in.relative,1),
                                  u.relativeWorldToClip*float4(worldRay,0));
            float grazing=saturate(1.f-abs(dot(v,n)));
            base=mix(base,hit.rgb,hit.a*(.24f+.22f*grazing*grazing));
        }
        return float4(conditionsWorldRGB(base*in.tint,1.f/max(in.position.w,1.e-8f),u.conditions),1.f);
    }
    // Use pane coordinates to keep the footprint two-dimensional at grazing
    // angles. The reflected ray and original scroll move the sky as we turn.
    float2 stretch=float2(paint.get_width(),paint.get_height());
    stretch=max(float2(.38f),stretch*.82f/max(stretch.x,stretch.y));
    float2 uv=.5f+(in.uv-.5f)*stretch+ray.xz*.16f-u.reflectionScroll.xy;
    float4 tint=paint.sample(surface,in.uv);
    float3 reflected=sky.sample(wrap,uv).rgb;
    float grazing=powr(saturate(1.f-abs(dot(v,n))),5.f);
    if(u.reflectionScroll.w<0.f){
        // Take the sky lobe from the active weather bank, in world space.
        // Keep the original scrolling environment and lamp reflections.
        float3 worldRay=(float4(-ray,0.f)*u.reflectionWorldToView).xyz;
        float2 coord=float2(atan2(worldRay.x,worldRay.z+.00001f)/6.2831853f+.5f,
                            clamp(.85f-.83f*worldRay.y,.002f,.998f));
        float bank=-u.reflectionScroll.w;
        float3 skyTint=bank>1.5f?courseSky(panorama,coord,bank):panorama.sample(wrap,coord,level(0.f)).rgb;
        float coverage=smoothstep(.015f,.38f,worldRay.y);
        reflected=mix(reflected,skyTint,coverage*(.23f+.15f*grazing));
        if(region.z>0.f){
            float4 hit=sceneryHit(scene,region,u.relativeWorldToClip*float4(in.relative,1),
                                  u.relativeWorldToClip*float4(worldRay,0));
            reflected=mix(reflected,hit.rgb,hit.a*(.46f+.22f*grazing));
        }
    }
    float visibility=(1.f-tint.a)*(1.f+.48f*grazing);
    float3 rgb=mix(tint.rgb,reflected,saturate(visibility));
    return float4(conditionsWorldRGB(rgb,in.position.w>0 ? 1.f/in.position.w : 0.f,u.conditions),1.f);
}

// Grayscale material detail rides on the original track colors. Keep the
// texture footprint stationary across sector joins, camera changes and fog.
struct ContactGroup {float4 center,wheels[4];};
struct Contacts {float4 info;ContactGroup groups[6];};
float tireContact(float3 p,constant Contacts &contacts) {
    float shadow=0.f;
    for(int i=0;i<int(contacts.info.x);i++){
        constant ContactGroup &car=contacts.groups[i];
        float3 delta=car.center.xyz-p;
        if(dot(delta,delta)>850.f*850.f)continue;
        for(int j=0;j<4;j++){
            float3 d=car.wheels[j].xyz-p;
            // Tire centers are normally about 105 units above the road.
            float height=smoothstep(10.f,76.f,d.y)*(1.f-smoothstep(128.f,245.f,d.y));
            float radius=108.f+.28f*max(0.f,d.y-108.f);
            float r2=dot(d.xz,d.xz)/(radius*radius);
            shadow=max(shadow,height*max(0.f,1.f-r2));
        }
    }
    return shadow*shadow;
}
fragment float4 rallyTerrainFragment(VertexOut v [[stage_in]], constant Uniforms &u [[buffer(1)]],
        texture2d<float> base [[texture(0)]],texture2d<float> gravel [[texture(1)]],
        texture2d<float> verge [[texture(2)]],sampler surface [[sampler(0)]],
        sampler tile [[sampler(1)]],constant Contacts &contacts [[buffer(3)]]) {
    float3 albedo=base.sample(surface,v.uv).rgb;
    float3 normal=cross(dfdx(v.relativeWorld),dfdy(v.relativeWorld));
    float slope=abs(normal.y)*rsqrt(max(dot(normal,normal),1.e-12f));
    float2 pos=v.relativeWorld.xz+u.eye.xz;
    float2 uv=float2(pos.x*.8f+pos.y*.6f,pos.y*.8f-pos.x*.6f)/1750.f;
    float2 lawn=float2(pos.x*.6f-pos.y*.8f,pos.y*.6f+pos.x*.8f)/1480.f;
    // Local contrast removes brightness variations between the two source
    // scans. Mirror repeat avoids a hard join at the edge of either tile.
    float chips=gravel.sample(tile,uv).r-gravel.sample(tile,uv,bias(3.f)).r;
    float grass=verge.sample(tile,lawn).r-verge.sample(tile,lawn,bias(3.f)).r;
    float green=smoothstep(-.045f,.03f,albedo.g-albedo.r)*smoothstep(.015f,.14f,albedo.g-albedo.b);
    float detail=mix(chips*1.25f,grass*1.36f,green);
    float mask=smoothstep(.46f,.77f,slope)*(1.f-smoothstep(5000.f,18500.f,v.viewDepth));
    float3 rgb=v.color.rgb*albedo*(1.f+mask*clamp(detail,-.42f,.42f));
    if(mask>0.f && contacts.info.x>0.f)
        rgb*=1.f-.38f*mask*tireContact(v.relativeWorld+u.eye.xyz,contacts);
    return float4(conditionsWorldRGB(rgb,v.viewDepth,u.conditions),1.f);
}

// Material roles correspond to ChinaMaterials.inc. Generate in private GPU
// memory from the player's current bank. No scene data is saved by this pass.
constexpr sampler atlas(coord::normalized,filter::linear,mip_filter::linear,address::clamp_to_edge);
float3 chinaTile(texture2d<float> sheet,float2 origin,float2 uv,float lod=0.f){
    // Inset the four charts so a neighbouring chart never bleeds through.
    return sheet.sample(atlas,origin*.5f+.014f+.472f*uv,level(lod)).rgb;
}
float luminanceChina(float3 c){return dot(c,float3(.26f,.63f,.11f));}

// Periodic detail keeps the day and night horizons continuous across yaw.
// S1 repeats its sky after 512 source pixels with a one-row displacement.
float roadNoise(float2 p){
    float3 q=fract(float3(p.xyx)*float3(.1031f,.1030f,.0973f));
    q+=dot(q,q.yzx+33.33f);
    return fract((q.x+q.y)*q.z)-.5f;
}
float skyNoise(float2 p,float period){
    float2 i=floor(p),f=fract(p);
    f=f*f*(3.f-2.f*f);
    float x=fmod(i.x,period),next=fmod(i.x+1.f,period);
    return mix(mix(roadNoise(float2(x,i.y)),roadNoise(float2(next,i.y)),f.x),
               mix(roadNoise(float2(x,i.y+1.f)),roadNoise(float2(next,i.y+1.f)),f.x),f.y);
}
kernel void roadSkyMaterial(texture2d<float> base [[texture(0)]],
                            texture2d<float,access::write> output [[texture(1)]],
                            uint2 gid [[thread_position_in_grid]]){
    constexpr sampler wrap(coord::normalized,filter::linear,s_address::repeat,t_address::clamp_to_edge);
    float2 size=float2(output.get_width(),output.get_height());
    if(any(float2(gid)>=size))return;
    float2 uv=(float2(gid)+.5f)/size;
    float2 d=4.f/size;
    float3 color=base.sample(wrap,uv,level(0.f)).rgb;
    float3 mean=.25f*(base.sample(wrap,uv+float2(d.x,0),level(0.f)).rgb+
                       base.sample(wrap,uv-float2(d.x,0),level(0.f)).rgb+
                       base.sample(wrap,uv+float2(0,d.y),level(0.f)).rgb+
                       base.sample(wrap,uv-float2(0,d.y),level(0.f)).rgb);
    float2 p=uv;
    if(base.get_width()==1536){p.x*=3.f;p.y+=p.x/256.f;}
    float clouds=skyNoise(p*float2(48,89),48.f)+.55f*skyNoise(p*float2(126,199),126.f)
                +.25f*skyNoise(p*float2(320,479),320.f);
    float relief=smoothstep(.04f,.55f,luminanceChina(mean))*(1.f-smoothstep(.05f,.24f,length(color-mean)));
    float3 hd=color+clamp((color-mean)*.52f,-.055f,.055f)+.036f*clouds*relief;
    output.write(float4(saturate(hd),1.f),gid);
}

kernel void rallyMaterial(texture2d<float> base [[texture(0)]],
                texture2d<float, access::write> output [[texture(1)]],
                texture2d<float> building [[texture(2)]],texture2d<float> ground [[texture(3)]],
                texture2d<float> hillside [[texture(4)]],texture2d<float> woodland [[texture(5)]],
                texture2d<float> crowd [[texture(6)]],constant uint &role [[buffer(0)]],
                constant uint2 &chartInfo [[buffer(1)]],
                uint2 gid [[thread_position_in_grid]]) {
    float2 size=float2(output.get_width(),output.get_height());
    if(any(float2(gid)>=size))return;
    float2 uv=(float2(gid)+.5f)/size;
    float4 original=base.sample(atlas,uv,level(0.f));
    float3 color=original.rgb;
    float3 low=base.sample(atlas,uv,level(1.5f)).rgb;
    float3 sharp=color+clamp((color-low)*.46f,-.11f,.11f);
    float brightness=luminanceChina(low);
    // Return to the authored border on tiled surfaces. Neighboring assets
    // can have different crops, rotations and lighting.
    float2 border=min(1.f-uv,uv)*size;
    // Fade in source texels so adjoining 2x, 4x and 8x tiles get the
    // same transition. Protect the outer texel through the first mip.
    float2 sourceBorder=min(1.f-uv,uv)*float2(base.get_width(),base.get_height());
    float weight=role==1 || role==21 || role==22 || role==18 ?
        smoothstep(.5f,2.5f,min(sourceBorder.x,sourceBorder.y)):
        smoothstep(.5f,10.f,min(border.x,border.y));
    float3 hd=sharp;
    if(role==26 || role==27){
        // Reconstruct decals, panel lines and lamp variants from this
        // frame only. Metallic flake stays fixed in the panel's UV space.
        float2 d=1.f/float2(base.get_width(),base.get_height());
        float4 l=base.sample(atlas,uv-float2(d.x,0),level(0.f));
        float4 r=base.sample(atlas,uv+float2(d.x,0),level(0.f));
        float4 t=base.sample(atlas,uv-float2(0,d.y),level(0.f));
        float4 b=base.sample(atlas,uv+float2(0,d.y),level(0.f));
        float4 along=length(l-r)<length(t-b)?.5f*(l+r):.5f*(t+b);
        float3 panel=sharp+clamp((color-along.rgb)*.38f,-.045f,.045f);
        float light=smoothstep(.07f,.46f,brightness)*(1.f-smoothstep(.73f,.95f,brightness));
        float grain=roadNoise(float2(gid));
        panel+=light*grain*(role==27?.036f:.024f);
        float opacity=original.a;
        if(role==27){
            float4 sum=l+r+t+b;
            panel=mix(sum.rgb/max(sum.a,1.f),panel,smoothstep(.18f,.96f,opacity));
            opacity=smoothstep(.19f,.81f,opacity);
        }
        output.write(float4(mix(color,panel,weight),opacity),gid);
        return;
    }
    if(role==21 || role==22){
        // Reconstruct local detail from the original material at each UV.
        // Broad color and text survive. Add surface grain primarily in
        // already textured areas, never across a high-contrast sign edge.
        float2 d=1.f/float2(base.get_width(),base.get_height());
        float4 left=base.sample(atlas,uv-float2(d.x,0),level(0.f));
        float4 right=base.sample(atlas,uv+float2(d.x,0),level(0.f));
        float4 top=base.sample(atlas,uv-float2(0,d.y),level(0.f));
        float4 bottom=base.sample(atlas,uv+float2(0,d.y),level(0.f));
        float4 mean=.25f*(left+right+top+bottom);
        float contrast=max(length(left.rgb-right.rgb),length(top.rgb-bottom.rgb));
        float mask=smoothstep(.015f,.12f,contrast)*(1.f-smoothstep(.32f,.73f,contrast));
        float3 edge=clamp(.52f*(color-mean.rgb),-.064f,.064f);
        float green=smoothstep(.008f,.076f,low.g-max(low.r*.87f,low.b));
        float2 wall=float2(1,chartInfo.y),organic=float2(0,chartInfo.y);
        float3 grit=chinaTile(ground,wall,uv)-chinaTile(ground,wall,uv,3.4f);
        float3 leaves=chinaTile(ground,organic,uv)-chinaTile(ground,organic,uv,3.4f);
        float arid=smoothstep(.08f,.30f,low.r-low.b);
        float foliage=chartInfo.x==1 ? smoothstep(.50f,.84f,brightness) :
                       chartInfo.x==5 ? 1.f-arid : chartInfo.x==6 ? 0.f : green;
        float detail=luminanceChina(mix(grit,leaves,foliage));
        float3 enhanced=color+edge+mask*clamp(detail,-.16f,.16f)*(.25f+brightness*.52f);
        // Keep lettering within the local color range. Increase contrast
        // across strokes without ringing along a diagonal or on flat paint.
        float3 lightest=max(max(left.rgb,right.rgb),max(top.rgb,bottom.rgb));
        float3 darkest=min(min(left.rgb,right.rgb),min(top.rgb,bottom.rgb));
        float3 ink=clamp(color+.78f*(color-mean.rgb),min(color,darkest),max(color,lightest));
        float stroke=smoothstep(.22f,.63f,contrast)*smoothstep(.8f,1.f,mean.a);
        enhanced=mix(enhanced,ink,stroke);
        float opacity=original.a;
        if(role==22){
            // A keyed leaf or fence can have unrelated colors on opposite
            // sides. Extend only visible pigments into the mip footprint.
            float3 visible=left.rgb*left.a+right.rgb*right.a+top.rgb*top.a+bottom.rgb*bottom.a;
            float3 fringe=visible/max(4.f*mean.a,.0001f);
            float edgeCoverage=smoothstep(.08f,.35f,mean.a);
            enhanced=mix(fringe,enhanced,smoothstep(.15f,.94f,opacity));
            float outline=mix(opacity,mean.a,.12f*edgeCoverage);
            opacity=smoothstep(.14f,.82f,outline);
        }
        output.write(float4(mix(color,enhanced,weight),opacity),gid);
        return;
    }
    if(role==23 || role==25){
        // Reconstruct the penumbra and original modulate-2x headlight
        // intensity. The source's half-gray neutral must stay neutral.
        float2 stepUV=1.f/float2(base.get_width(),base.get_height());
        float4 blur=0.f;
        for(int i=-2;i<=2;++i)for(int j=-2;j<=2;++j){
            float w=float((3-abs(i))*(3-abs(j)))/81.f;
            blur+=base.sample(atlas,uv+stepUV*float2(i,j),level(0.f))*w;
        }
        if(role==23){
            float a=mix(blur.a,original.a,smoothstep(.18f,.8f,original.a)*.58f);
            float rim=min(min(uv.x,uv.y),min(1.f-uv.x,1.f-uv.y));
            output.write(float4(original.rgb,saturate(a*(1.01f+.035f*a))*smoothstep(0.f,.036f,rim)),gid);
        }else{
            float3 lamp=mix(original.rgb,blur.rgb,.77f);
            float strength=smoothstep(.56f,.88f,luminanceChina(lamp));
            float3 warm=float3(.010f,.001f,-.016f)*strength;
            output.write(float4(mix(color,lamp+warm,weight),original.a),gid);
        }
        return;
    }
    if(role==24){
        // The original tire marks are short triangles. Keep their endpoints
        // and depth and add a fine streak along the authored travel axis.
        float2 p=float2(uv.x,uv.y*.18f+.38f);
        float bands=chinaTile(ground,float2(0,0),p).r-chinaTile(ground,float2(0,0),p,3.f).r;
        float flecks=chinaTile(ground,float2(0,0),uv).r-chinaTile(ground,float2(0,0),uv,2.f).r;
        output.write(float4(color+weight*clamp(bands*.38f+flecks*.25f,-.065f,.065f),original.a),gid);
        return;
    }
    if(role==19){
        // Straight-alpha dust has a small number of opacity steps. Average
        // neighboring coverage in source space without darkening its rim.
        float2 t=.62f/float2(base.get_width(),base.get_height());
        float coverage=0.f;
        float3 pigment=0.f;
        for(int i=-1;i<=1;++i)for(int j=-1;j<=1;++j){
            float4 tap=base.sample(atlas,uv+t*float2(i,j),level(0.f));
            coverage+=tap.a;
            pigment+=tap.rgb*tap.a;
        }
        float3 grain=chinaTile(ground,float2(0,0),uv);
        float variation=luminanceChina(grain-chinaTile(ground,float2(0,0),uv,3.f));
        // Component-wise maxima turned a single bright texel into a white
        // halo. Weight straight-alpha pigment by its visible contribution.
        pigment=mix(original.rgb,pigment/max(coverage,.0001f),.55f);
        float a=mix(original.a,coverage/9.f,.38f);
        output.write(float4(pigment,saturate(a*(1.f+variation*.68f))),gid);
        return;
    }
    if(role>=11 && role<=17){
        // A real alpha silhouette replaces the old solid chroma key.
        float2 span=role==11 ? float2(.028f,.294f) :
                    role==12 ? float2(.296f,.690f) : float2(.695f,.990f);
        if(role>=14)span=role==14 ? float2(0.f,1.f) : role==15 ? float2(.41f,.701f) :
                         role==16 ? float2(.315f,.419f) : float2(.674f,.796f);
        float2 q=float2(mix(span.x,span.y,uv.x),uv.y);
        float4 pixel=role<=13 ? woodland.sample(atlas,q,level(0.f)) : crowd.sample(atlas,q,level(0.f));
        pixel.a=smoothstep(.18f,.68f,pixel.a);
        pixel.rgb*=role<=13 ? float3(.88f,.87f,.85f) : float3(.94f);
        output.write(pixel,gid);
        return;
    }
    if(role==1){
        float3 dirt=chinaTile(ground,float2(0,0),uv);
        float3 avg=chinaTile(ground,float2(0,0),uv,3.f);
        float clay=smoothstep(.045f,.24f,low.r-low.b)*smoothstep(-.04f,.07f,low.r-low.g);
        if(chartInfo.x==2)hd+=clay*(dirt-avg)*.85f;
        else {
            float2 tile=float2(0,chartInfo.y);
            float3 relief=chinaTile(ground,tile,uv)-chinaTile(ground,tile,uv,3.f);
            float vegetation=smoothstep(.005f,.09f,low.g-max(low.r*.90f,low.b));
            float soil=chartInfo.x==1?smoothstep(.42f,.8f,brightness):
                       chartInfo.x==5?clay:chartInfo.x==6?.7f:vegetation;
            hd+=clamp(luminanceChina(relief),-.15f,.15f)*soil*.78f;
        }
    }else if(role==2 || role==3 || role==4 || role==9){
        float2 quadrant=role==3 ? float2(1,0) : role==4 ? float2(1,1) : float2(0,1);
        float3 sampleRGB=role==2 ? chinaTile(building,quadrant,uv) : chinaTile(ground,quadrant,uv);
        float3 avg=role==2 ? chinaTile(building,quadrant,uv,3.7f) : chinaTile(ground,quadrant,uv,3.7f);
        float detail=luminanceChina(sampleRGB-avg);
        hd+=detail*mix(.22f,1.12f,saturate(brightness*1.8f));
        if(role==2 && original.a>.98f){
            float3 stone=low*(sampleRGB+.09f)/(avg+.09f);
            hd=mix(hd,stone,.45f*smoothstep(.22f,.6f,brightness));
        }
    }else if(role==5 || role==6){
        float3 tile=chinaTile(building,float2(0,0),uv);
        float relief=luminanceChina(tile)/.47f;
        hd=mix(sharp,low*relief,role==5 ? .8f : .49f);
    }else if(role==7 || role==8){
        float3 design=chinaTile(building,float2(1,role==7?1:0),uv);
        float light=clamp(.48f+brightness*1.65f,.48f,1.15f);
        // Only borrow broad illumination for the new arch. Blending the
        // original outlines would draw two doorways with different spans.
        float gateLight=clamp(.60f+luminanceChina(base.sample(atlas,uv,level(3.f)).rgb),.64f,1.10f);
        hd=role==7 ? design*gateLight : mix(sharp,design*light,.83f);
    }else if(role==10){
        float3 leaves=hillside.sample(atlas,uv,level(1.f)).rgb;
        float3 avg=hillside.sample(atlas,uv,level(5.f)).rgb;
        hd=low*clamp((leaves+.11f)/(avg+.11f),.52f,1.65f)+.38f*(color-low);
    }else if(role==20){
        float3 stones=chinaTile(building,float2(0,1),uv);
        float3 tint=base.sample(atlas,uv,level(3.f)).rgb;
        hd=mix(stones*(tint+.04f)/float3(.76f,.625f,.49f),sharp,.12f);
    }else if(role==18){
        // Retain the original wording on the player's machine.
        hd=color+clamp(.8f*(color-low),-.14f,.14f);
    }
    output.write(float4(mix(color,hd,weight),original.a),gid);
}

// Reconstruct at output resolution. Favor the diagonal whose endpoints
// agree, keeping the exact value at each source pixel center and a
// continuous boundary between cells. Work in premultiplied RGBA, including
// the alpha edge of a black glyph. Menu images are always opaque.
float uiDistance(float4 a,float4 b) {
    float4 d=abs(a-b);
    return max(d.a,dot(d.rgb,float3(.27f,.58f,.15f)));
}
float4 rallyInterface(texture2d<float> tex,float2 uv,bool overlay) {
    int2 size=int2(tex.get_width(),tex.get_height());
    float2 pos=clamp(uv*float2(size)-.5f,0.f,float2(size-1));
    int2 lo=int2(pos),hi=min(lo+1,size-1);
    float4 a=tex.read(uint2(lo)),b=tex.read(uint2(hi.x,lo.y));
    float4 c=tex.read(uint2(lo.x,hi.y)),d=tex.read(uint2(hi));
    if(!overlay){a.a=1.f;b.a=1.f;c.a=1.f;d.a=1.f;}
    float2 t=fract(pos);
    float ad=uiDistance(a,d),bc=uiDistance(b,c);
    // The horizontal and vertical weights are edge-local. Neighboring
    // cells agree at every point along their shared boundary.
    float2 edge=float2(mix(uiDistance(a,b),uiDistance(c,d),t.y),
                       mix(uiDistance(a,c),uiDistance(b,d),t.x));
    float2 gain=smoothstep(.055f,.36f,edge)*(overlay?.56f:.33f);
    t=mix(t,smoothstep(0.f,1.f,t),gain);
    float4 result=mix(mix(a,b,t.x),mix(c,d,t.x),t.y);
    float diagonal=smoothstep(.04f,.33f,abs(ad-bc));
    // The bilinear-to-triangle correction vanishes at all four boundaries.
    float weight=ad<bc ? min(t.x,t.y)-t.x*t.y : max(t.x+t.y-1.f,0.f)-t.x*t.y;
    result+=(a-b-c+d)*(weight*diagonal*.77f);
    if(overlay){
        float opacity=mix(result.a,smoothstep(.16f,.84f,result.a),.68f);
        result.rgb*=opacity/max(result.a,.0001f);
        result.a=opacity;
        result.rgb=clamp(result.rgb,0.f,opacity);
    }
    return result;
}
// The material sheet is divided into vinyl, carbon, steel and woven red cloth.
// Inset the sampling window so filtering cannot pick up the next quadrant.
float3 cabinMaterial(texture2d<float> sheet,float2 cell,float2 uv) {
    constexpr sampler detail(filter::linear,coord::normalized,address::clamp_to_edge);
    return sheet.sample(detail,.5f*cell+.008f+.484f*fract(uv),level(0.f)).rgb;
}
fragment float4 rallyMenuFragment(FramebufferOut v [[stage_in]],texture2d<float> tex [[texture(0)]],
                                  texture2d<float> sheet [[texture(1)]]) {
    float x=abs(v.uv.x-.5f)-.5f;
    if(x<=0.f)return rallyInterface(tex,v.uv,false);
    float2 uv=float2(x*1.33333f,v.uv.y);
    float3 carbon=cabinMaterial(sheet,float2(1,0),uv*1.55f);
    float3 belt=cabinMaterial(sheet,float2(1,1),float2(uv.x,uv.y+uv.x*.38f)*1.9f);
    float d=abs(uv.y+uv.x*.38f-.795f);
    float3 panel=mix(.47f*carbon,belt*.78f,1.f-smoothstep(.034f,.036f,d));
    panel+=.44f*(1.f-smoothstep(.001f,.0025f,abs(d-.044f)));
    panel*=.47f+.53f*smoothstep(0.f,.04f,x);
    panel+=float3(.96f,.32f,.09f)*(1.f-smoothstep(.001f,.002f,abs(x-.005f)));
    return float4(panel,1.f);
}

// Seven straight strokes in instrument coordinates. These are fixed scale
// markings only. RPM, speed, units and gear are always supplied by the game.
float dialGlyph(float2 p,int digit,float aa) {
    const ushort segments[11]={63,6,91,79,102,109,125,7,127,111,63};
    int mask=segments[clamp(digit,0,10)];
    float2 q=abs(p);
    float h=max(q.x-1.55f,0.f);
    float upper=abs(p.y+3.f),lower=abs(p.y-3.f);
    float dx=abs(q.x-1.8f),dy=max(abs(q.y-1.5f)-1.15f,0.f);
    int side=p.x>0.f?(p.y<0.f?2:4):(p.y<0.f?32:16);
    float distanceToStroke=(mask&side)?length(float2(dx,dy)):12.f;
    float bar=min((mask&1)?upper:12.f,(mask&8)?lower:12.f);
    if(mask&64)bar=min(bar,q.y);
    distanceToStroke=min(distanceToStroke,length(float2(h,bar)));
    return 1.f-smoothstep(.5f-aa,.5f+aa,distanceToStroke);
}
float4 rallyInstrument(float4 source,float2 point,texture2d<float> sheet,float aa) {
    // Original LFB rows are vertically expanded from 400 to 480.
    float2 q=(point-float2(544.f,406.f))/float2(1.f,1.2f);
    float r=length(q);
    if(point.x>=527.f && point.y>=418.f){
        // Metal lip outside the digital figures and unit labels.
        float2 u=abs(point-float2(576,437))-float2(43,12);
        float rim=abs(length(max(u,0.f))+min(max(u.x,u.y),0.f)-4.f);
        float3 steel=cabinMaterial(sheet,float2(0,1),point/123.f);
        source.rgb=mix(source.rgb,.6f*steel*source.a,1.f-smoothstep(.45f,.45f+aa,rim));
        return source;
    }
    if(r<49.f || r>70.f || q.y>47.f)return source;
    float a=atan2(q.x,-q.y);
    if(a< -2.37f || a>1.75f)return source;
    const float pitch=.392699082f;
    float index=a/pitch+6.f;
    float marks=abs(index*4.f-round(index*4.f))*pitch*r*.25f;
    bool major=abs(index-round(index))<.12f;
    float3 steel=cabinMaterial(sheet,float2(0,1),point/160.f);
    float3 face=mix(float3(.56f)+steel*.32f,float3(.94f,.16f,.035f),smoothstep(7.45f,7.5f,index));
    face*=.97f-.16f*q.x/r;
    float band=smoothstep(53.f-aa,53.f+aa,r)*(1.f-smoothstep(66.3f-aa,66.3f+aa,r));
    float3 dial=mix(float3(.052f,.063f,.073f),face,band);
    float tick=(1.f-smoothstep(.34f-aa,.34f+aa,marks))*(1.f-smoothstep(major?56.5f:54.7f,major?57.f:55.2f,r));
    dial=mix(dial,float3(.034f),tick);
    int label=clamp(int(round(.5f*index))*2,0,10);
    float theta=(label-6)*pitch;
    float2 glyph=q-61.3f*float2(sin(theta),-cos(theta));
    float ink=label==10 ? max(dialGlyph(glyph+float2(3.5f,0),1,aa),dialGlyph(glyph-float2(1.7f,0),0,aa)):
                         dialGlyph(glyph,label,aa);
    dial=mix(dial,float3(.025f),ink);
    // Retain the live silhouette, including the transparent center and
    // any part of the blue moving hand that crosses the inner tick ring.
    float needle=smoothstep(.055f,.21f,source.b-max(source.r,source.g));
    source.rgb=mix(dial*source.a,source.rgb,needle);
    return source;
}
fragment float4 rallyOverlayFragment(FramebufferOut v [[stage_in]],texture2d<float> tex [[texture(0)]],
                                     texture2d<float> sheet [[texture(1)]],constant float4 &layout [[buffer(0)]]) {
    float2 p=layout.xy+v.uv*float2(tex.get_width(),tex.get_height());
    float aa=clamp(.55f*fwidth(p.x),.07f,.6f);
    float4 color=rallyInterface(tex,v.uv,true);
    if(layout.z>0.f && p.x>472.f && p.y>320.f)return rallyInstrument(color,p,sheet,aa);
    if(layout.w>0.f && p.y>245.f && color.a>.995f){
        float hi=max(max(color.r,color.g),color.b),lo=min(min(color.r,color.g),color.b);
        float trim=smoothstep(.026f,.095f,lo)*(1.f-smoothstep(.28f,.46f,hi))*(1.f-smoothstep(.05f,.12f,hi-lo));
        float carbon=smoothstep(74.f,106.f,abs(p.x-320.f));
        float3 grain=mix(cabinMaterial(sheet,float2(0,0),p/158.f),cabinMaterial(sheet,float2(1,0),p/189.f),carbon);
        float relief=clamp(dot(grain,float3(.3f,.6f,.1f))-.15f,-.11f,.11f);
        color.rgb=clamp(color.rgb+trim*relief*.62f,0.f,color.a);
    }
    return color;
}

float edgeLuma(float3 rgb){return dot(rgb,float3(.25f,.62f,.13f));}
// Spatial edge antialiasing after the rear view, before the HUD. No motion
// history or additional world draws. Sample along a local contour, confine
// the blend to the local range, and leave low-contrast gravel alone.
fragment float4 rallyResolve(FramebufferOut v [[stage_in]],texture2d<float> tex [[texture(0)]],
                             constant float2 &options [[buffer(0)]]) {
    float night=options.x;
    constexpr sampler aa(filter::linear,coord::normalized,address::clamp_to_edge);
    float2 stepUV=1.f/float2(tex.get_width(),tex.get_height());
    float2 p=v.uv;
    float3 center=tex.sample(aa,p,level(0.f)).rgb;
    // The longest AA tap reaches 2.5 pixels. Never sample across players.
    if(options.y>0.f && abs(v.position.y-options.y)<3.f)return float4(center,1.f);
    float3 nw=tex.sample(aa,p-stepUV,level(0.f)).rgb;
    float3 se=tex.sample(aa,p+stepUV,level(0.f)).rgb;
    float3 ne=tex.sample(aa,p+float2(stepUV.x,-stepUV.y),level(0.f)).rgb;
    float3 sw=tex.sample(aa,p+float2(-stepUV.x,stepUV.y),level(0.f)).rgb;
    float4 lum=float4(edgeLuma(nw),edgeLuma(ne),edgeLuma(sw),edgeLuma(se));
    float mean=edgeLuma(center);
    float low=min(mean,min(min(lum.x,lum.y),min(lum.z,lum.w)));
    float high=max(mean,max(max(lum.x,lum.y),max(lum.z,lum.w)));
    float3 rgb=center;
    float range=high-low;
    if(range>max(.065f,.16f*high)){
        float2 tangent=float2(lum.z+lum.w-lum.x-lum.y,lum.x+lum.z-lum.y-lum.w);
        tangent=clamp(tangent/(min(abs(tangent.x),abs(tangent.y))+.09f),-5.f,5.f)*stepUV;
        float3 nearPair=.5f*(tex.sample(aa,p-tangent*.167f,level(0.f)).rgb+
                              tex.sample(aa,p+tangent*.167f,level(0.f)).rgb);
        float3 farPair=.5f*nearPair+.25f*(tex.sample(aa,p-tangent*.5f,level(0.f)).rgb+
                                           tex.sample(aa,p+tangent*.5f,level(0.f)).rgb);
        float luma=edgeLuma(farPair);
        float3 smooth=(luma<low || luma>high)?nearPair:farPair;
        rgb=mix(center,smooth,.86f*smoothstep(.065f,.24f,range));
    }
    if(night>0.f){
        // A short halo around bright night lights, restricted to dark
        // neighbors. Never apply gain to the HUD or to the fog fill.
        float3 bright=max(max(nw,se),max(ne,sw));
        float amount=smoothstep(.72f,.98f,high)*(1.f-smoothstep(.20f,.69f,mean));
        rgb+=bright*(.047f*night*amount);
    }
    return float4(rgb,1.f);
}
