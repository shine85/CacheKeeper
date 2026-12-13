#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "../AxsCacheKeeperScanTask.h"
#import "../AxsCacheKeeperRecords.h"
#import "../AxsCacheKeeperInspection.h"
#import "../AxsCacheKeeperDirectories.h"
#include <fcntl.h>
#include <errno.h>
#include <unistd.h>

static void axs_cachekeeper_test_check(BOOL ok, const char *message) { if (!ok) {fprintf(stderr,"FAIL: scan tasks: %s\n",message);exit(1);} }
static void axs_cachekeeper_test_directory(NSString *path) {axs_cachekeeper_test_check([NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil],"create fixture");}
static void axs_cachekeeper_test_file(NSString *path, NSUInteger size) {axs_cachekeeper_test_check([[NSMutableData dataWithLength:size] writeToFile:path atomically:YES],"write fixture");}
static NSDictionary *axs_cachekeeper_test_read(NSString *folder, NSString *name) { return [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:name]]; }
static void axs_cachekeeper_test_request(NSString *folder, NSString *token, NSString *bundle, BOOL cancel) {
    axs_cachekeeper_test_check([@{@"token":token,@"bundle":bundle,@"cancel":@(cancel)} writeToFile:[folder stringByAppendingPathComponent:@"request.plist"] atomically:YES],"request write");
}
// 仅在测试构建注入一次系统调用错误，其他条目仍用真实目录与 FD。
static void axs_cachekeeper_test_denied_entry(NSString *base) {
    NSString *root=[base stringByAppendingPathComponent:@"denied"],*caches=[root stringByAppendingPathComponent:@"Library/Caches"];
    axs_cachekeeper_test_directory(caches);
    for(NSString *leaf in @[@"one",@"two",@"three"]) axs_cachekeeper_test_file([caches stringByAppendingPathComponent:leaf],11);
    NSURL *url=[NSURL fileURLWithPath:caches];
    AxsCacheKeeperScanCursor *cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:url entryLimit:10 depthLimit:4];
    axs_cachekeeper_scan_test_entry_error(NO,EACCES);
    [cursor advanceEntries:1 seconds:1];
    axs_cachekeeper_test_check([cursor.state isEqual:@"running"] && cursor.openDirectoryCount==1 && ![cursor.result[@"complete"] boolValue],"denied entry keeps cursor open for readable siblings");
    [cursor advanceEntries:10 seconds:1];
    NSDictionary *diag=cursor.result[@"scanDiagnostics"];
    axs_cachekeeper_test_check([cursor.state isEqual:@"partial"] && cursor.openDirectoryCount==0 && [cursor.result[@"bytes"] isEqual:@22] &&
        [diag[@"statErrors"] isEqual:@1] && [diag[@"entriesVisited"] isEqual:@3] && [diag[@"errors"][0][@"stage"] isEqual:@"entryStat"] &&
        [diag[@"errors"][0][@"reason"] isEqual:@"permissionDenied"] && ![diag[@"measurementComplete"] boolValue],"readable siblings counted once with denied stat visible");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:url entryLimit:10 depthLimit:4];
    axs_cachekeeper_scan_test_entry_error(NO,EPERM);[cursor advanceEntries:1 seconds:1];[cursor stopWithState:@"cancelled"];
    axs_cachekeeper_test_check([cursor.state isEqual:@"cancelled"] && !cursor.openDirectoryCount,"cancel still closes cursor after denial");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:url entryLimit:10 depthLimit:4];
    axs_cachekeeper_scan_test_entry_error(NO,EIO);[cursor advanceEntries:10 seconds:1];
    axs_cachekeeper_test_check([cursor.state isEqual:@"readError"] && !cursor.openDirectoryCount && [cursor.result[@"bytes"] isEqual:@0],"non-permission IO errors remain terminal");
    int fd=open(caches.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_CLOEXEC);axs_cachekeeper_test_check(fd>=0,"open exact sample root");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRootFD:fd path:url entryLimit:10 depthLimit:4];close(fd);
    axs_cachekeeper_scan_test_entry_error(NO,EACCES);[cursor advanceEntries:10 seconds:1];
    axs_cachekeeper_test_check([cursor.state isEqual:@"readError"] && !cursor.openDirectoryCount && [cursor.result[@"bytes"] isEqual:@0],"bound FD samples fail on denied entries");
    NSString *child=[caches stringByAppendingPathComponent:@"nested"];
    axs_cachekeeper_test_directory(child);axs_cachekeeper_test_file([child stringByAppendingPathComponent:@"unread"],101);
    __block NSUInteger observed=0;
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:url entryLimit:10 depthLimit:4 metadataObserver:^(const struct stat *info,NSArray<NSData *> *components){
        (void)components;if(S_ISREG(info->st_mode)) observed+=info->st_size;
    }];
    axs_cachekeeper_scan_test_entry_error(YES,EPERM);[cursor advanceEntries:10 seconds:1];
    diag=cursor.result[@"scanDiagnostics"];
    axs_cachekeeper_test_check([cursor.state isEqual:@"partial"] && !cursor.openDirectoryCount && observed==33 && [diag[@"enumerationErrors"] isEqual:@1] &&
        [diag[@"errors"][0][@"stage"] isEqual:@"entryOpen"] && [diag[@"errors"][0][@"errorCode"] isEqual:@(EPERM)],"denied subtree omitted while metadata observer sees siblings");
    NSString *temp=[root stringByAppendingPathComponent:@"tmp"],*folder=[base stringByAppendingPathComponent:@"denied-service"];
    axs_cachekeeper_test_directory(temp);axs_cachekeeper_test_file([temp stringByAppendingPathComponent:@"later"],7);axs_cachekeeper_test_directory(folder);
    AxsCacheKeeperScanService *service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:^NSDictionary *(NSString *bundle){
        (void)bundle;return @{@"home":[NSURL fileURLWithPath:root],@"groups":@{}};
    } writer:nil];
    service.serviceVersion=@"0.7.2-300.1";
    NSDictionary *batch=@{@"token":@"denied",@"remaining":@[@"denied.app"],@"total":@1,@"completed":@0,@"scanServiceVersion":@"0.7.2-100.1"};
    axs_cachekeeper_test_check([batch writeToFile:[folder stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"denied batch request");
    // 先发现容器下的 tmp，再发现 Library/Caches。首根局部失败不能中止第二根。
    axs_cachekeeper_scan_test_entry_error(NO,EPERM);
    for(NSUInteger i=0;i<10 && [service tick];i++) {}
    NSDictionary *record=axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"denied.app"],*saved=axs_cachekeeper_test_read(folder,@"batch.plist");
    axs_cachekeeper_test_check([record[@"scanServiceVersion"] isEqual:service.serviceVersion] &&
        [saved[@"scanServiceVersion"] isEqual:service.serviceVersion],"batch and app snapshots identify the responding service, not the request");
    NSMutableDictionary *byPath=[NSMutableDictionary new];for(NSDictionary *row in record[@"rows"]) byPath[row[@"path"]]=row;
    axs_cachekeeper_test_check([record[@"scanProgress"][@"state"] isEqual:@"partial"] && ![record[@"complete"] boolValue] &&
        [byPath[@"Library/Caches"][@"bytes"] isEqual:@134] && [byPath[@"Library/Caches"][@"complete"] boolValue] &&
        [byPath[@"tmp"][@"bytes"] isEqual:@0] && ![byPath[@"tmp"][@"complete"] boolValue] &&
        [saved[@"scanState"] isEqual:@"partial"] && [saved[@"partialCount"] isEqual:@1] && [saved[@"completed"] isEqual:@1],"batch preserves valid roots and reports partial coverage");
}
static IMP axs_cachekeeper_test_cursor_advance;
static void axs_cachekeeper_test_short_slice(id cursor,SEL selector,NSUInteger entries,NSTimeInterval seconds) {
    // A slow quantum may consume fewer entries than the maximum. Keep real IO
    // and the production cursor, changing only its allowed entry budget.
    ((void (*)(id,SEL,NSUInteger,NSTimeInterval))axs_cachekeeper_test_cursor_advance)(cursor,selector,MIN(entries,16),seconds);
}
static NSUInteger axs_cachekeeper_test_wait_batch(AxsCacheKeeperScanService *service,NSString *folder) {
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+10;NSUInteger ticks=0;
    while([axs_cachekeeper_test_read(folder,@"batch.plist")[@"remaining"] count] && NSProcessInfo.processInfo.systemUptime<deadline) {
        [service tick];ticks++;
    }
    return ticks;
}
// 只在任务已接受、计量结束且读完历史后换容器或目录，覆盖写入前的最后一次复核。
static void axs_cachekeeper_test_publication_identity(NSString *base,BOOL swapHome) {
    NSString *folder=[base stringByAppendingPathComponent:swapHome ? @"publish-home" : @"publish-cache"];
    __block NSString *root=[folder stringByAppendingPathComponent:@"home"];
    NSString *cache=[root stringByAppendingPathComponent:@"Library/Caches"];
    axs_cachekeeper_test_directory(cache);axs_cachekeeper_test_file([cache stringByAppendingPathComponent:@"item"],53);
    NSString *replacement=[folder stringByAppendingPathComponent:@"replacement"];
    axs_cachekeeper_test_directory([replacement stringByAppendingPathComponent:@"Library/Caches"]);
    axs_cachekeeper_test_check([@{} writeToFile:[folder stringByAppendingPathComponent:@"snapshots.plist"] atomically:YES],"initial publication history");
    AxsCacheKeeperScanService *service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:^NSDictionary *(NSString *bundle){
        (void)bundle;return @{@"home":[NSURL fileURLWithPath:root],@"groups":@{}};
    } writer:nil];
    __block BOOL accepted=NO,changed=NO;
    service.acceptedRequest=^(NSString *bundle,BOOL diagnostic){(void)bundle;(void)diagnostic;accepted=YES;};
    service.axs_cachekeeper_didReadHistory=^{
        if (!accepted || changed) return;
        changed=YES;
        if (swapHome) root=replacement;
        else {
            axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:cache toPath:[folder stringByAppendingPathComponent:@"prior"] error:NULL],"retain original cache directory");
            axs_cachekeeper_test_directory(cache);
        }
    };
    axs_cachekeeper_test_request(folder,@"publish",@"publish.app",NO);[service tick];
    NSDictionary *record=axs_cachekeeper_test_read(folder,@"scan.plist");
    axs_cachekeeper_test_check(changed && [record[@"scanProgress"][@"rootsCompleted"] unsignedIntegerValue]==1 &&
        [record isEqual:axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"publish.app"]],"publication change follows traversal and reaches both receipts");
    axs_cachekeeper_test_check([record[@"scanProgress"][@"state"] isEqual:@"identityChanged"] && [record[@"complete"] isEqual:@NO] &&
        [record[@"scanDiagnostics"][@"measurementComplete"] isEqual:@NO],swapHome ? "home replaced during history read invalidates terminal sample" : "cache replaced during history read invalidates terminal sample");
}
static void axs_cachekeeper_test_missing_home_history(NSString *base) {
    NSString *folder=[base stringByAppendingPathComponent:@"missing-home-history"];
    axs_cachekeeper_test_directory(folder);
    __block BOOL rejected=NO;
    AxsCacheKeeperScanService *service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:^NSDictionary *(NSString *bundle) {
        (void)bundle;return @{@"homeWasRejected":@(rejected)};
    } writer:nil];
    NSArray *reasons=@[@"noHome",@"invalidHome",@"noHome",@"invalidHome"];
    for (NSUInteger index=0;index<reasons.count;index++) {
        rejected=index%2!=0;
        NSString *token=[NSString stringWithFormat:@"missing-%lu",(unsigned long)index];
        axs_cachekeeper_test_request(folder,token,@"missing.app",NO);
        [service tick];
        NSDictionary *record=axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"missing.app"];
        NSArray *history=record[@"recentScans"];
        axs_cachekeeper_test_check([record[@"token"] isEqual:token] && [record[@"scanProgress"][@"state"] isEqual:@"partial"] &&
            history.count==index+1,"missing home retains one entry per request");
        for (NSUInteger k=0;k<history.count;k++) {
            NSDictionary *diagnostics=history[k][@"scanDiagnostics"];
            axs_cachekeeper_test_check([diagnostics[@"containerState"] isEqual:reasons[k]] && ![diagnostics[@"measurementComplete"] boolValue],
                "missing home keeps the distinct failure reason");
        }
    }
}
// 根路径和构建号都不变。保留旧目录，确保重建的目录有独立身份。
static void axs_cachekeeper_test_reused_path(NSString *base) {
    NSString *folder=[base stringByAppendingPathComponent:@"same-path-records"];
    NSString *home=[base stringByAppendingPathComponent:@"same-path-home"];
    NSString *group=[base stringByAppendingPathComponent:[@"Containers/Shared/AppGroup" stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
    NSString *cache=@"Library/Caches",*shared=@"Group/group.test/Library/Caches";
    axs_cachekeeper_test_directory(folder);
    axs_cachekeeper_test_directory([home stringByAppendingPathComponent:cache]);
    axs_cachekeeper_test_directory([group stringByAppendingPathComponent:cache]);
    AxsCacheKeeperScanService *service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:^NSDictionary *(NSString *bundle) {
        (void)bundle;return @{@"home":[NSURL fileURLWithPath:home],@"groups":@{@"group.test":[NSURL fileURLWithPath:group]}};
    } writer:nil];
    service.installationProvider=^NSDictionary *(NSString *bundle,NSDictionary *prior) {
        (void)bundle;return prior ?: @{@"version":@"1.0",@"build":@"1"};
    };
    NSDictionary *(^scan)(NSString *)=^NSDictionary *(NSString *token) {
        axs_cachekeeper_test_request(folder,token,@"same.app",NO);
        for (int i=0;i<12;i++) {
            [service tick];
            NSDictionary *result=axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"same.app"];
            if ([result[@"token"] isEqual:token] && [result[@"complete"] boolValue]) return result;
        }
        axs_cachekeeper_test_check(NO,"same-path fixture completes");return nil;
    };
    scan(@"first");
    axs_cachekeeper_test_file([home stringByAppendingPathComponent:@"Library/Caches/item"],19);
    NSDictionary *second=scan(@"second");
    axs_cachekeeper_test_check(axs_cachekeeper_comparable_sizes(cache,second[@"recentScans"],second).count==2 &&
        axs_cachekeeper_comparable_sizes(shared,second[@"recentScans"],second).count==2,"same roots keep independent measurements");
    axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:group toPath:[folder stringByAppendingPathComponent:@"old-group"] error:NULL],"hold old group");
    axs_cachekeeper_test_directory([group stringByAppendingPathComponent:cache]);
    NSDictionary *third=scan(@"third");
    axs_cachekeeper_test_check(axs_cachekeeper_comparable_sizes(shared,third[@"recentScans"],third).count==1 &&
        axs_cachekeeper_comparable_sizes(cache,third[@"recentScans"],third).count==3,"same-path group replacement isolates only its history");
    axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:home toPath:[folder stringByAppendingPathComponent:@"old-home"] error:NULL],"hold old home");
    axs_cachekeeper_test_directory([home stringByAppendingPathComponent:cache]);
    NSDictionary *fourth=scan(@"fourth");
    axs_cachekeeper_test_check(![fourth[@"previousRows"] count] && [fourth[@"recentScans"] count]==4 &&
        axs_cachekeeper_comparable_sizes(cache,fourth[@"recentScans"],fourth).count==1 &&
        axs_cachekeeper_comparable_sizes(shared,fourth[@"recentScans"],fourth).count==1,"same-path home replacement isolates every old row");
    NSMutableDictionary *legacy=[fourth mutableCopy];[legacy removeObjectForKey:@"scanRoots"];
    legacy[@"updated"]=[fourth[@"updated"] dateByAddingTimeInterval:-1];
    axs_cachekeeper_test_check(axs_cachekeeper_comparable_sizes(cache,@[legacy],fourth).count==1 &&
        axs_cachekeeper_record_valid(legacy,0) && !axs_cachekeeper_record_valid(@{@"scanRoots":@{@"":@42}},0) &&
        !axs_cachekeeper_record_valid(@{@"scanRoots":@{@"other":[NSData data]}},0),"legacy and invalid root identities never authorize comparisons");
}
int main(int argc, const char **argv) { @autoreleasepool {
    axs_cachekeeper_test_check(argc==2,"fixture argument");NSString *base=[NSString stringWithUTF8String:argv[1]];
    axs_cachekeeper_test_denied_entry(base);
    axs_cachekeeper_test_reused_path(base);
    axs_cachekeeper_test_missing_home_history(base);
    axs_cachekeeper_test_publication_identity(base,YES);
    axs_cachekeeper_test_publication_identity(base,NO);
    NSString *tree=[base stringByAppendingPathComponent:@"tree"];axs_cachekeeper_test_directory(tree);
    unsigned long long expected=0;
    for (NSUInteger i=0;i<60;i++) {NSString *sub=[tree stringByAppendingPathComponent:[NSString stringWithFormat:@"d%lu",(unsigned long)i]];axs_cachekeeper_test_directory(sub);
        for(NSUInteger j=0;j<4;j++){NSUInteger size=i+j+1;axs_cachekeeper_test_file([sub stringByAppendingPathComponent:[NSString stringWithFormat:@"f%lu",(unsigned long)j]],size);expected+=size;}}
    NSString *outside=[base stringByAppendingPathComponent:@"outside"];axs_cachekeeper_test_directory(outside);axs_cachekeeper_test_file([outside stringByAppendingPathComponent:@"secret"],10000);
    axs_cachekeeper_test_check(symlink(outside.fileSystemRepresentation,[tree stringByAppendingPathComponent:@"link"].fileSystemRepresentation)==0,"symlink fixture");
    AxsCacheKeeperScanCursor *cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:64];
    NSUInteger slices=0;while([cursor.state isEqual:@"running"] && slices++<1000) { [cursor advanceEntries:3 seconds:1];axs_cachekeeper_test_check(cursor.openDirectoryCount<=64,"bounded descriptors"); }
    axs_cachekeeper_test_check([cursor.state isEqual:@"complete"] && [cursor.result[@"bytes"] unsignedLongLongValue]==expected,"small slices equal full traversal without symlink escape");
    axs_cachekeeper_test_check(slices>50 && cursor.openDirectoryCount==0,"continued cursor and released descriptors");
    AxsCacheKeeperScanCursor *full=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:64];[full advanceEntries:10000 seconds:10];
    axs_cachekeeper_test_check([full.result[@"bytes"] isEqual:cursor.result[@"bytes"]],"one traversal agrees with repeated small budgets");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:5 depthLimit:64];[cursor advanceEntries:100 seconds:1];
    axs_cachekeeper_test_check([cursor.state isEqual:@"entryLimit"] && ![cursor.result[@"complete"] boolValue] && cursor.openDirectoryCount==0,"entry limit is terminal partial");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:64];[cursor advanceEntries:3 seconds:1];[cursor stopWithState:@"cancelled"];
    NSDictionary *cancelled=cursor.result;[cursor advanceEntries:100 seconds:1];axs_cachekeeper_test_check([cursor.result isEqual:cancelled] && cursor.openDirectoryCount==0,"cancel freezes partial and closes cursor");
    NSString *moving=[base stringByAppendingPathComponent:@"moving"];axs_cachekeeper_test_directory(moving);axs_cachekeeper_test_file([moving stringByAppendingPathComponent:@"x"],7);
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:moving] entryLimit:100 depthLimit:64];
    axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:moving toPath:[moving stringByAppendingString:@"-old"] error:nil],"replace root");axs_cachekeeper_test_directory(moving);[cursor advanceEntries:10 seconds:1];
    axs_cachekeeper_test_check([cursor.state isEqual:@"identityChanged"] && ![cursor.result[@"complete"] boolValue],"replaced root cannot complete");
    NSString *empty=[base stringByAppendingPathComponent:@"empty"];axs_cachekeeper_test_directory(empty);
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:empty] entryLimit:10 depthLimit:64];[cursor advanceEntries:10 seconds:1];axs_cachekeeper_test_check([cursor.state isEqual:@"complete"] && [cursor.result[@"bytes"] unsignedLongLongValue]==0,"empty directory completes");
    NSString *anchored=[base stringByAppendingPathComponent:@"anchored"];axs_cachekeeper_test_directory(anchored);
    axs_cachekeeper_test_file([anchored stringByAppendingPathComponent:@"kept"],7);
    int rootFD=open(anchored.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    axs_cachekeeper_test_check(rootFD>=0,"open anchored root descriptor");
    AxsCacheKeeperScanCursor *anchoredCursor=[[AxsCacheKeeperScanCursor alloc] initWithRootFD:rootFD path:[NSURL fileURLWithPath:anchored] entryLimit:100 depthLimit:64];
    axs_cachekeeper_test_check(anchoredCursor.state && close(rootFD)==0,"cursor duplicates borrowed root descriptor");
    [anchoredCursor advanceEntries:1 seconds:1];
    axs_cachekeeper_test_check([anchoredCursor.state isEqual:@"running"] && [anchoredCursor.result[@"bytes"] unsignedLongLongValue]==7,
        "cursor reads original tree through duplicate after caller closes root descriptor");
    axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:anchored toPath:[anchored stringByAppendingString:@"-old"] error:nil],"move anchored root");
    axs_cachekeeper_test_directory(anchored);axs_cachekeeper_test_file([anchored stringByAppendingPathComponent:@"replacement"],1000);
    [anchoredCursor advanceEntries:100 seconds:1];
    axs_cachekeeper_test_check([anchoredCursor.state isEqual:@"identityChanged"] && ![anchoredCursor.result[@"complete"] boolValue] &&
        [anchoredCursor.result[@"bytes"] unsignedLongLongValue]==7 && anchoredCursor.openDirectoryCount==0,
        "fd cursor never scans replacement path and closes its owned duplicate");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"absent"]] entryLimit:10 depthLimit:64];axs_cachekeeper_test_check([cursor.state isEqual:@"readError"] && ![cursor.result[@"complete"] boolValue],"missing root reports error");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:1];[cursor advanceEntries:10 seconds:1];axs_cachekeeper_test_check([cursor.state isEqual:@"depthLimit"] && cursor.openDirectoryCount==0,"depth limit is partial and releases resources");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:64];[cursor advanceEntries:3 seconds:1];[cursor stopWithState:@"timeLimit"];
    axs_cachekeeper_test_check([cursor.result[@"scanDiagnostics"][@"timeBudgetExceeded"] boolValue] && ![cursor.result[@"complete"] boolValue] && cursor.openDirectoryCount==0,"task time stop is terminal partial");
    int closeError=-1;cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:64];
    axs_cachekeeper_test_check([cursor closeWithErrorCode:&closeError]==0 && closeError==0 && [cursor.state isEqual:@"cancelled"] &&
        ![cursor.result[@"scanDiagnostics"][@"measurementComplete"] boolValue] && cursor.openDirectoryCount==0,
        "explicitly closing a running cursor is cancelled and never complete");
    cursor=[[AxsCacheKeeperScanCursor alloc] initWithRoot:[NSURL fileURLWithPath:tree] entryLimit:10000 depthLimit:64];
    axs_cachekeeper_scan_test_close_error(EIO);
    axs_cachekeeper_test_check([cursor closeWithErrorCode:&closeError]==-1 && closeError==EIO && [cursor.state isEqual:@"readError"] &&
        ![cursor.result[@"complete"] boolValue] && [cursor.result[@"scanDiagnostics"][@"errors"][0][@"stage"] isEqual:@"closeDirectory"] &&
        [cursor.result[@"scanDiagnostics"][@"errors"][0][@"errorCode"] intValue]==EIO && cursor.openDirectoryCount==0,
        "explicit close failure is returned, diagnosed and terminal");
    NSString *wide=[base stringByAppendingPathComponent:@"wide"];axs_cachekeeper_test_directory(wide);
    for(NSUInteger i=0;i<270;i++) axs_cachekeeper_test_directory([wide stringByAppendingPathComponent:[NSString stringWithFormat:@"d%lu",(unsigned long)i]]);
    NSDictionary *discovery=nil;NSArray *targets=axs_cachekeeper_bounded_scan_targets([NSURL fileURLWithPath:wide],@{},NO,&discovery);
    axs_cachekeeper_test_check(targets.count<=256 && ![discovery[@"discoveryComplete"] boolValue] && ![discovery[@"measurementComplete"] boolValue],"wide discovery bounded and explicitly partial");
    axs_cachekeeper_test_check(axs_cachekeeper_record_valid(@{@"rows":@[],@"updated":NSDate.date},0),"old receipts remain valid without progress");
    NSString *home=[base stringByAppendingPathComponent:@"home"];axs_cachekeeper_test_directory([home stringByAppendingPathComponent:@"Library/Caches"]);
    for(NSUInteger i=0;i<1600;i++) axs_cachekeeper_test_file([home stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Caches/f%lu",(unsigned long)i]],1);
    NSString *small=[base stringByAppendingPathComponent:@"small"];axs_cachekeeper_test_directory([small stringByAppendingPathComponent:@"Library/Caches"]);axs_cachekeeper_test_file([small stringByAppendingPathComponent:@"Library/Caches/x"],5);
    __block NSString *resolved=home;
    NSDictionary *(^resolver)(NSString *)=^NSDictionary *(NSString *bundle){return @{@"home":[NSURL fileURLWithPath:[bundle isEqual:@"small.app"] ? small : resolved],@"groups":@{}};};
    // 未开启管理也能检测。安装只在开始和终态核一次，内部指纹不能进入 plist。
    axs_cachekeeper_test_check(!axs_cachekeeper_record_valid(@{@"scanRelease":@{@"version":@"1",@"build":@"2",@"fingerprint":@"private"}},0) &&
        !axs_cachekeeper_record_valid(@{@"scanRelease":@{@"version":@"1"}},0) &&
        !axs_cachekeeper_record_valid(@{@"scanRelease":@[@"1",@"2"]},0) &&
        axs_cachekeeper_record_valid(@{@"scanRelease":@{}},0),"saved scan release accepts only version and build or explicit unknown");
    NSString *upgrade=[base stringByAppendingPathComponent:@"upgrade"];axs_cachekeeper_test_directory(upgrade);
    __block NSDictionary *installed=@{@"version":@"1.0",@"build":@"11",@"installationState":@"verified",@"fingerprint":@"private-id"};
    AxsCacheKeeperScanService *checkRelease=[[AxsCacheKeeperScanService alloc] initWithFolder:upgrade resolver:resolver writer:nil];
    checkRelease.serviceVersion=@"0.7.2-300.1";
    __block NSUInteger checks=0;
    checkRelease.installationProvider=^NSDictionary *(NSString *bundle,NSDictionary *previous) {
        (void)bundle;checks++;return !previous || previous==installed ? installed : nil;
    };
    axs_cachekeeper_test_request(upgrade,@"before",@"small.app",NO);[checkRelease tick];
    NSDictionary *beforeRelease=axs_cachekeeper_test_read(upgrade,@"scan.plist");
    axs_cachekeeper_test_check([beforeRelease[@"scanServiceVersion"] isEqual:checkRelease.serviceVersion] &&
        [beforeRelease isEqual:axs_cachekeeper_test_read(upgrade,@"snapshots.plist")[@"small.app"]],"single receipt and history bind the same service version");
    axs_cachekeeper_test_check(checks==2 && [beforeRelease[@"scanRelease"] isEqual:@{@"version":@"1.0",@"build":@"11"}] &&
        [[beforeRelease[@"recentScans"] lastObject][@"scanRelease"] isEqual:beforeRelease[@"scanRelease"]] &&
        ![beforeRelease.description containsString:@"private-id"],"disabled scan binds public release only");
    axs_cachekeeper_test_request(upgrade,@"updating",@"large.app",NO);[checkRelease tick];
    installed=@{@"version":@"1.0",@"build":@"12",@"installationState":@"verified"};
    NSTimeInterval upgradeDeadline=NSProcessInfo.processInfo.systemUptime+10;
    while (NSProcessInfo.processInfo.systemUptime<upgradeDeadline && [checkRelease tick]) {}
    NSDictionary *interrupted=axs_cachekeeper_test_read(upgrade,@"scan.plist");
    axs_cachekeeper_test_check(checks==4 && [interrupted[@"scanProgress"][@"state"] isEqual:@"identityChanged"] &&
        [interrupted[@"complete"] isEqual:@NO],"upgrade during traversal invalidates terminal sample");
    axs_cachekeeper_test_request(upgrade,@"after",@"small.app",NO);[checkRelease tick];
    NSDictionary *afterRelease=axs_cachekeeper_test_read(upgrade,@"snapshots.plist")[@"small.app"];
    axs_cachekeeper_test_check([afterRelease[@"scanRelease"][@"build"] isEqual:@"12"] && ![afterRelease[@"previousRows"] count] &&
        [afterRelease[@"recentScans"] count]==2,"upgraded build keeps history without borrowing old rows");
    installed=nil;
    axs_cachekeeper_test_request(upgrade,@"unknown",@"small.app",NO);[checkRelease tick];
    NSDictionary *unbound=axs_cachekeeper_test_read(upgrade,@"scan.plist");
    axs_cachekeeper_test_check([unbound[@"scanRelease"] isEqual:@{}] && [unbound[@"complete"] isEqual:@YES] &&
        ![unbound[@"previousRows"] count],"unknown version retains independent capacity only");
    NSString *folder=[base stringByAppendingPathComponent:@"service"];axs_cachekeeper_test_directory(folder);
    AxsCacheKeeperScanService *service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:resolver writer:nil];
    __block NSUInteger accepted=0;service.acceptedRequest=^(NSString *bundle,BOOL diagnostic){(void)bundle;if(!diagnostic) accepted++;};
    axs_cachekeeper_test_request(folder,@"one",@"large.app",NO);[service tick];NSDictionary *first=axs_cachekeeper_test_read(folder,@"scan.plist");
    axs_cachekeeper_test_check([first isEqual:axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"large.app"]],"single receipt retains the exact saved snapshot including subsecond time");
    axs_cachekeeper_test_check(accepted==1,"ordinary request acceptance notified once");[service tick];axs_cachekeeper_test_check(accepted==1,"continuation does not refresh process policy");
    axs_cachekeeper_test_check([first[@"scanProgress"][@"state"] isEqual:@"running"] && ![first[@"complete"] boolValue],"first partial receipt remains running");
    axs_cachekeeper_test_request(folder,@"two",@"large.app",NO);[service tick];axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"scan.plist")[@"token"] isEqual:@"two"],"replacement request never publishes old generation");
    axs_cachekeeper_test_request(folder,@"two",@"large.app",YES);[service tick];axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"cancelled"],"cancel request publishes explicit terminal");
    axs_cachekeeper_test_request(folder,@"identity",@"large.app",NO);[service tick];resolved=small;[service tick];axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"identityChanged"],"container replacement stops prior bytes");resolved=home;
    axs_cachekeeper_test_request(folder,@"identity",@"small.app",NO);[service tick];
    NSDictionary *sameToken=axs_cachekeeper_test_read(folder,@"scan.plist");
    axs_cachekeeper_test_check([sameToken[@"bundle"] isEqual:@"small.app"] && [sameToken[@"complete"] boolValue],"same token in another app is a separate request");
    service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:resolver writer:nil];
    axs_cachekeeper_test_request(folder,@"identity",@"large.app",NO);[service tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"scan.plist")[@"bundle"] isEqual:@"large.app"],"recovery deduplicates by app and token");
    NSString *priorVersion=@"0.7.2-272.1";
    service.serviceVersion=priorVersion;
    axs_cachekeeper_test_request(folder,@"restart",@"large.app",NO);[service tick];service=nil;
    NSDictionary *oldBatch=@{@"token":@"earlier",@"remaining":@[@"large.app"],@"total":@1,@"completed":@0,
                             @"scanState":@"running",@"scanServiceVersion":priorVersion};
    axs_cachekeeper_test_check([oldBatch writeToFile:[folder stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"persist earlier batch");
    service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:resolver writer:nil];
    service.serviceVersion=@"0.7.2-300.1";[service tick];
    NSDictionary *recovered=axs_cachekeeper_test_read(folder,@"scan.plist"),*recoveredBatch=axs_cachekeeper_test_read(folder,@"batch.plist");
    axs_cachekeeper_test_check([recovered[@"scanProgress"][@"state"] isEqual:@"interrupted"] &&
        [recovered[@"scanServiceVersion"] isEqual:priorVersion] &&
        [axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"large.app"][@"scanServiceVersion"] isEqual:priorVersion],
        "restart invalidates persisted running cursor without attributing its results to the new service");
    axs_cachekeeper_test_check([recoveredBatch[@"scanState"] isEqual:@"interrupted"] &&
        [recoveredBatch[@"scanServiceVersion"] isEqual:priorVersion],"restart preserves the interrupted batch producer");
    __block BOOL failHistory=YES;
    service=[[AxsCacheKeeperScanService alloc] initWithFolder:folder resolver:resolver writer:^BOOL(NSDictionary *record,NSString *path){if(failHistory && [path.lastPathComponent isEqual:@"snapshots.plist"]) return NO;return [record writeToFile:path atomically:YES];}];
    axs_cachekeeper_test_request(folder,@"save",@"large.app",NO);[service tick];axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"saveFailed"],"save failure never becomes complete");
    failHistory=NO;[service tick];axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"saveFailed"],"save retry does not restart traversal");
    NSDictionary *batch=@{@"token":@"batch",@"remaining":@[@"large.app",@"small.app"],@"total":@2,@"completed":@0};axs_cachekeeper_test_check([batch writeToFile:[folder stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"batch request");
    for(NSUInteger i=0;i<3;i++) [service tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"small.app"][@"scanProgress"][@"state"] isEqual:@"complete"],"small batch member completes while large task remains active");
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"batch.plist")[@"completed"] unsignedIntegerValue]==1,"batch completed counts terminal members only");
    axs_cachekeeper_test_wait_batch(service,folder);
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(folder,@"batch.plist")[@"completed"] unsignedIntegerValue]==2,"batch finishes continued large task");
    NSDictionary *completed=axs_cachekeeper_test_read(folder,@"snapshots.plist")[@"large.app"];
    // XML fixture receipts round dates to seconds; distinguish rounds by real file changes.
    axs_cachekeeper_test_file([home stringByAppendingPathComponent:@"Library/Caches/history-new-entry"],9);
    axs_cachekeeper_test_request(folder,@"history",@"large.app",NO);[service tick];
    NSDictionary *partial=axs_cachekeeper_test_read(folder,@"scan.plist");
    axs_cachekeeper_test_check([partial[@"previousRows"] isEqual:completed[@"rows"]],"first slice keeps pre-task history");
    NSArray *recent=partial[@"recentScans"];
    axs_cachekeeper_test_check([recent isEqual:completed[@"recentScans"]],"running continuation keeps only previously completed history");
    id previousHistoryTail=recent.lastObject;
    NSTimeInterval historyDeadline=NSProcessInfo.processInfo.systemUptime+20;
    NSUInteger historyTicks=0;
    while([axs_cachekeeper_test_read(folder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"running"] &&
          NSProcessInfo.processInfo.systemUptime<historyDeadline) {
        [service tick];historyTicks++;
    }
    NSDictionary *finished=axs_cachekeeper_test_read(folder,@"scan.plist");
    axs_cachekeeper_test_check(historyTicks>0 && [finished[@"scanProgress"][@"state"] isEqual:@"complete"] &&
        [finished[@"complete"] boolValue],"large real scan completes within its bounded fixture deadline");
    NSArray *finishedHistory=finished[@"recentScans"];
    axs_cachekeeper_test_check(![finished[@"rows"] isEqual:completed[@"rows"]],
        "new history round measures the newly created cache file");
    NSUInteger retainedCount=MIN((NSUInteger)3,recent.count);
    axs_cachekeeper_test_check(finishedHistory.count==MIN((NSUInteger)4,recent.count+1) &&
        [[finishedHistory subarrayWithRange:NSMakeRange(0,retainedCount)]
            isEqual:[recent subarrayWithRange:NSMakeRange(recent.count-retainedCount,retainedCount)]] &&
        ![finishedHistory.lastObject isEqual:previousHistoryTail] &&
        [finishedHistory.lastObject[@"updated"] isEqual:finished[@"updated"]] &&
        [finishedHistory.lastObject[@"rows"] isEqual:finished[@"rows"]] &&
        [[[finished[@"recentScans"] lastObject][@"scanDiagnosticsState"] description] isEqual:@"available"] &&
        [finished[@"previousRows"] isEqual:completed[@"rows"]],"terminal completion appends one real history observation");
    NSMutableDictionary *privateProgress=[finished[@"scanProgress"] mutableCopy];privateProgress[@"privatePath"]=@"/private/secret";
    axs_cachekeeper_test_check(!axs_cachekeeper_scan_progress_projection(privateProgress)[@"privatePath"],"progress projection removes unknown private fields");
    NSMutableDictionary *malformed=[finished mutableCopy];[malformed removeObjectForKey:@"scanDiagnostics"];
    axs_cachekeeper_test_check(!axs_cachekeeper_record_valid(malformed,0),"progress without diagnostics rejected");
    NSString *receiptFailure=[base stringByAppendingPathComponent:@"receipt-failure"];axs_cachekeeper_test_directory(receiptFailure);
    __block BOOL failReceipt=YES;
    AxsCacheKeeperScanService *failure=[[AxsCacheKeeperScanService alloc] initWithFolder:receiptFailure resolver:resolver writer:^BOOL(NSDictionary *record,NSString *path){if(failReceipt && [path.lastPathComponent isEqual:@"scan.plist"]) return NO;return [record writeToFile:path atomically:YES];}];
    axs_cachekeeper_test_request(receiptFailure,@"unwritable",@"small.app",NO);[failure tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(receiptFailure,@"snapshots.plist")[@"small.app"][@"scanProgress"][@"state"] isEqual:@"saveFailed"],"receipt write failure visible in history and never complete");
    failReceipt=NO;[failure tick];axs_cachekeeper_test_check([axs_cachekeeper_test_read(receiptFailure,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"saveFailed"],"receipt retry remains failed without rescan");
    NSString *batchFailure=[base stringByAppendingPathComponent:@"batch-failure"];axs_cachekeeper_test_directory(batchFailure);
    __block NSUInteger writes=0;__block NSUInteger resolvedCount=0;
    failure=[[AxsCacheKeeperScanService alloc] initWithFolder:batchFailure resolver:^NSDictionary *(NSString *bundle){resolvedCount++;return resolver(bundle);} writer:^BOOL(NSDictionary *record,NSString *path){if([path.lastPathComponent isEqual:@"batch.plist"] && [record[@"completed"] unsignedIntegerValue]==1 && writes++==0) return NO;return [record writeToFile:path atomically:YES];}];
    axs_cachekeeper_test_check([@{@"token":@"retry",@"remaining":@[@"small.app"],@"total":@1,@"completed":@0} writeToFile:[batchFailure stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"batch retry fixture");
    [failure tick];NSUInteger before=resolvedCount;[failure tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(batchFailure,@"batch.plist")[@"completed"] unsignedIntegerValue]==1 && resolvedCount==before,"batch progress retry does not enumerate again");
    axs_cachekeeper_test_check([@{@"token":@"cancel-batch",@"remaining":@[@"large.app"],@"total":@1,@"completed":@0} writeToFile:[batchFailure stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"batch cancel fixture");[failure tick];
    NSMutableDictionary *stop=[axs_cachekeeper_test_read(batchFailure,@"batch.plist") mutableCopy];stop[@"cancel"]=@YES;axs_cachekeeper_test_check([stop writeToFile:[batchFailure stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"batch stop write");[failure tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(batchFailure,@"batch.plist")[@"completed"] unsignedIntegerValue]==0 && [axs_cachekeeper_test_read(batchFailure,@"batch.plist")[@"scanState"] isEqual:@"cancelled"],"batch cancel does not count partial as completed");
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(batchFailure,@"snapshots.plist")[@"large.app"][@"scanProgress"][@"state"] isEqual:@"cancelled"],"batch cancel freezes task");
    axs_cachekeeper_test_check([@{@"token":@"old-batch",@"remaining":@[@"large.app"],@"total":@1,@"completed":@0} writeToFile:[batchFailure stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"old batch");[failure tick];
    axs_cachekeeper_test_check([@{@"token":@"new-batch",@"remaining":@[@"small.app"],@"total":@1,@"completed":@0} writeToFile:[batchFailure stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"new batch");[failure tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(batchFailure,@"batch.plist")[@"token"] isEqual:@"new-batch"] && [axs_cachekeeper_test_read(batchFailure,@"snapshots.plist")[@"large.app"][@"scanProgress"][@"state"] isEqual:@"superseded"],"batch token replacement retires old task");
    axs_cachekeeper_test_check(axs_cachekeeper_records_valid(axs_cachekeeper_test_read(folder,@"snapshots.plist"),@"snapshots.plist"),"real persisted records validate");
    // Deterministic review regressions: actual plist writes and real directories,
    // with only failure/time/scheduling boundaries injected.
    NSString *pendingFolder=[base stringByAppendingPathComponent:@"pending-cancel"];axs_cachekeeper_test_directory(pendingFolder);
    __block BOOL rejectProgress=YES;
    AxsCacheKeeperScanService *pendingService=[[AxsCacheKeeperScanService alloc] initWithFolder:pendingFolder resolver:resolver writer:^BOOL(NSDictionary *record,NSString *path){
        if(rejectProgress && [path.lastPathComponent isEqual:@"batch.plist"] && [record[@"completed"] unsignedIntegerValue]) return NO;
        return [record writeToFile:path atomically:YES];
    }];
    axs_cachekeeper_test_check([@{@"token":@"pending",@"remaining":@[@"small.app",@"large.app"],@"total":@2,@"completed":@0} writeToFile:[pendingFolder stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"pending cancel setup");
    [pendingService tick];
    NSMutableDictionary *pendingStop=[axs_cachekeeper_test_read(pendingFolder,@"batch.plist") mutableCopy];pendingStop[@"cancel"]=@YES;
    axs_cachekeeper_test_check([pendingStop writeToFile:[pendingFolder stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"pending cancel request");
    rejectProgress=NO;[pendingService tick];NSDictionary *stoppedBatch=axs_cachekeeper_test_read(pendingFolder,@"batch.plist");
    axs_cachekeeper_test_check([stoppedBatch[@"cancel"] boolValue] && [stoppedBatch[@"scanState"] isEqual:@"cancelled"] && [stoppedBatch[@"completed"] unsignedIntegerValue]==1,"pending progress preserves later cancel and acknowledged completion");
    NSDictionary *stoppedLarge=axs_cachekeeper_test_read(pendingFolder,@"snapshots.plist")[@"large.app"];
    axs_cachekeeper_test_check([stoppedLarge[@"scanProgress"][@"state"] isEqual:@"cancelled"] && [stoppedLarge[@"scanProgress"][@"entriesVisited"] unsignedIntegerValue]==0,"remaining member never advances after pending cancel");

    NSString *blockedFolder=[base stringByAppendingPathComponent:@"blocked-batch"];axs_cachekeeper_test_directory(blockedFolder);
    AxsCacheKeeperScanService *blocked=[[AxsCacheKeeperScanService alloc] initWithFolder:blockedFolder resolver:resolver writer:^BOOL(NSDictionary *record,NSString *path){
        if([path.lastPathComponent isEqual:@"batch.plist"]) return NO;
        return [record writeToFile:path atomically:YES];
    }];
    axs_cachekeeper_test_check([@{@"token":@"blocked",@"remaining":@[@"large.app"],@"total":@1,@"completed":@0} writeToFile:[blockedFolder stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"blocked batch setup");
    [blocked tick];axs_cachekeeper_test_request(blockedFolder,@"independent",@"small.app",NO);[blocked tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(blockedFolder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"complete"],"permanent batch save failure cannot starve single completion");
    axs_cachekeeper_test_request(blockedFolder,@"cancel-independent",@"other.large",NO);[blocked tick];
    axs_cachekeeper_test_request(blockedFolder,@"cancel-independent",@"other.large",YES);[blocked tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(blockedFolder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"cancelled"],"permanent batch save failure cannot starve single cancellation");

    Method advanceMethod=class_getInstanceMethod(AxsCacheKeeperScanCursor.class,@selector(advanceEntries:seconds:));
    axs_cachekeeper_test_check(advanceMethod!=NULL,"actual cursor quantum method exists");
    axs_cachekeeper_test_cursor_advance=method_setImplementation(advanceMethod,(IMP)axs_cachekeeper_test_short_slice);
    for(NSUInteger variant=0;variant<3;variant++) {
        NSString *overlap=[base stringByAppendingPathComponent:[NSString stringWithFormat:@"overlap-%lu",(unsigned long)variant]];axs_cachekeeper_test_directory(overlap);
        __block BOOL rejectRetire=variant==2;
        AxsCacheKeeperScanService *overlapService=[[AxsCacheKeeperScanService alloc] initWithFolder:overlap resolver:resolver writer:^BOOL(NSDictionary *record,NSString *path){
            if(rejectRetire && [path.lastPathComponent isEqual:@"snapshots.plist"] && [record[@"large.app"][@"scanProgress"][@"state"] isEqual:@"superseded"]) return NO;
            return [record writeToFile:path atomically:YES];
        }];
        NSDictionary *overlapBatch=@{@"token":@"overlap-batch",@"remaining":@[@"large.app"],@"total":@1,@"completed":@0};
        if(variant==2) {axs_cachekeeper_test_check([overlapBatch writeToFile:[overlap stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"existing batch setup");[overlapService tick];}
        axs_cachekeeper_test_request(overlap,@"overlap-single",@"large.app",NO);
        if(variant==1) [overlapService tick];
        axs_cachekeeper_test_check([overlapBatch writeToFile:[overlap stringByAppendingPathComponent:@"batch.plist"] atomically:YES],"overlap request");[overlapService tick];
        axs_cachekeeper_test_check([axs_cachekeeper_test_read(overlap,@"batch.plist")[@"completed"] unsignedIntegerValue]==0,"overlap has no phantom batch completion");
        axs_cachekeeper_test_check([axs_cachekeeper_test_read(overlap,@"snapshots.plist")[@"large.app"][@"token"] isEqual:@"overlap-single"],"deferred batch never overwrites active single");
        rejectRetire=NO;
        NSUInteger overlapTicks=axs_cachekeeper_test_wait_batch(overlapService,overlap);
        NSDictionary *overlapResult=axs_cachekeeper_test_read(overlap,@"batch.plist");
        NSDictionary *overlapHistory=axs_cachekeeper_test_read(overlap,@"snapshots.plist")[@"large.app"];
        fprintf(stdout,"INFO: scan overlap variant=%lu ticks=%lu completed=%lu remaining=%lu state=%s\n",(unsigned long)variant,(unsigned long)overlapTicks,
            (unsigned long)[overlapResult[@"completed"] unsignedIntegerValue],(unsigned long)[overlapResult[@"remaining"] count],
            [overlapHistory[@"scanProgress"][@"state"] UTF8String] ?: "absent");
        axs_cachekeeper_test_check(overlapTicks>30,"deferred work survives smaller real cursor quanta beyond the old tick cap");
        axs_cachekeeper_test_check([overlapResult[@"token"] isEqual:@"overlap-batch"] && [overlapResult[@"scanState"] isEqual:@"complete"] &&
            [overlapResult[@"remaining"] isKindOfClass:NSArray.class] && [overlapResult[@"completed"] unsignedIntegerValue]==1 && ![overlapResult[@"remaining"] count] &&
            [overlapHistory[@"token"] isEqual:@"overlap-batch"] &&
            [overlapHistory[@"scanProgress"][@"state"] isEqual:@"complete"],"deferred batch completion has matching durable terminal");
    }
    method_setImplementation(advanceMethod,axs_cachekeeper_test_cursor_advance);
    NSString *timed=[base stringByAppendingPathComponent:@"time-gate"];axs_cachekeeper_test_directory(timed);
    __block NSTimeInterval now=1000;
    AxsCacheKeeperScanService *timedService=[[AxsCacheKeeperScanService alloc] initWithFolder:timed resolver:resolver writer:nil];
    timedService.axs_cachekeeper_clock=^NSTimeInterval{return now;};
    axs_cachekeeper_test_request(timed,@"time",@"large.app",NO);[timedService tick];now=1301;[timedService tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(timed,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"timeLimit"] && ![axs_cachekeeper_test_read(timed,@"scan.plist")[@"complete"] boolValue],"service enforces 300-second gate using injected monotonic clock");

    for(NSUInteger mutation=0;mutation<3;mutation++) {
        NSString *changing=[base stringByAppendingPathComponent:[NSString stringWithFormat:@"discovery-%lu",(unsigned long)mutation]];
        NSString *library=[changing stringByAppendingPathComponent:@"Library"];axs_cachekeeper_test_directory([library stringByAppendingPathComponent:@"Caches"]);
        __block BOOL injected=NO;NSDictionary *changedDiagnostics=nil;
        NSArray *changedTargets=axs_cachekeeper_bounded_scan_targets_dependencies([NSURL fileURLWithPath:changing],@{},NO,&changedDiagnostics,^(NSString *stage,NSURL *root){
            (void)stage;if(injected || ![root.lastPathComponent isEqual:@"Library"]) return;injected=YES;
            if(mutation==0) {axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:library toPath:[library stringByAppendingString:@"-old"] error:nil],"replace Library during discovery");axs_cachekeeper_test_directory([library stringByAppendingPathComponent:@"Caches"]);}
            if(mutation<2) axs_cachekeeper_test_directory([library stringByAppendingPathComponent:@"Additional"]);
            else axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:[library stringByAppendingPathComponent:@"Caches"] toPath:[changing stringByAppendingPathComponent:@"removed"] error:nil],"remove discovered entry");
        });
        axs_cachekeeper_test_check(injected && changedTargets.count>0 && ![changedDiagnostics[@"discoveryComplete"] boolValue],"Library replacement or entry mutation invalidates discovery");
    }
    NSString *handoff=[base stringByAppendingPathComponent:@"handoff-home"];NSString *handoffLibrary=[handoff stringByAppendingPathComponent:@"Library"];
    axs_cachekeeper_test_directory([handoffLibrary stringByAppendingPathComponent:@"Caches"]);
    NSString *handoffFolder=[base stringByAppendingPathComponent:@"handoff-service"];axs_cachekeeper_test_directory(handoffFolder);
    AxsCacheKeeperScanService *handoffService=[[AxsCacheKeeperScanService alloc] initWithFolder:handoffFolder resolver:^NSDictionary *(NSString *bundle){(void)bundle;return @{@"home":[NSURL fileURLWithPath:handoff],@"groups":@{}};} writer:nil];
    handoffService.acceptedRequest=^(NSString *bundle,BOOL diagnostic){(void)bundle;(void)diagnostic;
        axs_cachekeeper_test_check([NSFileManager.defaultManager moveItemAtPath:handoffLibrary toPath:[handoffLibrary stringByAppendingString:@"-old"] error:nil],"replace Library after discovery");
        axs_cachekeeper_test_directory([handoffLibrary stringByAppendingPathComponent:@"Caches"]);axs_cachekeeper_test_directory([handoffLibrary stringByAppendingPathComponent:@"Additional"]);
    };
    axs_cachekeeper_test_request(handoffFolder,@"handoff",@"large.app",NO);[handoffService tick];
    axs_cachekeeper_test_check([axs_cachekeeper_test_read(handoffFolder,@"scan.plist")[@"scanProgress"][@"state"] isEqual:@"identityChanged"] && ![axs_cachekeeper_test_read(handoffFolder,@"scan.plist")[@"complete"] boolValue],"discovery identity is never resampled from replacement tree");
    puts("PASS: scan cursor continuation, identity, errors, limits, cancellation, restart, save failure and fair batch behavior");return 0;
} }
