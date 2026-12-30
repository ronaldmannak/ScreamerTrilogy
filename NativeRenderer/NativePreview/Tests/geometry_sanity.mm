// Headless checks of the real renderer projection; no NSApplication or windows.
#ifndef PREVIEW_SOURCE_FILE
#error Compile with PREVIEW_SOURCE_FILE pointing to the worktree source.
#endif
#define main NativePreviewApplicationMain
#include PREVIEW_SOURCE_FILE
#undef main
#include <cassert>
#include <cstdio>

static double screenX(float4x4 p,float4 v,double width) {
    auto q=p*v;return (q.x/q.w+1)*width*.5;
}
static double screenY(float4x4 p,float4 v,double height) {
    auto q=p*v;return (1-q.y/q.w)*height*.5;
}
// viewW/viewH here mean physical layer/display frame points, NOT NSView.bounds.
static double presentedPointAspect(double renderAspect,double drawableW,double drawableH,double viewW,double viewH) {
    double drawableAspect=drawableW/drawableH;
    double quadX=std::min(1.0,renderAspect/drawableAspect);
    double quadY=std::min(1.0,drawableAspect/renderAspect);
    return viewW*quadX/(viewH*quadY);
}
static void near(double a,double b,double epsilon=1e-3) {assert(std::isfinite(a)&&std::fabs(a-b)<epsilon);}
static void checkRallyPresentation() {
    for(bool enabled:{false,true})for(bool original:{false,true})for(bool rally:{false,true}){
        const bool opted=enabled && !original && rally;
        auto menu=rallyPresentation(enabled,original,rally,false,false,1280,720);
        assert(menu.interface==opted && !menu.antialias);
        auto race=rallyPresentation(enabled,original,rally,true,false,3840,2160);
        assert(race.interface==opted && race.antialias==opted);
        auto diagnostic=rallyPresentation(enabled,original,rally,true,true,1024,576);
        assert(!diagnostic.interface && diagnostic.antialias==opted);
    }
    assert(rallyPresentation(true,false,true,true,false,4096,4096).antialias);
    auto huge=rallyPresentation(true,false,true,true,false,7680,4320);
    assert(huge.interface && !huge.antialias);
    assert(!rallyPresentation(true,false,true,true,false,SIZE_MAX,2).antialias);
    assert(!rallyPresentation(true,false,true,true,false,1920,0).antialias);
}

static void checkRallyTread() {
    Pose bind{};
    bind.parts[0].wheel=true;
    bind.parts[2].wheel=true;
    NSArray *parts=@[@"flx",@"rli",@"blx",@"fli",@"fri",@"frx"];
    assert(pairedWheelFace(parts,3,bind)==0);
    assert(pairedWheelFace(parts,1,bind)==2);
    assert(pairedWheelFace(parts,4,bind)==-1);
    assert(pairedWheelFace(parts,0,bind)==-1);
    assert(pairedWheelFace(nil,-1,bind)==-1);
    for(float steer:{.32f,0.f,-.44f})for(float spin:{-2.f,.1f,0.f,1.4f}){
        float4x4 tire=simd_matrix4x4(simd_quaternion(steer,(float3){0,1,0}));
        float4x4 face=tire*simd_matrix4x4(simd_quaternion(spin,(float3){1,0,0}));
        face.columns[3].x=42;
        auto phase=treadPhase(tire,face);
        near(phase.x,cosf(spin));near(phase.y,sinf(spin));
    }
}

static void checkChinaMaterials() {
    NSMutableDictionary *sky=[@{@"track_id":@2,@"source":@"original-owned-Rally-DAT-BCK-low16"} mutableCopy];
    NSMutableDictionary *scene=[@{@"title":@"Screamer Rally: captured original track",@"sky":sky} mutableCopy];
    assert(!hdTracksRequested && rallyTrack(scene)==-1);
    hdTracksRequested=true;
    assert(rallyTrack(scene)==2);
    for(int index=0;index<7;++index){
        sky[@"track_id"]=@(index);
        assert(rallyTrack(scene)==index);
    }
    for(id invalid in @[@-1,@7,@1.5,@YES,@"2",NSNull.null]){
        sky[@"track_id"]=invalid;
        assert(rallyTrack(scene)==-1);
    }
    Batch ground{0,3,0,0};
    assert(rallyWorldRole(2,@"unknown",ground)==ChinaRole::None);
    assert(rallyWorldRole(3,@"unknown",ground)==ChinaRole::Surface);
    ground.groundDetail=true;
    assert(rallyWorldRole(3,nil,ground)==ChinaRole::Road);
    ground.alphaTest=.5f;
    assert(rallyWorldRole(6,nil,ground)==ChinaRole::Cutout);
    ground.instance=0;
    assert(rallyWorldRole(0,nil,ground)==ChinaRole::None);
    assert(rallyEffectRole(@"smoke",BlendMode::Alpha)==ChinaRole::Dust);
    assert(rallyEffectRole(@"mark",BlendMode::Opaque)==ChinaRole::Rubber);
    assert(rallyEffectRole(@"shadow",BlendMode::Alpha)==ChinaRole::Shadow);
    assert(rallyEffectRole(nil,BlendMode::Modulate2x)==ChinaRole::Beam);
    assert(rallyEffectRole(@"prop",BlendMode::Alpha)==ChinaRole::None);
    assert(!validRallyExtent(256,257) && validRallyExtent(64,140));
    assert(detailCost(4,8,2)==4*(128+32+8+2+1));
    sky[@"track_id"]=@2;
    scene[@"title"]=@"Screamer 2";
    assert(rallyTrack(scene)==-1);
    scene[@"title"]=@"Screamer Rally: captured original track";
    sky[@"source"]=@"unrecognized";
    assert(rallyTrack(scene)==-1);
    scene[@"sky"]=NSNull.null;
    assert(rallyTrack(scene)==-1);
    hdTracksRequested=false;
    assert(chinaRole(nil)==ChinaRole::None);
    assert(chinaRole(@"short")==ChinaRole::None);
    assert(chinaRole(@"0000000000000000000000000000000000000000000000000000000000000000")==ChinaRole::None);
    assert(chinaRole(@"dd9bafe6c6cb0c517137504251a0c11bbaf9fd58277ee6f90c5b6ceebed70d19")==ChinaRole::Road);
}

