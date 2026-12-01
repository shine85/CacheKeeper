#define main axs_cachekeeper_existing_timeline_fixture
#import "standalone_diagnostics_tests.m"
#undef main
#import "../AxsCacheKeeperImageWriteObservation.h"
#import "../AxsCacheKeeperCapacityService.h"
#include <objc/runtime.h>
#include <sys/time.h>

#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
static BOOL (*axs_cachekeeper_timeline_original_tick)(id,SEL);
static NSString *axs_cachekeeper_timeline_tick_network;
static BOOL axs_cachekeeper_timeline_tick_mutated;
static BOOL axs_cachekeeper_timeline_tick(id service,SEL selector) {
    if(!axs_cachekeeper_timeline_tick_mutated){
        axs_cachekeeper_timeline_tick_mutated=YES;
        NSDictionary *network=@{@"prevent":@YES,@"applied":@YES,@"updated":[NSDate dateWithTimeIntervalSince1970:101]};
        axs_cachekeeper_standalone_require([network writeToFile:axs_cachekeeper_timeline_tick_network atomically:YES],"actual capacity tick publishes changed technical receipt");
        usleep(1200000);
    }
    return axs_cachekeeper_timeline_original_tick(service,selector);
}
#endif

static void axs_cachekeeper_timeline_collect_fixture(NSString *base) {
    NSString *reports=axs_cachekeeper_standalone_directory(base,@"reports"),*plugin=axs_cachekeeper_standalone_directory(base,@"plugin");
    NSString *status=axs_cachekeeper_standalone_directory(plugin,@"Status"),*home=axs_cachekeeper_standalone_directory(base,@"home");
    NSDictionary *config=@{@"test.capacity":@{@"enabled":@YES,@"mode":@"clean"}};
    axs_cachekeeper_standalone_require([config writeToFile:[plugin stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"timeline configuration saved");
    NSDictionary *network=@{@"prevent":@NO,@"applied":@YES,@"updated":[NSDate dateWithTimeIntervalSince1970:100]};
    axs_cachekeeper_standalone_require([network writeToFile:[status stringByAppendingPathComponent:@"test.capacity.network.plist"] atomically:YES],"timeline network saved");
    NSDictionary *plan=axs_cachekeeper_standalone_plan(home);
#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
    axs_cachekeeper_timeline_tick_network=[status stringByAppendingPathComponent:@"test.capacity.network.plist"];
    Method tick=class_getInstanceMethod(AxsCacheKeeperCapacityService.class,@selector(tick));
    axs_cachekeeper_timeline_original_tick=(void *)method_setImplementation(tick,(IMP)axs_cachekeeper_timeline_tick);
#endif
    int result=axs_cachekeeper_diagnose_collect_with_plan(reports,plugin,@[],.03,5,^NSDictionary *(NSError **error){(void)error;return plan;},-1);
#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
    method_setImplementation(tick,(IMP)axs_cachekeeper_timeline_original_tick);
#endif
    axs_cachekeeper_standalone_require(result==0 || result==2,"timeline run reaches terminal");
    NSString *run=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:reports error:nil] firstObject];
    NSDictionary *report=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[[reports stringByAppendingPathComponent:run] stringByAppendingPathComponent:@"report.json"]] options:0 error:nil];
    axs_cachekeeper_standalone_require([report[@"stateTimeline"][@"samples"] count]>0,"one run records configuration and published state timeline");
    axs_cachekeeper_standalone_require([report[@"stateTimeline"][@"collectionActiveThroughCapacity"] isEqual:@YES],"timeline remains active until capacity finishes");
#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
    BOOL duringCapacity=NO;
    for(NSDictionary *sample in report[@"stateTimeline"][@"samples"])if([sample[@"component"] isEqual:@"network"] && [sample[@"sourceUpdated"] isEqual:@101] &&
        [sample[@"observedAt"] doubleValue]>=[report[@"capacity"][@"startedAt"] doubleValue] && [sample[@"observedAt"] doubleValue]<=[report[@"capacity"][@"finishedAt"] doubleValue])duringCapacity=YES;
    axs_cachekeeper_standalone_require(duringCapacity,"real receipt published during a blocking capacity tick is captured in the same report");