static void checkS1Palette() {
    // Distinct RGB666 entries, asymmetrical channels and a non-linear SMG.
    std::vector<uint8_t> input(S1Palette::tableBytes);
    for(unsigned i=0;i<256;++i){
        input[3*i]=i>>6;
        input[3*i+1]=i&63;
        input[3*i+2]=(i*17)&63;
        for(unsigned row=0;row<64;++row)
            input[768+256*row+i]=uint8_t(i^(row*19));
    }
    auto table=std::make_unique<S1Palette::Table>();
    S1Palette::build(*table,input.data(),input.size());
    for(unsigned i=0;i<256;++i){
        unsigned key=0;
        for(int c=0;c<3;++c){
            int value=(input[i*3+c]*259+33)>>6;
            key=key*64+unsigned(value*63.f/255.f+.5f);
        }
        assert(table->nearest[key]==i);
        for(unsigned row=0;row<64;++row){
            const auto *pixel=table->rgba[256*row+table->nearest[key]];
            for(int c=0;c<3;++c)
                assert(pixel[c]==(259*input[3*uint8_t(i^(row*19))+c]+33)/64);
            assert(pixel[3]==255);
        }
    }
    auto rejected=[](auto validate){
        try{validate();}catch(const std::runtime_error &){return true;}
        return false;
    };
    assert(rejected([&]{S1Palette::build(*table,input.data(),input.size()-1);}));
    input[0]=64;
    assert(rejected([&]{S1Palette::build(*table,input.data(),input.size());}));
    uint8_t rows[]={0,32,48,63};
    S1Palette::validateRows(rows,4,2,2);
    assert(rejected([&]{S1Palette::validateRows(rows,3,2,2);}));
    rows[3]=64;
    assert(rejected([&]{S1Palette::validateRows(rows,4,2,2);}));
}

// Durations in ms from the 1280x720 race captures. Each entry is one
// actual menu change. Day/Fog share the loaded textures (no wait).
static void checkWeatherChanges() {
    using P=Conditions::Preset;
    constexpr auto D=P::Day,N=P::Night,F=P::Fog;
    struct Switch { P preset; int ms; };
    auto replay=[](std::initializer_list<Switch> changes){
        State s{};
        s.liveEpoch=@"session";s.loadedAssetsEpoch=@"track";
        LiveFrame source;
        source.epoch="session";source.assetsEpoch="track";source.mode="race";
        source.worldScene="day";source.carsScene="cars";source.skyPath=@"day.png";
        source.hasSky=source.skyEnabled=true;
        source.night.available=source.night.hasSky=source.night.skyEnabled=true;
        source.night.worldScene="night";source.night.carsScene="night-cars";source.night.skyPath=@"night.png";
        source.fog.available=true;source.fog.worldScene="day";source.fog.carsScene="cars";
        s.loadedWorldScene=@"day";s.loadedCarsScene=@"cars";
        double now=1;
        for(auto change:changes){
            auto prior=s.displayedConditions.target;
            s.conditionsTransition.select(change.preset,now);
            for(int ms=0;ms<change.ms;ms+=16){
                source.seq++;source.pose.t=now+ms*.001;
                auto frame=weatherFrame(source,change.preset);
                assert(selectLoadedWeather(s,source,frame,source.pose.t));
                assert(frame.seq==source.seq&&frame.pose.t==source.pose.t);
                assert(s.displayedConditions.target==prior);
                assert(s.nightActive==(prior==P::Night)&&s.fogActive==(prior==P::Fog));
                assert(frame.skyEnabled==(prior!=P::Fog));
                if(frame.skyEnabled)assert([frame.skyPath isEqual:prior==P::Night?@"night.png":@"day.png"]);
                assert(matchesLiveAssets(s,frame));
            }
            auto ready=weatherFrame(source,change.preset);
            if(change.ms){
                s.loadedWorldScene=@(ready.worldScene.c_str());
                s.loadedCarsScene=@(ready.carsScene.c_str());
            }
            assert(selectLoadedWeather(s,source,ready,now+change.ms*.001));
            assert(s.displayedConditions.target==change.preset&&matchesLiveAssets(s,ready));
            now+=15;
        }
        // A different track, even with the same file paths, must never
        // borrow an old bank. Nor can a new session or non-racing view.
        s.conditionsTransition.setImmediate(s.displayedConditions.target==P::Night?P::Day:P::Night);
        auto rejected=[&]{
            auto frame=weatherFrame(source,s.conditionsTransition.target);
            return !selectLoadedWeather(s,source,frame,now);
        };
        source.assetsEpoch="other";assert(rejected());source.assetsEpoch="track";
        source.epoch="new";assert(rejected());source.epoch="session";
        source.mode="framebuffer";assert(rejected());source.mode="race";
        s.loadedCarsScene=@"wrong";assert(rejected());
    };
    // Screamer / Palm Town
    replay({{N,250},{D,217},{N,266},{D,269},{N,283}});
    // Screamer 2 / England
    replay({{N,166},{F,286},{D,0},{F,0},{N,200},{D,302},{N,184},
            {F,417},{D,0},{F,0},{N,199},{D,681},{N,302},{F,369},
            {D,0},{F,0},{N,234}});
    // Screamer 2 / Egypt
    replay({{N,501},{F,433},{D,0},{F,0}});
    // Rally / Canada
    replay({{N,317},{F,285},{D,0},{F,0},{N,366},{D,435},{N,469},
            {F,318},{D,0},{F,0},{N,418},{D,736},{N,730},{F,387},
            {D,0},{F,0},{N,367},{D,365},{N,849},{F,336},{D,0},
            {F,0},{N,632}});
    // Rally / China (short)
    replay({{N,685},{F,483},{D,0},{F,0}});
    // Rally / China
    replay({{N,833},{F,551},{D,0}});
}

static void checkS2CameraGaps(NSDictionary *camera) {
    NSMutableDictionary *message=[@{@"schema":@"screamer-live/v1",@"epoch":@"session",@"seq":@1,
        @"timestamp_monotonic":@1,@"mode":@"race",@"status":@"race",@"profile":@"screamer2-3dfx-v1",
        @"running":@YES,@"scene_epoch":@"race1",@"assets":@{@"epoch":@"race1"},
        @"framebuffer":@{@"width":@640,@"height":@480,@"stride":@2560},
        @"instances":@[],@"camera_mode":@3,@"camera":camera,@"error":NSNull.null,
        @"hud":@{@"complete":@YES,@"rects":@[@{@"x":@0,@"y":@0,@"width":@8,@"height":@8}]}} mutableCopy];
    auto sample=[&]{return liveFrameFromJSON(message,@"/tmp").raceSample;};
    auto shown=sample();
    assert(!shown.canHold(sample(),.149,.01));
    assert(shown.canHold(sample(),.150,.09)); // timeout still pending
    assert(!shown.canHold(sample(),.160,.150)); // stalled publisher
    message[@"mode"]=@"framebuffer";
    message[@"status"]=@"paused";
    assert(!shown.canHold(sample(),.160,.01)); // no confirmed wait miss
    message[@"camera_wait_missed"]=@YES;
    // The three bursts from the 5K camera-switch run. A heartbeat must
    // neither advance the sample nor keep extending a pause.
    for (double ms : {160.09,177.05,191.60,210.69,158.37,175.55,190.55,209.37,226.37,240.21,162.30})
        assert(shown.canHold(sample(),ms/1000.,.02));
    assert(!shown.canHold(sample(),.250,0));
    for (NSDictionary *change in @[@{@"epoch":@"another"},@{@"scene_epoch":@"race2"},
            @{@"status":@"menu"},@{@"camera_mode":@4},@{@"timestamp_monotonic":@2},
            @{@"running":@NO},@{@"profile":@"rally"},@{@"error":@"stopped"},
            @{@"camera":NSNull.null},@{@"asset_error":@"invalid"}]) {
        NSString *key=change.allKeys.firstObject;
        id previous=message[key];
        message[key]=change[key];
        assert(!shown.canHold(sample(),.160,.01));
        message[key]=previous;
    }
}

static void checkRallyCameraGaps(NSDictionary *camera) {
    NSMutableDictionary *message=[@{@"schema":@"screamer-live/v1",@"epoch":@"session",@"seq":@1,
        @"timestamp_monotonic":@1,@"mode":@"race",@"status":@"race",@"profile":@"screamerrally-3dfx-v1",
        @"running":@YES,@"scene_epoch":@"race1",@"assets":@{@"epoch":@"race1"},
        @"framebuffer":@{@"width":@640,@"height":@480,@"stride":@2560},
        @"instances":@[],@"camera_mode":@2,@"camera":camera,@"race_flags":@1,
        @"is_split_screen":@NO,@"is_attract":@NO,
        @"hud":@{@"complete":@YES,@"rects":@[@{@"x":@0,@"y":@0,@"width":@8,@"height":@8}]}} mutableCopy];
    auto sample=[&]{return liveFrameFromJSON(message,@"/tmp").raceSample;};
    const auto shown=sample();
    // Measured callback ages in ms, grouped by interruption. A negative
    // value indicates the bridge had also reported the missed wait.
    auto replay=[&](std::initializer_list<double> ages){
        message[@"mode"]=@"race";message[@"status"]=@"race";
        for(double ms:ages){
            if(ms<0){
                message[@"mode"]=@"framebuffer";message[@"status"]=@"paused";
                message[@"camera_wait_missed"]=@YES;
            }
            assert(shown.canHold(sample(),std::abs(ms)*.001,.08));
        }
        assert(!shown.canHold(sample(),.250,.02));
    };
    // Canada, including the four ticks when the HUD lagged behind the
    // recovered camera by one poll. The old and new poses were 176.6 ms apart.
    replay({161.893,176.754});
    message[@"timestamp_monotonic"]=@1.1766;
    message[@"mode"]=@"framebuffer";
    message[@"display_wait_missed"]=@YES;
    assert(!shown.canHold(sample(),.016491,.01,false));
    for(double ms:{16.491,33.163,49.272,66.515})
        assert(shown.canHold(sample(),ms*.001,.01,true));
    assert(!shown.canHold(sample(),.075,.01,true));
    message[@"mode"]=@"race";message[@"display_wait_missed"]=@NO;
    assert(!shown.canHold(sample(),.016,.01,true)); // new complete pose resumes drawing
    message[@"timestamp_monotonic"]=@1;
    replay({158.182});
    replay({162.791,177.679,-193.325});
    // China
    replay({153.075,167.783,186.589});
    replay({158.828,174.042,191.320});
    replay({153.981,171.047,186.930,204.015,219.979,-237.102});
    replay({158.242});
    assert(!shown.canHold(sample(),.140,.02));
    assert(!shown.canHold(sample(),.160,.150));
    for(NSDictionary *change in @[@{@"epoch":@"other"},@{@"scene_epoch":@"race2"},
            @{@"camera_mode":@3},@{@"is_split_screen":@YES},@{@"is_attract":@YES},
            @{@"race_flags":@65},@{@"race_flags":@129},@{@"status":@"menu"},
            @{@"running":@NO},@{@"profile":@"screamer2-3dfx-v1"},@{@"error":@"stopped"},
            @{@"camera":NSNull.null},@{@"asset_error":@"invalid"},@{@"hud":@{}}]){
        NSString *key=change.allKeys.firstObject;
        id previous=message[key];
        message[key]=change[key];
        assert(!shown.canHold(sample(),.160,.01,true));
        message[key]=previous;
    }
    message[@"mode"]=@"framebuffer";message[@"status"]=@"paused";
    message[@"camera_wait_missed"]=@NO;
    assert(!shown.canHold(sample(),.160,.01,true));
}