#endif
}

#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
static NSDictionary *axs_cachekeeper_timeline_image(AxsCacheKeeperWriteObservation observation,NSTimeInterval updated,NSTimeInterval process) {
    return @{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"ready",@"reason":@"none",@"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@0,@"queued":@0,@"submitted":@0,@"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:updated],@"bytesState":@"notMeasured",@"writeObservation":axs_cachekeeper_write_observation_record(observation),@"runtimeInfo":@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-250.1",@"firstObserved":@(process)}};
}
static NSArray *axs_cachekeeper_timeline_component(NSDictionary *snapshot,NSString *component) {
    return [snapshot[@"samples"] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *row,NSDictionary *unused){(void)unused;return [row[@"component"] isEqual:component];}]];
}
static void axs_cachekeeper_timeline_changes(NSString *base) {
    NSString *plugin=axs_cachekeeper_standalone_directory(base,@"changes"),*status=axs_cachekeeper_standalone_directory(plugin,@"Status");
    NSString *configuration=[plugin stringByAppendingPathComponent:@"appEnabled.plist"],*image=[status stringByAppendingPathComponent:@"test.timeline.imagecache.plist"];
    NSDictionary *first=@{@"test.timeline":@{@"enabled":@YES,@"mode":@"prevent",@"private":@"NEVER_EXPORT_TIMELINE"}};
    axs_cachekeeper_standalone_require([first writeToFile:configuration atomically:YES],"first desired policy written");
    AxsCacheKeeperWriteObservation observation={0};uint64_t epoch=axs_cachekeeper_write_epoch_begin(&observation,1,1,true,2);
    axs_cachekeeper_write_observe_payload(&observation,epoch,0,true,true);
    axs_cachekeeper_standalone_require([axs_cachekeeper_timeline_image(observation,120,100) writeToFile:image atomically:YES],"first published image written");
    AxsCacheKeeperStandaloneTimeline *timeline=[[AxsCacheKeeperStandaloneTimeline alloc] initWithFolder:plugin bundles:@[@"test.timeline"] uptime:10];
    [timeline sampleAtUptime:10];NSDictionary *before=[timeline snapshot];
    [timeline sampleAtUptime:11];NSDictionary *unchanged=[timeline snapshot];
    axs_cachekeeper_standalone_require([before[@"readBytes"] isEqual:unchanged[@"readBytes"]] && [before[@"samples"] count]==[unchanged[@"samples"] count],"unchanged sources skip content reads and duplicate evidence");
    NSDictionary *second=@{@"test.timeline":@{@"enabled":@YES,@"mode":@"clean"}};
    axs_cachekeeper_standalone_require([second writeToFile:configuration atomically:YES],"second desired policy written");
    [timeline sampleAtUptime:12];
    epoch=axs_cachekeeper_write_epoch_begin(&observation,2,1,true,1);axs_cachekeeper_write_observe_payload(&observation,epoch,0,false,true);
    axs_cachekeeper_standalone_require([axs_cachekeeper_timeline_image(observation,122,100) writeToFile:image atomically:YES],"second adopted epoch written");
    [timeline sampleAtUptime:13];NSDictionary *changed=[timeline snapshot];NSArray *images=axs_cachekeeper_timeline_component(changed,@"image");
    axs_cachekeeper_standalone_require(images.count==2 && [[images lastObject][@"data"][@"writeObservation"][@"epochs"] count]==2,"timeline preserves all published writer epochs");
    axs_cachekeeper_standalone_require([images[0][@"data"][@"writeObservation"][@"epochs"][0][@"mode"] isEqual:@"prevent"] && [images[0][@"sourceUpdated"] isEqual:@120],"desired clean never relabels earlier prevent receipt");
    axs_cachekeeper_standalone_require([images[1][@"elapsed"] isEqual:@3] && [changed[@"effectVerification"] isEqual:@"notPerformed"],"monotonic observation and source time remain separate from effect");
    NSString *network=[status stringByAppendingPathComponent:@"test.timeline.network.plist"];
    NSDictionary *networkA=@{@"prevent":@NO,@"applied":@YES,@"updated":[NSDate dateWithTimeIntervalSince1970:301]};
    NSDictionary *networkB=@{@"prevent":@NO,@"applied":@YES,@"updated":[NSDate dateWithTimeIntervalSince1970:302]};
    axs_cachekeeper_standalone_require([networkA writeToFile:network atomically:YES],"same-size baseline saved");[timeline sampleAtUptime:14];
    struct stat old;axs_cachekeeper_standalone_require(!stat(network.fileSystemRepresentation,&old),"baseline source metadata read");
    axs_cachekeeper_standalone_require([networkB writeToFile:network atomically:YES],"atomic replacement saved");
    struct timespec times[2]={old.st_atimespec,old.st_mtimespec};
    axs_cachekeeper_standalone_require(!utimensat(AT_FDCWD,network.fileSystemRepresentation,times,0),"replacement nanosecond mtime restored");
    struct stat replacement;axs_cachekeeper_standalone_require(!stat(network.fileSystemRepresentation,&replacement) && old.st_size==replacement.st_size && old.st_ino!=replacement.st_ino && old.st_mtimespec.tv_sec==replacement.st_mtimespec.tv_sec && old.st_mtimespec.tv_nsec==replacement.st_mtimespec.tv_nsec,"replacement keeps size and exact mtime but changes inode");
    [timeline sampleAtUptime:15];
    axs_cachekeeper_standalone_require([axs_cachekeeper_timeline_component([timeline snapshot],@"network").lastObject[@"sourceUpdated"] isEqual:@302],"same-size preserved-mtime atomic replacement is observed");
    unsigned long long reads=[[timeline snapshot][@"readBytes"] unsignedLongLongValue];[timeline sampleAtUptime:45];
    axs_cachekeeper_standalone_require([[timeline snapshot][@"readBytes"] unsignedLongLongValue]>reads && [[timeline snapshot][@"maximumSampleGapSeconds"] doubleValue]>=30,"forced safety reread and actual sampling gap are recorded");
    AxsCacheKeeperWriteObservation restarted={0};axs_cachekeeper_write_epoch_begin(&restarted,1,1,false,1);
    axs_cachekeeper_standalone_require([axs_cachekeeper_timeline_image(restarted,200,190) writeToFile:image atomically:YES],"new producer published");
    [timeline sampleAtUptime:46];NSDictionary *last=[axs_cachekeeper_timeline_component([timeline snapshot],@"image") lastObject];
    axs_cachekeeper_standalone_require([last[@"producerBoundary"] isEqual:@"changedOrRestarted"] && !last[@"delta"],"producer restart remains an explicit boundary without cross-process delta");
    for(unsigned i=2;i<=20;i++)axs_cachekeeper_write_epoch_begin(&restarted,i,1,true,i%2 ? 1 : 2);
    axs_cachekeeper_standalone_require([axs_cachekeeper_timeline_image(restarted,220,190) writeToFile:image atomically:YES],"producer truncated epochs published");
    [timeline sampleAtUptime:47];NSDictionary *bounded=[axs_cachekeeper_timeline_component([timeline snapshot],@"image") lastObject][@"data"][@"writeObservation"];
    axs_cachekeeper_standalone_require([bounded[@"epochs"] count]==16 && [bounded[@"droppedEpochs"] isEqual:@4] && [bounded[@"truncated"] isEqual:@YES],"all retained epochs and producer truncation are preserved");
    NSString *json=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:[timeline snapshot] options:0 error:nil] encoding:NSUTF8StringEncoding];
    axs_cachekeeper_standalone_require(![json containsString:@"NEVER_EXPORT_TIMELINE"] && ![json containsString:plugin],"timeline contains neither private values nor paths");
}
static void axs_cachekeeper_timeline_failures(NSString *base) {
    NSString *plugin=axs_cachekeeper_standalone_directory(base,@"failures"),*status=axs_cachekeeper_standalone_directory(plugin,@"Status");
    NSString *configuration=[plugin stringByAppendingPathComponent:@"appEnabled.plist"],*network=[status stringByAppendingPathComponent:@"test.timeline.network.plist"];
    NSDictionary *state=@{@"test.timeline":@{@"enabled":@YES,@"mode":@"clean"}};
    axs_cachekeeper_standalone_require([state writeToFile:configuration atomically:YES],"failure config saved");
    axs_cachekeeper_standalone_require([[@"malformed" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:network atomically:YES],"malformed source saved");
    AxsCacheKeeperStandaloneTimeline *timeline=[[AxsCacheKeeperStandaloneTimeline alloc] initWithFolder:plugin bundles:@[@"test.timeline"] uptime:0];[timeline sampleAtUptime:0];
    axs_cachekeeper_standalone_require([[timeline snapshot][@"state"] isEqual:@"partial"] && [[timeline snapshot][@"readFailures"] unsignedIntegerValue]>0,"invalid source creates explicit persistent gap");
    axs_cachekeeper_standalone_require(!unlink(network.fileSystemRepresentation) && !symlink(configuration.fileSystemRepresentation,network.fileSystemRepresentation),"source swapped to link");
    [timeline sampleAtUptime:1];
    NSDictionary *row=[axs_cachekeeper_timeline_component([timeline snapshot],@"network") lastObject];
    axs_cachekeeper_standalone_require(![row[@"state"] isEqual:@"available"] && !row[@"data"],"timeline never follows a source symlink");
    NSData *before=[NSData dataWithContentsOfFile:configuration];
    for(NSUInteger i=0;i<2100;i++){@autoreleasepool{
        NSDictionary *next=@{@"test.timeline":@{@"enabled":@YES,@"mode":i%2 ? @"clean" : @"prevent"}};
        axs_cachekeeper_standalone_require([next writeToFile:configuration atomically:YES],"bounded event fixture write");[timeline sampleAtUptime:i+2];
    }}
    NSDictionary *snapshot=[timeline snapshot];
    axs_cachekeeper_standalone_require([snapshot[@"state"] isEqual:@"partial"] && [snapshot[@"droppedSamples"] unsignedIntegerValue]>0 && [snapshot[@"samples"] count]<=2048,"event budget preserves explicit drops and bounded output");
    axs_cachekeeper_standalone_require(before.length>0 && [NSFileManager.defaultManager fileExistsAtPath:configuration],"collector preserves input files");
}
static void axs_cachekeeper_timeline_budgets(NSString *base) {
    NSString *plugin=axs_cachekeeper_standalone_directory(base,@"budgets"),*status=axs_cachekeeper_standalone_directory(plugin,@"Status");
    NSMutableDictionary *configuration=[NSMutableDictionary new];NSMutableArray *bundles=[NSMutableArray new];
    for(NSUInteger index=0;index<32;index++){NSString *bundle=[NSString stringWithFormat:@"test.budget.app%lu",(unsigned long)index];[bundles addObject:bundle];configuration[bundle]=@{@"enabled":@YES,@"mode":@"prevent"};}
    axs_cachekeeper_standalone_require([configuration writeToFile:[plugin stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"budget configured sources saved");
    AxsCacheKeeperWriteObservation observation={0};for(unsigned i=1;i<=20;i++){uint64_t epoch=axs_cachekeeper_write_epoch_begin(&observation,i,1,true,i%2 ? 1 : 2);axs_cachekeeper_write_observe_payload(&observation,epoch,0,i%2==0,true);}
    NSDictionary *image=axs_cachekeeper_timeline_image(observation,300,100);
    for(NSString *bundle in bundles)axs_cachekeeper_standalone_require([image writeToFile:[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".imagecache.plist"]] atomically:YES],"budget image saved");
    AxsCacheKeeperStandaloneTimeline *timeline=[[AxsCacheKeeperStandaloneTimeline alloc] initWithFolder:plugin bundles:bundles uptime:0];
    NSUInteger round=0;
    for(;round<200 && ![[timeline snapshot][@"readBudgetExceeded"] boolValue];round++){@autoreleasepool{
        for(NSUInteger index=round%3;index<bundles.count;index+=3){NSString *bundle=bundles[index];
            NSMutableDictionary *network=[@{@"prevent":@NO,@"applied":@YES,@"updated":[NSDate dateWithTimeIntervalSince1970:400+round]} mutableCopy];
            network[@"privatePadding"]=[@"x" stringByPaddingToLength:240*1024 withString:@"x" startingAtIndex:0];
            axs_cachekeeper_standalone_require([network writeToFile:[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".network.plist"]] atomically:YES],"legal large source written");
            NSDictionary *next=axs_cachekeeper_timeline_image(observation,500+round,100);
            axs_cachekeeper_standalone_require([next writeToFile:[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".imagecache.plist"]] atomically:YES],"large projected source changed");
        }
        [timeline sampleAtUptime:round+1];
    }}
    NSDictionary *snapshot=[timeline snapshot];
    axs_cachekeeper_standalone_require([snapshot[@"readBudgetExceeded"] boolValue] && [snapshot[@"readBytes"] unsignedLongLongValue]<=256*1024*1024 && [snapshot[@"state"] isEqual:@"partial"],"real source reads stop at bounded cumulative bytes with explicit partial");
    axs_cachekeeper_standalone_require([snapshot[@"sampleBytes"] unsignedLongLongValue]<=8*1024*1024,"real changed samples remain within byte budget");
    // Fill the output byte budget independently with valid 16-epoch receipts below the per-source limit.
    NSString *bytePlugin=axs_cachekeeper_standalone_directory(base,@"byte-budget"),*byteStatus=axs_cachekeeper_standalone_directory(bytePlugin,@"Status");
    NSString *bundle=@"test.bytes";NSDictionary *one=@{bundle:@{@"enabled":@YES,@"mode":@"prevent"}};
    axs_cachekeeper_standalone_require([one writeToFile:[bytePlugin stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"byte-budget config saved");
    AxsCacheKeeperStandaloneTimeline *bytes=[[AxsCacheKeeperStandaloneTimeline alloc] initWithFolder:bytePlugin bundles:@[bundle] uptime:0];
    for(NSUInteger i=0;i<1800 && ![[bytes snapshot][@"droppedSamples"] unsignedIntegerValue];i++){@autoreleasepool{
        NSDictionary *next=axs_cachekeeper_timeline_image(observation,600+i,100);
        axs_cachekeeper_standalone_require([next writeToFile:[byteStatus stringByAppendingPathComponent:[bundle stringByAppendingString:@".imagecache.plist"]] atomically:YES],"byte-budget image changed");[bytes sampleAtUptime:i];
    }}
    NSDictionary *full=[bytes snapshot];
    axs_cachekeeper_standalone_require([full[@"droppedSamples"] unsignedIntegerValue]>0 && [full[@"samples"] count]<2048 && [full[@"sampleBytes"] unsignedLongLongValue]<=8*1024*1024 && [full[@"state"] isEqual:@"partial"],"byte budget independently truncates before sample count limit");
}
#endif
int main(int argc,const char *argv[]) {@autoreleasepool{
    axs_cachekeeper_standalone_require(argc==2 || argc==3,"timeline fixture root supplied");NSString *base=@(argv[1]);
#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
    if(argc==3){axs_cachekeeper_standalone_require(!strcmp(argv[2],"budgets"),"known timeline scenario");axs_cachekeeper_timeline_budgets(base);puts("PASS: standalone timeline read and byte budgets");return 0;}
#endif
    axs_cachekeeper_timeline_collect_fixture(base);
#if !defined(AXS_CACHEKEEPER_TIMELINE_BASELINE)
    axs_cachekeeper_timeline_changes(base);axs_cachekeeper_timeline_failures(base);
#endif
    puts("PASS: standalone timeline real files, epochs, gaps, budgets and one-run coverage");return 0;
}}