static void checkFeedGaps(NSDictionary *camera) {
    NSMutableDictionary *j=[@{@"schema":@"screamer-live/v1",@"epoch":@"run",@"seq":@1,
        @"sample_monotonic_ns":@1000000000,@"published_monotonic_ns":@1010000000,
        @"mode":@"race",@"status":@"race",@"running":@YES,@"is_attract":@NO,
        @"scene_epoch":@"track1",@"assets":@{@"epoch":@"track1"},@"camera":camera,
        @"camera_mode":@6,@"race_flags":@1,@"is_split_screen":@NO,
        @"profile":@"screamerrally-3dfx-v1",@"instances":@[],
        @"framebuffer":@{@"width":@640,@"height":@480,@"stride":@2560},
        @"hud":@{@"complete":@YES,@"rects":@[@{@"x":@0,@"y":@0,@"width":@8,@"height":@8}]}} mutableCopy];
    auto sample=[&]{return liveFrameFromJSON(j,@"/tmp").raceSample;};
    const auto rally=sample();
    RaceFeedGap gap;
    // China: the bridge stopped publishing, then published several old poses
    // before the first fresh one. A normal heartbeat must not start this hold.
    assert(!gap.hold(rally,rally,1.15,1.16));
    assert(gap.hold(rally,rally,1.0136,1.1544));
    assert(gap.hold(rally,rally,1.0136,1.4544));
    j[@"status"]=@"paused";j[@"mode"]=@"framebuffer";j[@"race_pose_expired"]=@YES;
    [j removeObjectForKey:@"assets"];[j removeObjectForKey:@"hud"];
    j[@"sample_monotonic_ns"]=@1050900000;
    j[@"published_monotonic_ns"]=@1422000000;
    auto expired=sample();
    assert(!rally.canHold(expired,.2,.02)); // no synchronized camera miss
    for(auto [age,lag]:std::initializer_list<std::pair<double,double>>{
            {.5535,.1824},{.7036,.0422},{.8535,.0558},{1.0035,.1333},
            {1.1536,.1347},{1.3035,.1418},{1.4535,.069},{1.6035,.0615},{1.6369,.0197}}){
        double now=expired.captured+age;
        assert(gap.hold(rally,expired,now-lag,now));
    }
    assert(!gap.hold(rally,expired,2.99,3.)); // no deadline extension
    for(NSDictionary *change in @[@{@"status":@"menu"},@{@"race_pose_expired":@NO},
            @{@"is_split_screen":@YES},@{@"race_flags":@129},@{@"camera_mode":@3},
            @{@"scene_epoch":@"track2"},@{@"epoch":@"restart"},@{@"running":@NO},
            @{@"error":@"bad read"},@{@"asset_error":@"bad assets"}]){
        NSString *key=change.allKeys.firstObject;
        id old=j[key];j[key]=change[key];
        assert(!gap.hold(rally,sample(),2.71,2.80));
        j[key]=old;
    }
    assert(!RaceFeedGap{}.hold(rally,rally,1.01,1.51)); // publisher disappeared
    gap={};
    assert(gap.hold(rally,rally,1.01,1.16));
    for(int i=17;i<=40;i++)assert(gap.hold(rally,rally,1.+i*.01,1.+i*.01));
    assert(!gap.hold(rally,rally,1.43,1.43)); // regular publications resumed

    j[@"profile"]=@"screamer1-original";j[@"original_hud_mode"]=@2;
    j[@"sky"]=@{@"kind":@"s1",@"center_y":@260,@"view_last_y":@400,@"ground_rgb":@[@0,@0,@0],@"flat_rgb":@[@0,@0,@0]};
    j[@"status"]=@"race";j[@"mode"]=@"race";j[@"assets"]=@{@"epoch":@"track1"};
    j[@"hud"]=@{@"complete":@YES,@"rects":@[@{@"x":@0,@"y":@0,@"width":@8,@"height":@8}]};
    j[@"sample_monotonic_ns"]=@1000000000;
    j[@"published_monotonic_ns"]=@1010000000;
    const auto palm=sample();
    assert(!rally.matches(palm));
    // Palm Town digital and cockpit views, including a late exact HUD.
    for(double lag:{.1534,.1489,.0791,.0844,.142,.1073,.157,.1523,.0835}){
        gap={};
        assert(gap.hold(palm,palm,1.16-lag,1.16));
    }
    j[@"mode"]=@"framebuffer";[j removeObjectForKey:@"hud"];[j removeObjectForKey:@"assets"];
    j[@"published_monotonic_ns"]=@1400000000;
    assert(gap.hold(palm,sample(),1.4,1.42));
    j[@"original_hud_mode"]=@1;
    assert(!gap.hold(palm,sample(),1.4,1.43));
    j[@"original_hud_mode"]=@2;j[@"assets"]=@{@"epoch":@"track1"};
    j[@"sample_monotonic_ns"]=@1450000000;
    j[@"published_monotonic_ns"]=@1460000000;
    assert(!RaceFeedGap{}.hold(palm,sample(),1.46,1.48));
    assert(gap.hold(palm,sample(),1.46,1.48));
    j[@"mode"]=@"race";j[@"hud"]=@{@"complete":@YES,@"rects":@[@{@"x":@0,@"y":@0,@"width":@8,@"height":@8}]};
    assert(!gap.hold(palm,sample(),1.49,1.5));

    j[@"profile"]=@"screamer2-3dfx-v1";
    j[@"sample_monotonic_ns"]=@1000000000;
    j[@"published_monotonic_ns"]=@1010000000;
    [j removeObjectForKey:@"sky"];
    [j removeObjectForKey:@"original_hud_mode"];
    const auto england=sample();
    gap={};
    assert(gap.hold(england,england,1.01,1.16));
    j[@"status"]=@"paused";j[@"mode"]=@"framebuffer";
    j[@"published_monotonic_ns"]=@1290000000;
    j[@"race_pose_expired"]=@YES;
    [j removeObjectForKey:@"assets"];[j removeObjectForKey:@"hud"];
    assert(gap.hold(england,sample(),1.29,1.31));
    assert(!gap.hold(england,sample(),1.28,1.33)); // publication went backwards
    // A synchronized S2 camera can recover one poll ahead of its display.
    j[@"status"]=@"race";[j removeObjectForKey:@"race_pose_expired"];
    j[@"sample_monotonic_ns"]=@1320000000;
    j[@"published_monotonic_ns"]=@1330000000;
    assert(!gap.hold(england,sample(),1.33,1.34)); // no confirmation
    j[@"display_wait_missed"]=@YES;
    const auto pending=sample();
    assert(!RaceFeedGap{}.hold(england,pending,1.33,1.34));
    assert(!RaceFeedGap{}.hold(england,pending,1.33,1.50)); // aging cannot initiate a hold
    assert(!england.canHold(pending,.02,.01,true)); // ordinary S2 timeout stays bounded
    assert(gap.hold(england,pending,1.33,1.34));
    j[@"camera_mode"]=@3;
    assert(!gap.hold(england,sample(),1.33,1.35));
    j[@"camera_mode"]=@6;
    for(id flags in @[@0x41,@0x81,NSNull.null]){
        j[@"race_flags"]=flags;
        assert(!gap.hold(england,sample(),1.33,1.35));
    }
    j[@"race_flags"]=@1;[j removeObjectForKey:@"display_wait_missed"];
    j[@"mode"]=@"race";j[@"assets"]=@{@"epoch":@"track1"};
    j[@"hud"]=@{@"complete":@YES,@"rects":@[@{@"x":@0,@"y":@0,@"width":@8,@"height":@8}]};
    assert(england.matches(sample())&&!gap.hold(england,sample(),1.35,1.36));
}

static void checkLiveReader() {
    NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSData *previous=nil;
    for(int seq:{1,2}){
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"seq":@(seq)} options:0 error:nil];
        assert([data writeToFile:path atomically:YES]);
        assert([jsonFile(path,&previous)[@"seq"] intValue]==seq);
        assert(!jsonFile(path,&previous));
    }
    assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
}

static void checkRallyPanes() {
    Vertex v[6]={};
    v[1].x=v[4].x=1;v[2].y=v[5].y=1;
    uint32_t indices[]={0,1,2,4,3,5};
    std::vector<float> normals(18,0);
    normals[11]=normals[14]=normals[17]=1;
    Batch pane={0,3,2,0}, reflection={3,3,3,0};
    pane.partSlot=reflection.partSlot=1;
    pane.instance=reflection.instance=2;
    pane.blend=true;pane.blendMode=BlendMode::Alpha;
    reflection.s1Reflection=true;reflection.reflectionTextures={3,4};
    std::vector<Batch> batches={pane,reflection};
    assert(!prepareRallyGlass(batches,0,v,indices,normals,{}));
    assert(!prepareRallyGlass(batches,0,v,indices,normals,{2,3}));
    batches[1].instance=3;
    assert(!prepareRallyGlass(batches,0,v,indices,normals,{2,3,4}));
    batches[1].instance=2;
    v[3].z=1;
    assert(!prepareRallyGlass(batches,0,v,indices,normals,{2,3,4}));
    assert(!batches[1].combinedGlass&&batches[0].blend&&normals[2]==0);
    v[3].z=0;
    assert(prepareRallyGlass(batches,0,v,indices,normals,{2,3,4})==1);
    assert(batches[1].combinedGlass&&batches[0].glassEnvironment==1);
    assert(!batches[0].blend&&normals[2]==1&&normals[5]==1&&normals[8]==1);
    reflection.partSlot=0;
    pane.partSlot=2; // wheel
    batches={pane,reflection};
    assert(!prepareRallyGlass(batches,0,v,indices,normals,{2,3,4}));
    batches[0].partSlot=1; // hatch
    assert(prepareRallyGlass(batches,0,v,indices,normals,{2,3,4})==1);
}

static void checkRallyTerrain() {
    Vertex v[3]={};
    v[1].x=1400;v[2].z=1000;
    uint32_t indices[24];
    for(int i=0;i<24;i++)indices[i]=i%3;
    Batch ground={0,24,1,0};
    assert(rallyTerrain(ground,v,indices));
    v[2].z=0;v[2].y=1000;
    assert(!rallyTerrain(ground,v,indices));
    v[2].z=1000;v[2].y=0;
    ground.alphaTest=.5f;
    assert(!rallyTerrain(ground,v,indices));
    ground.alphaTest=0;ground.instance=2;
    assert(!rallyTerrain(ground,v,indices));
    ground.instance=-1;ground.animationTextures={1,2};
    assert(!rallyTerrain(ground,v,indices));
}

int main() {
    checkRallyTerrain();
    checkRallyPanes();
    checkRallyPresentation();
    checkRallyTread();
    checkChinaMaterials();
    checkS1Palette();
    checkWeatherChanges();
    float3 smokeExtent={600,580,0};
    near(particleDepthBias(@"smoke",BlendMode::Alpha,smokeExtent),600);
    near(particleDepthBias(@"smoke",BlendMode::Alpha,smokeExtent*10.f),600);
    near(particleDepthBias(@"smoke",BlendMode::Opaque,smokeExtent),0);
    near(particleDepthBias(@"shadow",BlendMode::Alpha,smokeExtent),0);
    near(particleDepthBias(nil,BlendMode::Alpha,smokeExtent),0);
    float3 chip={28,24,0};
    near(decalDepthBias(@"mark",BlendMode::Opaque,chip),384);
    near(decalDepthBias(@"mark",BlendMode::Opaque,smokeExtent),16);
    near(decalDepthBias(@"shadow",BlendMode::Alpha,chip),16);
    near(decalDepthBias(@"smoke",BlendMode::Alpha,chip),0);
    @autoreleasepool {
        NSDictionary *car=@{@"model":@378,@"wheel":@YES};
        NSDictionary *panel=@{@"model":@378,@"id":@"rear",@"part_names":@[@"fai"]};
        NSDictionary *rim=@{@"model":@378,@"id":@"outer",@"part_names":@[@"blx"]};
        NSDictionary *prop=@{@"model":@376,@"id":@"prop",@"part_names":@[@"fai"]};
        NSDictionary *scene=@{@"dynamic_instances":@[car],@"instances":@[panel,rim,prop]};
        assert([s1WheelWellIDs(scene) isEqual:[NSSet setWithObject:@"rear"]]);
        assert(s1WheelWellIDs(@{}).count==0);
    }
    auto crowd=[](int track,int offset,int kind=16){
        return isGrandstand(@{@"source_track":@(track), @"source_material_offset":@(offset),
                             @"source_material_type":@(kind)});
    };
    assert(crowd(1,1312) && crowd(4,1312) && crowd(2,848) && crowd(3,1936) && crowd(6,432));
    assert(!crowd(1,848) && !crowd(5,1312) && !crowd(4,1312,64) && !isGrandstand(@{}));
    Batch glass{};glass.s1Reflection=true;glass.partSlot=1;glass.instance=3;
    Batch tint{};tint.instance=3;tint.partSlot=1;tint.blend=true;tint.blendMode=BlendMode::Alpha;
    Batch otherCar=tint;otherCar.instance=4;
    Batch otherPart=tint;otherPart.partSlot=0;
    Batch light=tint;light.blendMode=BlendMode::Modulate2x;
    std::vector<Batch> panes={tint,glass,otherCar,otherPart,light};
    separateWindowTint(panes);
    near(panes.front().layerBias,.5);
    for(size_t i=1;i<panes.size();i++)near(panes[i].layerBias,0);
    HudLayer strip{{216,13,208,19,"center"},nil,@"bgra8",208*4};
    NSMutableData *pixels=[NSMutableData dataWithLength:strip.stride*19];
    auto *bytes=static_cast<uint8_t *>(pixels.mutableBytes);
    for(int i=16*208;i<19*208;i++)bytes[4*i+3]=255;
    assert(hasPositionStrip(strip,pixels,false));
    assert(!hasPositionStrip(strip,pixels,true));
    strip.rect.y=9;
    assert(hasPositionStrip(strip,pixels,true));
    bytes[4*(16*208+21)+3]=0;
    assert(!hasPositionStrip(strip,pixels,true));
    assert(!hasPositionStrip(strip,[NSData data],true));
    auto sprite=billboardRotation((float3){0,0,0},matrix_identity_float3x3);
    near(sprite.columns[2].z,-1);
    near(sprite.columns[1].y,1);
    near(sprite.columns[3].w,1);
    auto turned=billboardRotation((float3){0,512,0},matrix_identity_float3x3);
    near(turned.columns[2].x,-1);
    // extract_track.rotation([0, -(0 - 256 + 1024), 2047]), column 2.
    auto camera256=simd_matrix3x3(simd_quaternion(float(M_PI_4),(float3){0,1,0}));
    auto oblique=billboardRotation((float3){0,0,0},camera256);
    near(oblique.columns[2].x,sqrtf(.5f));
    near(oblique.columns[2].z,-sqrtf(.5f));
    size_t budget=2;
    auto transforms=placementFrames(@[@[@1,@0,@0,@0,@1,@0,@0,@0,@-1,@1,@2,@3],
                                  @[@0,@1,@0,@1,@0,@0,@0,@0,@1,@4,@5,@6]],budget);
    assert(!budget);
    near(placementAt(transforms,32767).columns[2].z,-1);
    near(placementAt(transforms,32768).columns[3].x,4);
    near(placementAt(transforms,65536).columns[3].y,2);
    bool rejected=false;
    try{placementFrames(@[@[]],budget);}catch(const std::runtime_error &){rejected=true;}
    assert(rejected);
    Projection mirrorGrid{640,70,256,128,319,45,128};
    auto mirror=mirrorProjection(mirrorGrid,40000);
    near(screenX(mirror,(float4){0,0,-512,1},640),319);
    near(screenX(mirror,(float4){128,0,-512,1},640),255);
    near(screenY(mirror,(float4){0,0,-512,1},70),45);
    near(screenY(mirror,(float4){0,128,-512,1},70),13);
    // A clockwise triangle in screen coordinates reverses winding when
    // viewed through the original X-flipped rear projector.
    auto projectedWinding=[](float4x4 p){
        float4 a={0,0,-512,1},b={128,0,-512,1},c={0,-64,-512,1};
        auto dx=[&](float4 v){return screenX(p,v,640)-screenX(p,a,640);};
        auto dy=[&](float4 v){return screenY(p,v,70)-screenY(p,a,70);};
        double area=dx(b)*dy(c)-dx(c)*dy(b);
        assert(std::fabs(area)>1);
        return area>0?MTLWindingClockwise:MTLWindingCounterClockwise;
    };
    auto frontGrid=replayProjection(mirrorGrid,640.f/70.f,40000);
    assert(projectedWinding(frontGrid)==worldWinding(false));
    assert(projectedWinding(mirror)==worldWinding(true));
    assert(worldCullMode(true,false)==MTLCullModeBack);
    assert(worldCullMode(true,true)==MTLCullModeNone);
    assert(worldCullMode(false,false)==MTLCullModeNone);
    assert(isRearView({161,34,320,84,"center"}));
    assert(!isRearView({0,0,320,84,"center"}));
    near(hudLeft({161,34,320,84,"center"},1.5,640,1280),401.5);
    NSDictionary *primary=@{@"position":@[@1,@2,@3],@"rotation":@[@-1,@0,@0,@0,@-1,@0,@0,@0,@-1],
        @"projection":@{@"width":@640,@"height":@480,@"fx":@256,@"fy":@307.2,@"cx":@319,@"cy":@312,@"near":@128}};
    checkS2CameraGaps(primary);
    checkRallyCameraGaps(primary);
    checkFeedGaps(primary);
    checkLiveReader();
    NSDictionary *rearCamera=@{@"source_view":@"mirror",@"position":@[@4,@5,@6],@"rotation":@[@1,@0,@0,@0,@-1,@0,@0,@0,@1],
        @"projection":@{@"width":@640,@"height":@70,@"fx":@256,@"fy":@128,@"cx":@319,@"cy":@45,@"near":@128},
        @"hidden_instance_ids":@[@"scene:2",@"fx:3:0"]};
    auto paired=liveFrameFromJSON(@{@"schema":@"screamer-live/v1",@"epoch":@"sample",@"seq":@1,
        @"timestamp_monotonic":@1,@"mode":@"race",@"instances":@[],@"camera_mode":@2,@"camera":primary,
        @"mirror_camera":rearCamera,@"hidden_instance_ids":@[@"scene:1"]},@"/tmp");
    assert(paired.pose.rear.valid&&paired.cameraMode==2&&paired.pose.eye.x==1&&paired.pose.rear.eye.x==4);
    assert(paired.projection.height==480&&paired.pose.rear.projection.height==70);
    assert(paired.rearHidden.count("scene:2")&&paired.rearHidden.count("fx:3:0")&&!paired.hiddenInstanceIds.count("scene:2"));
    // Both cameras must use the stacked projection. A mirror, partial HUD
    // or missing second view can never become a full-screen primary camera.
    NSDictionary *grid=@{@"width":@640,@"height":@240,@"fx":@256,@"fy":@307.2,@"cx":@319,@"cy":@156,@"near":@128};
    NSMutableDictionary *one=[primary mutableCopy],*two=[rearCamera mutableCopy];
    one[@"projection"]=grid;one[@"source_view"]=@"player_one";
    two[@"projection"]=grid;two[@"source_view"]=@"player_two";two[@"camera_mode"]=@5;
    NSMutableDictionary *stacked=[@{@"schema":@"screamer-live/v1",@"epoch":@"two",@"seq":@1,@"timestamp_monotonic":@1,
        @"profile":@"screamerrally-3dfx-v1",@"mode":@"race",@"status":@"race",@"instances":@[],
        @"race_flags":@65,@"is_split_screen":@YES,@"is_attract":@NO,@"camera_mode":@3,
        @"camera":one,@"second_camera":two,@"framebuffer":@{@"width":@640,@"height":@480},
        @"hud":@{@"complete":@YES,@"layers":@[@{@"width":@640,@"height":@480,@"stride":@2560,@"path":@"pair.bgra"}]}} mutableCopy];
    auto players=[&]{return liveFrameFromJSON(stacked,@"/tmp");};
    auto splitFrame=players();
    assert(splitFrame.hasCamera && splitFrame.split && splitFrame.pose.rear.valid);
    assert(splitFrame.pose.rear.eye.x==4 && splitFrame.rearHidden.count("scene:2"));
    stacked[@"profile"]=@"screamer2-3dfx-v1";
    assert(!players().hasCamera);
    NSMutableDictionary *combat=[grid mutableCopy];
    combat[@"height"]=@237.6;combat[@"cy"]=@153.6;
    one[@"projection"]=combat;
    assert(!players().hasCamera);
    two[@"projection"]=combat;
    assert(players().split && players().pose.rear.valid);
    stacked[@"is_split_screen"]=@NO;
    assert(!players().hasCamera);
    stacked[@"is_split_screen"]=@YES;
    assert(roadScene(@"Screamer (1995): original track 1"));
    assert(roadScene(@"Screamer 2: original Night track 3"));
    assert(!roadScene(@"Screamer Rally: captured original track"));
    assert(!roadScene(nil));
    NSSet *vehicles=roadVehicles(@{@"instances":@[
        @{@"id":@"car",@"part_names":@[@"MV_mauto"]},
        @{@"id":@"rim",@"part_names":@[@"flx"]},
        @{@"id":@"smoke",@"part_names":@[@"aSMOKE"]}]},true);
    assert(vehicles.count==2 && [vehicles containsObject:@"rim"] && ![vehicles containsObject:@"smoke"]);
    NSMutableArray *wheelActors=[NSMutableArray array],*wheelParts=[NSMutableArray array];
    for(NSString *root in @[@"first",@"second"]){
        for(NSString *name in @[@"MV_mauto",@"flx",@"fli",@"fri",@"frx",@"rri",@"rli",@"blx",@"brx"]){
            NSString *key=[root stringByAppendingString:name];
            [wheelActors addObject:@{@"id":key,@"original_root":root,@"model":@1}];
            [wheelParts addObject:@{@"id":key,@"part_names":@[name]}];
        }
    }
    auto axles=independentAxles(@{@"instances":wheelParts,@"dynamic_instances":wheelActors});
    assert(axles.contacts.size()==2 && axles.faces.size()==8);
    assert(axles.faces.at(2)==1 && axles.faces.at(11)==10 && axles.faces.at(15)==16);
    [wheelActors removeLastObject];
    assert((independentAxles(@{@"instances":wheelParts,@"dynamic_instances":wheelActors}).contacts.size()==1));
    two[@"projection"]=rearCamera[@"projection"];assert(!players().hasCamera);
    two[@"projection"]=combat;
    assert(players().split);
    [stacked removeObjectForKey:@"hud"];assert(!players().hasCamera);
    [stacked removeObjectForKey:@"second_camera"];assert(!players().hasCamera);
    HudRect dash{0,0,640,480,"center"};
    paired.frameWidth=640;paired.frameHeight=480;paired.hudComplete=true;
    paired.cameraMode=6;
    assert(!extendDashboard(paired,dash,160)); // Rally close chase
    paired.screamer2=true;
    assert(extendDashboard(paired,dash,160));
    assert(!extendDashboard(paired,dash,0));
    assert(!extendDashboard(paired,{0,0,640,200,"center"},160));
    paired.cameraMode=4;
    assert(!extendDashboard(paired,dash,160));
    paired.screamer2=false;
    paired.cameraMode=1;
    assert(!extendDashboard(paired,dash,160)); // Rally
    paired.skyKind="s1";
    assert(!extendDashboard(paired,dash,160));
    paired.cameraMode=-1;paired.screamerHudMode=1;
    assert(extendDashboard(paired,dash,160));
    paired.hudComplete=false;
    assert(!extendDashboard(paired,dash,160));
    paired.hudComplete=true;paired.screamerHudMode=2;
    assert(!extendDashboard(paired,dash,160));
    checkProjectionMath(); // Existing checks execute the actual source function.
    HudLayer hud{{1,2,16,8,"left"},@"a.bgra",@"bgra8",64};
    std::vector<HudLayer> previous{hud,hud},current=previous;
    assert(sameHudLayout(previous,current));
    current[0].rect.width=8;
    assert(!sameHudLayout(previous,current));
    current={hud,hud,hud,hud};
    assert(!sameHudLayout(previous,current)&&!sameHudLayout(current,previous));
    // Exercise a steering axle across the pitch singularity and a fast
    // forward spin, then brake to a stop without inventing another turn.
    auto wheel=[](float spin){return wheelOrientation((float3){.15f,.07f,spin});};
    auto a=LocalPart{{1,2,3},wheel(1.4f),true};
    auto b=LocalPart{{1,4,3},wheel(1.8f),true};
    auto axle=simd_matrix3x3(a.rotation).columns[0];
    auto m=partMatrix(a,b,.5f,0);
    near(simd_distance(m.columns[0].xyz,axle),0);
    near(m.columns[3].y,3);
    CameraSample first{},next{};
    first.cars["scene:1"]=Pose{4,{0,0,0},wheelOrientation((float3){0,0,0})};
    first.cars["scene:1"].parts[4]=a;
    next=first;next.t=.03;next.cars["scene:1"].position.z=-40;
    next.cars["scene:1"].parts[4]=b;
    learnWheelRates(first,next);
    b=next.cars.at("scene:1").parts.at(4);
    near(b.spinRate,.01,.0001);
    LocalPart fast=b;fast.rotation=wheel(5.2f);
    near(simd_distance(partMatrix(b,fast,.5f,340).columns[1].xyz,simd_matrix3x3(wheel(3.5f)).columns[1]),0);
    near(simd_distance(partMatrix(b,b,.5f,340).columns[1].xyz,simd_matrix3x3(b.rotation).columns[1]),0);
    near(simd_distance(partMatrix(fast,b,.5f,-340).columns[1].xyz,simd_matrix3x3(wheel(3.5f)).columns[1]),0);
    // A 4.4-radian step wraps to -1.88, inside the learning window.
    // Repeated wraps must not retrain the axle to run backwards.
    for(float direction:{1.f,-1.f}){
        CameraSample last=next;
        float spin=1.8f;
        for(int tick=0;tick<10;tick++){
            CameraSample current=last;
            current.t+=.03;
            float travel=direction*440.f;
            float step=tick==8?0.f:direction*4.4f; // brake, then release
            Pose &root=current.cars.at("scene:1");
            root.position.z-=travel;
            auto &part=root.parts.at(4);
            part.rotation=wheel(spin+step);
            learnWheelRates(last,current);
            auto &before=last.cars.at("scene:1").parts.at(4);
            auto halfway=partMatrix(before,part,.5f,travel);
            auto expected=simd_matrix3x3(wheel(spin+step*.5f));
            near(simd_distance(halfway.columns[1].xyz,expected.columns[1]),0);
            near(part.spinRate,b.spinRate,.0001);
            last=current;
            spin+=step;
        }
    }
    // S1 sends an independent world pose per wheel. Face the chassis down
    // +X so estimating travel along the rotating wheel's Z axis would fail.
    auto s1=[](float x,float spin,float steer){
        auto yaw=simd_quaternion(-float(M_PI_2),(float3){0,1,0});
        auto world=simd_matrix3x3(simd_mul(yaw,wheelOrientation((float3){steer,0,spin})));
        NSMutableArray *matrix=[NSMutableArray array];
        for(int r=0;r<3;r++)for(int c=0;c<3;c++)[matrix addObject:@(world.columns[c][r])];
        return poseFromJSON(@{@"model":@229,@"wheel":@YES,@"position":@[@(x),@10,@30],
          @"rotation":matrix,@"wheel_root":@{@"position":@[@(x),@0,@0],
          @"rotation":@[@0,@0,@-1,@0,@1,@0,@1,@0,@0]}});
    };
    for(float direction:{1.f,-1.f}){
        CameraSample left{},right{};
        left.cars["list:1:part:3"]=s1(0,0,.1f);
        right.t=.03;
        right.cars["list:1:part:3"]=s1(40*direction,.4f*direction,.1f);
        learnWheelRates(left,right);
        auto &before=right.cars.begin()->second;
        near(before.wheel->axle.spinRate,.01f);
        auto after=s1(480*direction,4.8f*direction,.2f);
        auto halfway=poseMatrix(before,after,.5f);
        auto expected=s1(260*direction,2.6f*direction,.15f);
        near(simd_distance(halfway.columns[3].xyz,expected.position),0);
        near(simd_distance(halfway.columns[1].xyz,simd_matrix3x3(expected.rotation).columns[1]),0);
        auto locked=s1(480*direction,.4f*direction,.1f);
        near(simd_distance(poseMatrix(before,locked,.5f).columns[1].xyz,
                           simd_matrix3x3(before.rotation).columns[1]),0);
    }
    auto frames=textureFrames(@[@0,@3,@2,@1],4,7);
    assert(animationTexture(frames,-1,0x5000)==10);
    assert(animationTexture(frames,0x28000,0)==9);
    assert(animationTexture(frames,0,0)==7);
    auto recorded=recordedClocks(@[@{@"t":@1,@"source":@{@"animation_clock":@4294967295}}]);
    auto between=@{@"source":@{@"bracket_times":@[@1,@2]}};
    assert(replayClock(between,recorded)==65535);
    assert(!replayClock(between,{}));
    assert(replayClock(@{@"source":@{@"animation_clock":@0}},recorded)==0);
    for(id invalid in @[@-1,@1.5,@4294967296,@"0",@YES]){
        bool bad=false;
        try{readAnimationClock(@{@"animation_clock":invalid});}catch(const std::runtime_error &){bad=true;}
        assert(bad);
    }
    Batch animated{0,3,4,0};
    animated.animationTextures=frames;
    assert(animatedTextureOrDefault(animated,-1,std::nullopt)==4);
    assert(animatedTextureOrDefault(animated,-1,0)==7);
    assert(animatedTextureOrDefault(animated,0x28000,std::nullopt)==9);
    Projection original;
    auto narrow=replayProjection(original,4.f/3.f,100000);
    auto wide=replayProjection(original,16.f/9.f,100000);
    // Same 720px height: original central 960px picture retains every projected
    // point's size/position, with160px additional scenery on either side.
    for(float x:{-900.f,-100.f,0.f,550.f,1500.f})
      for(float y:{-300.f,0.f,700.f})
        for(float z:{-128.f,-1000.f,-10000.f}) {
            float4 point={x,y,z,1};
            near(screenX(wide,point,1280)-screenX(narrow,point,960),160,.01);
            near(screenY(wide,point,720),screenY(narrow,point,720),.01);
        }
    constexpr double game=16.0/9.0;
    // Matched backing scales preserve16:9 for16:9,16:10, ultrawide and portrait
    // destination views. Black bars absorb the unused destination area.
    for(auto size:{std::pair<double,double>{1280,720},{1280,800},{2560,1080},{900,1440}})
      for(double scale:{1.,2.})
        near(presentedPointAspect(game,size.first*scale,size.second*scale,size.first,size.second),game);
    // Conditional counterexample: IF physical layer frame is659×1440points,
    // backingX2/backingY1 turns16:9 into8:9. Existing telemetry reportsbounds,
    // so the real app needs frame/layer/backing geometry to establish this.
    near(presentedPointAspect(game,1318,1440,659,1440),8.0/9.0);
    // A physically659×371point layer +1318×1440drawable also distorts.
    assert(std::fabs(presentedPointAspect(game,1318,1440,659,371)-game)>.5);
    std::puts("Projection preserves central framing; matched backing preserves16:9; anisotropic physical backing reproduces portrait.");
}
