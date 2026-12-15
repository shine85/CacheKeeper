#import "AxsCacheKeeperVerificationSession.h"
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <math.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>

extern char **environ;
static const NSUInteger AxsCacheKeeperSessionResultLimit=256*1024;

static BOOL axs_cachekeeper_session_path_valid(NSString *path) {
    return [path isKindOfClass:NSString.class] && path.isAbsolutePath &&
        [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound &&
        ![path.pathComponents containsObject:@".."] && ![path.pathComponents containsObject:@"."];
}
static int axs_cachekeeper_session_open_directory(NSString *path) {
    if(!axs_cachekeeper_session_path_valid(path)){errno=EINVAL;return -1;}
    int current=open("/",O_RDONLY|O_DIRECTORY|O_CLOEXEC);if(current<0)return -1;
    NSUInteger index=0;
    for(NSString *part in path.pathComponents){
        if([part isEqual:@"/"])continue;
        int next=openat(current,part.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        // Only Darwin's system aliases are canonicalized; user-created links fail.
        if(next<0 && index==0 && [@[@"var",@"tmp",@"etc"] containsObject:part]){
            NSString *alias=[@"/" stringByAppendingString:part];char resolved[PATH_MAX];
            struct stat metadata;
            if(!lstat(alias.fileSystemRepresentation,&metadata) && S_ISLNK(metadata.st_mode) &&
                realpath(alias.fileSystemRepresentation,resolved))
                next=open(resolved,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        }
        int code=errno;close(current);if(next<0){errno=code;return -1;}current=next;index++;
    }
    return current;
}
static BOOL axs_cachekeeper_session_same_directory(NSString *path,struct stat original) {
    int fd=axs_cachekeeper_session_open_directory(path);if(fd<0)return NO;struct stat current;
    BOOL same=!fstat(fd,&current) && current.st_dev==original.st_dev && current.st_ino==original.st_ino;
    close(fd);return same;
}
static NSDictionary *axs_cachekeeper_session_identity(struct stat metadata) {
    return @{@"device":@((uint64_t)metadata.st_dev),@"inode":@((uint64_t)metadata.st_ino),
        @"mode":@((uint64_t)metadata.st_mode),@"owner":@((uint64_t)metadata.st_uid),@"links":@((uint64_t)metadata.st_nlink)};
}
static BOOL axs_cachekeeper_session_matches(struct stat metadata,NSDictionary *identity) {
    return [identity[@"device"] unsignedLongLongValue]==(uint64_t)metadata.st_dev &&
        [identity[@"inode"] unsignedLongLongValue]==(uint64_t)metadata.st_ino &&
        [identity[@"mode"] unsignedLongLongValue]==(uint64_t)metadata.st_mode &&
        [identity[@"owner"] unsignedLongLongValue]==(uint64_t)metadata.st_uid &&
        (S_ISDIR(metadata.st_mode) || [identity[@"links"] unsignedLongLongValue]==(uint64_t)metadata.st_nlink);
}
static BOOL axs_cachekeeper_session_cleanup_inventory(int directory,NSArray *parents,NSArray *ancestorIdentities,
    NSMutableArray *nodes,NSUInteger depth) {
    if(depth>16 || nodes.count>4096)return NO;
    int duplicate=dup(directory);if(duplicate<0)return NO;DIR *stream=fdopendir(duplicate);
    if(!stream){close(duplicate);return NO;}
    NSSet *top=[NSSet setWithArray:@[@"owner.json",@"control-request",@"control-task",@"main-request",@"main-task",@"shared",
        @"phase-control-producer.json",@"phase-control-verifier.json",@"phase-producer.json",@"phase-verifier.json"]];
    BOOL ok=YES;
    for(;;){
        errno=0;struct dirent *entry=readdir(stream);if(!entry){if(errno)ok=NO;break;}
        if(!strcmp(entry->d_name,".") || !strcmp(entry->d_name,".."))continue;
        NSString *name=[NSString stringWithUTF8String:entry->d_name];struct stat metadata;
        if(!name || (!depth && ![top containsObject:name]) || fstatat(directory,entry->d_name,&metadata,AT_SYMLINK_NOFOLLOW) ||
            metadata.st_uid!=geteuid() || (metadata.st_mode&0022) ||
            (!S_ISDIR(metadata.st_mode) && (!S_ISREG(metadata.st_mode) || metadata.st_nlink!=1))){ok=NO;break;}
        NSArray *path=[parents arrayByAddingObject:name];
        if(S_ISDIR(metadata.st_mode)){
            if((metadata.st_mode&0700)!=0700){ok=NO;break;}
            int child=openat(directory,entry->d_name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);struct stat opened;
            if(child<0){ok=NO;break;}
            ok=!fstat(child,&opened) && axs_cachekeeper_session_matches(opened,axs_cachekeeper_session_identity(metadata)) &&
                axs_cachekeeper_session_cleanup_inventory(child,path,
                    [ancestorIdentities arrayByAddingObject:axs_cachekeeper_session_identity(metadata)],nodes,depth+1);
            close(child);if(!ok)break;
        }
        [nodes addObject:@{@"components":path,@"identity":axs_cachekeeper_session_identity(metadata),
            @"ancestorIdentities":ancestorIdentities}];
        if(nodes.count>4096){ok=NO;break;}
    }
    closedir(stream);return ok;
}
static BOOL axs_cachekeeper_session_cleanup(int parent,NSString *reportDirectory,struct stat parentIdentity,
    NSMutableArray *fixtures,NSArray *identities,BOOL *removedAny) {
    NSMutableArray *inventories=[NSMutableArray array];
    // Validate every tree before the first deletion, so an unsafe second tree
    // does not cause a partially cleaned first tree.
    for(NSUInteger i=0;i<fixtures.count;i++){
        NSString *name=fixtures[i][@"relativePath"];struct stat metadata;
        int root=openat(parent,name.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        if(root<0)return NO;
        NSMutableArray *nodes=[NSMutableArray array];
        BOOL safe=!fstat(root,&metadata) && axs_cachekeeper_session_matches(metadata,identities[i]) &&
            axs_cachekeeper_session_same_directory(reportDirectory,parentIdentity) &&
            axs_cachekeeper_session_cleanup_inventory(root,@[],@[],nodes,0);
        close(root);if(!safe)return NO;[inventories addObject:nodes];
    }
    for(NSUInteger i=0;i<fixtures.count;i++){
        NSMutableDictionary *fixture=fixtures[i];NSString *name=fixture[@"relativePath"];struct stat metadata;
        int root=openat(parent,name.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        if(root<0)return NO;
        BOOL ok=!fstat(root,&metadata) && axs_cachekeeper_session_matches(metadata,identities[i]) &&
            axs_cachekeeper_session_same_directory(reportDirectory,parentIdentity);
        for(NSDictionary *node in inventories[i]){
            if(!ok)break;
            if(!axs_cachekeeper_session_same_directory(reportDirectory,parentIdentity) ||
                fstatat(parent,name.fileSystemRepresentation,&metadata,AT_SYMLINK_NOFOLLOW) ||
                !axs_cachekeeper_session_matches(metadata,identities[i])){ok=NO;break;}
            NSArray *parts=node[@"components"];int owner=dup(root);
            if(owner<0){ok=NO;break;}
            for(NSUInteger j=0;j+1<parts.count;j++){
                int next=openat(owner,[parts[j] fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
                close(owner);owner=next;if(owner<0)break;
                struct stat ancestorMetadata;
                NSArray *ancestorIdentities=node[@"ancestorIdentities"];
                if(j>=ancestorIdentities.count || fstat(owner,&ancestorMetadata) ||
                    !axs_cachekeeper_session_matches(ancestorMetadata,ancestorIdentities[j])){
                    close(owner);owner=-1;break;
                }
            }
            if(owner<0){ok=NO;break;}
            const char *leaf=[parts.lastObject fileSystemRepresentation];
            ok=!fstatat(owner,leaf,&metadata,AT_SYMLINK_NOFOLLOW) && axs_cachekeeper_session_matches(metadata,node[@"identity"]);
            if(ok){ok=!unlinkat(owner,leaf,S_ISDIR(metadata.st_mode) ? AT_REMOVEDIR : 0);if(ok)*removedAny=YES;}
            close(owner);
        }
        close(root);
        if(ok)ok=!fstatat(parent,name.fileSystemRepresentation,&metadata,AT_SYMLINK_NOFOLLOW) &&
            axs_cachekeeper_session_matches(metadata,identities[i]) && !unlinkat(parent,name.fileSystemRepresentation,AT_REMOVEDIR);
        if(!ok)return NO;*removedAny=YES;fixture[@"retained"]=@NO;fixture[@"cleanupState"]=@"removed";
    }
    return YES;
}
static NSDictionary *axs_cachekeeper_session_read_result(int directory,NSString *name,NSString **reason) {
    int fd=openat(directory,name.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    if(fd<0){*reason=errno==ENOENT ? @"resultMissing" : @"resultUnsafeFile";return nil;}
    struct stat metadata;
    if(fstat(fd,&metadata) || !S_ISREG(metadata.st_mode) || metadata.st_uid!=geteuid() || metadata.st_nlink!=1){
        close(fd);*reason=@"resultUnsafeFile";return nil;
    }
    if(metadata.st_size<=0 || (uint64_t)metadata.st_size>AxsCacheKeeperSessionResultLimit){
        close(fd);*reason=metadata.st_size<=0 ? @"resultInvalidJSON" : @"resultTooLarge";return nil;
    }
    NSMutableData *data=[NSMutableData dataWithLength:(NSUInteger)metadata.st_size];NSUInteger offset=0;
    while(offset<data.length){ssize_t count=read(fd,(char *)data.mutableBytes+offset,data.length-offset);
        if(count<0 && errno==EINTR)continue;if(count<=0){close(fd);*reason=@"resultReadError";return nil;}offset+=(NSUInteger)count;}
    char extra;ssize_t tail;do {tail=read(fd,&extra,1);}while(tail<0 && errno==EINTR);
    close(fd);if(tail!=0){*reason=@"resultChangedWhileReading";return nil;}
    id result=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if(![result isKindOfClass:NSDictionary.class]){*reason=@"resultInvalidJSON";return nil;}
    return result;
}
static void axs_cachekeeper_session_drain(int descriptor,NSMutableData *data,BOOL *truncated,int *readError) {
    // Bound each poll as well as retained memory so continuous output cannot hide the timeout.
    for(NSUInteger attempt=0;attempt<32;attempt++){
        char buffer[8192];ssize_t count=read(descriptor,buffer,sizeof(buffer));
        if(count<0 && errno==EINTR)continue;
        if(count<0){if(errno!=EAGAIN && errno!=EWOULDBLOCK && !*readError)*readError=errno;return;}
        if(!count)return;
        NSUInteger keep=MIN((NSUInteger)count,AxsCacheKeeperSessionResultLimit-data.length);
        if(keep)[data appendBytes:buffer length:keep];
        if(keep<(NSUInteger)count)*truncated=YES;
    }
}
static NSDictionary *axs_cachekeeper_session_child_diagnostic(NSData *data,BOOL truncated,int readError,
    NSDictionary *expected,pid_t child) {
    NSMutableDictionary *diagnostic=[@{@"retainedBytes":@(data.length),@"truncated":@(truncated)} mutableCopy];
    if(readError){diagnostic[@"state"]=@"readError";diagnostic[@"errorCode"]=@(readError);return diagnostic;}
    if(truncated){diagnostic[@"state"]=@"limitExceeded";return diagnostic;}
    if(!data.length){diagnostic[@"state"]=@"absent";return diagnostic;}
    id decoded=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if(![decoded isKindOfClass:NSDictionary.class]){diagnostic[@"state"]=@"invalidJSON";return diagnostic;}
    NSDictionary *result=decoded;
    for(NSString *key in expected)
        if(![result[key] isKindOfClass:NSString.class] || ![result[key] isEqual:expected[key]]){
            diagnostic[@"state"]=@"identityMismatch";return diagnostic;
        }
    if(![result[@"pid"] isKindOfClass:NSNumber.class] || ![result[@"pid"] isEqual:@(child)] ||
       ![result[@"processIdentity"] isKindOfClass:NSString.class] || ![result[@"processIdentity"] length]){
        diagnostic[@"state"]=@"identityMismatch";return diagnostic;
    }
    if(![result[@"state"] isEqual:@"failed"]){diagnostic[@"state"]=@"notFailure";return diagnostic;}
    NSString *reason=result[@"reason"];
    static NSArray *allowedReasons;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        allowedReasons=@[@"build-identity-unavailable",@"expected-cache-hit-missing",@"fixture-ancestor-symlink",
            @"fixture-ancestor-unreadable",@"fixture-cache-creation-failed",@"fixture-cache-invalid",
            @"fixture-cache-unavailable",@"fixture-owner-invalid",@"fixture-owner-write-failed",
            @"fixture-root-list-failed",@"fixture-root-not-dedicated",@"fixture-root-not-directory-or-symlink",
            @"fixture-root-not-empty",@"fixture-root-open-failed",@"fixture-root-owner-or-mode",
            @"fixture-root-resolution-failed",@"fixture-root-traversal",@"fixture-root-unknown-content",
            @"fixture-tree-entry-limit",@"fixture-tree-unreadable",@"fixture-tree-unsafe-entry",
            @"foundation-exception",@"fresh-process-required",@"invalid-fixture-root",@"invalid-initializer",
            @"invalid-phase",@"phase-already-recorded",@"prerequisite-file-invalid",
            @"prerequisite-identity-mismatch",@"prerequisite-json-invalid",
            @"prerequisite-memory-control-invalid",@"prerequisite-not-passed",
            @"prerequisite-observations-invalid",@"prerequisite-read-failed",
            @"prerequisite-same-object-invalid",@"production-hook-disable-failed",
            @"production-hook-enable-failed",@"response-payload-or-metadata-mismatch",
            @"response-public-fields-mismatch",@"restricted-response-persisted",@"shared-capacity-mismatch",
            @"result-publication-failed",@"system-cache-already-interposed",
            @"system-cache-implementation-unresolved",@"system-cache-selector-unavailable",
            @"system-hook-dependency-unavailable",@"task-current-request-unavailable",
            @"task-read-timeout",@"verification-failed",@"cli-missing-value",@"cli-invalid-option",
            @"cli-missing-option",@"cli-nonabsolute-path",@"cli-output-mismatch"];
    });
    if(![reason isKindOfClass:NSString.class] || ![allowedReasons containsObject:reason]){
        diagnostic[@"state"]=@"invalidReason";return diagnostic;
    }
    diagnostic[@"state"]=@"structuredFailure";diagnostic[@"reason"]=reason;
    return diagnostic;
}
static NSDictionary *axs_cachekeeper_session_phase(NSString *tool,NSString *root,int rootFD,
    NSString *phase,NSString *kind,NSTimeInterval timeout,NSDictionary *expected) {
    NSString *output=[root stringByAppendingPathComponent:[NSString stringWithFormat:@"phase-%@.json",phase]];
    NSMutableDictionary *row=[@{@"state":@"failed",@"phase":phase,@"initializer":kind,
        @"fixtureRelativePath":root.lastPathComponent,@"timeoutSeconds":@(timeout)} mutableCopy];
    const char *values[]={tool.fileSystemRepresentation,"--phase",phase.UTF8String,"--fixture",root.fileSystemRepresentation,
        "--initializer",kind.UTF8String,"--output",output.fileSystemRepresentation,NULL};
    posix_spawn_file_actions_t actions;int code=posix_spawn_file_actions_init(&actions);
    if(code){row[@"reason"]=@"spawnSetupFailed";row[@"errorCode"]=@(code);return row;}
    posix_spawnattr_t attributes;code=posix_spawnattr_init(&attributes);
    if(code){posix_spawn_file_actions_destroy(&actions);row[@"reason"]=@"spawnSetupFailed";row[@"errorCode"]=@(code);return row;}
    int channel[2]={-1,-1};
    if(pipe(channel))code=errno;
    for(int index=0;index<2 && !code;index++){
        if(channel[index]<3){int moved=fcntl(channel[index],F_DUPFD_CLOEXEC,3);
            if(moved<0){code=errno;break;}close(channel[index]);channel[index]=moved;}
        if(fcntl(channel[index],F_SETFD,FD_CLOEXEC)<0)code=errno;
    }
    if(!code && fcntl(channel[0],F_SETFL,O_NONBLOCK)<0)code=errno;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    if(!code)code=posix_spawnattr_setflags(&attributes,POSIX_SPAWN_CLOEXEC_DEFAULT);
#endif
    if(!code)code=posix_spawn_file_actions_addopen(&actions,STDIN_FILENO,"/dev/null",O_RDONLY,0);
    if(!code)code=posix_spawn_file_actions_addopen(&actions,STDERR_FILENO,"/dev/null",O_WRONLY,0);
    if(!code)code=posix_spawn_file_actions_adddup2(&actions,channel[1],STDOUT_FILENO);
    for(int index=0;index<2 && !code;index++)code=posix_spawn_file_actions_addclose(&actions,channel[index]);
    pid_t child=-1;NSTimeInterval began=NSProcessInfo.processInfo.systemUptime;
    if(!code)code=posix_spawn(&child,tool.fileSystemRepresentation,&actions,&attributes,(char * const *)values,environ);
    posix_spawn_file_actions_destroy(&actions);posix_spawnattr_destroy(&attributes);
    if(channel[1]>=0)close(channel[1]);
    if(code){if(channel[0]>=0)close(channel[0]);row[@"reason"]=@"spawnFailed";row[@"errorCode"]=@(code);return row;}
    row[@"spawnedPID"]=@(child);int status=0;BOOL timedOut=NO,reaped=NO;NSString *failure=nil;
    NSMutableData *childOutput=[NSMutableData new];BOOL truncated=NO;int outputError=0;
    for(;;){
        axs_cachekeeper_session_drain(channel[0],childOutput,&truncated,&outputError);
        pid_t done=waitpid(child,&status,WNOHANG);
        if(done==child){reaped=YES;break;}
        if(done<0){if(errno==EINTR)continue;failure=@"waitFailed";row[@"errorCode"]=@(errno);break;}
        if(NSProcessInfo.processInfo.systemUptime-began>=timeout){
            timedOut=YES;kill(child,SIGKILL);
            do {done=waitpid(child,&status,0);}while(done<0 && errno==EINTR);
            reaped=done==child;if(!reaped){failure=@"waitFailed";row[@"errorCode"]=@(errno);}break;
        }
        usleep(10000);
    }
    axs_cachekeeper_session_drain(channel[0],childOutput,&truncated,&outputError);close(channel[0]);
    row[@"childDiagnostic"]=axs_cachekeeper_session_child_diagnostic(childOutput,truncated,outputError,expected,child);
    row[@"elapsedSeconds"]=@(NSProcessInfo.processInfo.systemUptime-began);
    row[@"timedOut"]=@(timedOut);
    if(timedOut)failure=@"timedOut";
    else if(!failure && WIFSIGNALED(status)){failure=@"terminatedBySignal";row[@"signal"]=@(WTERMSIG(status));}
    else if(!failure && !WIFEXITED(status))failure=@"exitStatusUnavailable";
    if(reaped && WIFEXITED(status)){row[@"exitCode"]=@(WEXITSTATUS(status));if(!failure && WEXITSTATUS(status))failure=@"nonzeroExit";}
    NSString *readFailure=nil;NSDictionary *result=axs_cachekeeper_session_read_result(rootFD,output.lastPathComponent,&readFailure);
    if(result)row[@"result"]=result;else row[@"resultReadReason"]=readFailure;
    if(!failure)failure=readFailure;
    if(failure)row[@"reason"]=failure;else row[@"state"]=@"resultRead";
    return row;
}
NSDictionary *axs_cachekeeper_verify_session(NSString *tool,NSString *reportDirectory,
    NSString *sourceRevision,NSString *toolVersion,NSString *expectedScope,NSTimeInterval phaseTimeout) {
    NSTimeInterval began=NSProcessInfo.processInfo.systemUptime;
    NSMutableArray *phases=[NSMutableArray array];NSMutableArray *fixtures=[NSMutableArray array];
    NSMutableDictionary *report=[@{@"schemaVersion":@1,@"state":@"failed",@"sourceRevision":sourceRevision ?: @"",
        @"toolVersion":toolVersion ?: @"",@"evidenceScope":expectedScope ?: @"",@"phases":phases,
        @"fixtures":fixtures,@"retention":@"retainedOwnedFixtures",@"fixtureCleanupPerformed":@NO,
        @"scope":@"manufacturedDataInCollectorOwnedDirectories",@"targetApplicationInjectionVerified":@NO,
        @"startedAt":@(NSDate.date.timeIntervalSince1970)} mutableCopy];
    NSString *failure=nil;int directory=-1;
    @try {
        if(!isfinite(phaseTimeout) || phaseTimeout<=0 || phaseTimeout>45){failure=@"phaseTimeoutInvalid";return report;}
        if(![sourceRevision isKindOfClass:NSString.class] || sourceRevision.length!=40 ||
            [sourceRevision rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location!=NSNotFound ||
            !toolVersion.length || !expectedScope.length){failure=@"expectedIdentityUnavailable";return report;}
        if(!axs_cachekeeper_session_path_valid(tool)){failure=@"toolPathInvalid";return report;}
        int toolParent=axs_cachekeeper_session_open_directory(tool.stringByDeletingLastPathComponent);struct stat executable;
        BOOL executableReady=toolParent>=0 && !fstatat(toolParent,tool.lastPathComponent.fileSystemRepresentation,&executable,AT_SYMLINK_NOFOLLOW) &&
            S_ISREG(executable.st_mode) && (executable.st_mode&0111) && !access(tool.fileSystemRepresentation,X_OK);
        if(toolParent>=0)close(toolParent);if(!executableReady){failure=@"toolUnavailable";return report;}
        directory=axs_cachekeeper_session_open_directory(reportDirectory);struct stat parent;
        if(directory<0 || fstat(directory,&parent) || parent.st_uid!=geteuid() || (parent.st_mode&0077)){
            failure=@"outputDirectoryUnsafe";return report;
        }
        NSMutableSet *pids=[NSMutableSet set],*identities=[NSMutableSet set];NSMutableArray *fixtureIdentities=[NSMutableArray array];
        for(NSString *kind in @[@"path",@"url"]){
            if(!axs_cachekeeper_session_same_directory(reportDirectory,parent)){failure=@"outputDirectoryChanged";return report;}
            NSString *name=[@"cachekeeper-verify-" stringByAppendingString:NSUUID.UUID.UUIDString];
            if(mkdirat(directory,name.fileSystemRepresentation,0700)){failure=@"fixtureCreationFailed";return report;}
            NSString *root=[reportDirectory stringByAppendingPathComponent:name];
            [fixtures addObject:[@{@"initializer":kind,@"relativePath":name,@"retained":@YES} mutableCopy]];
            int rootFD=openat(directory,name.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);struct stat owned;
            if(rootFD<0){failure=@"fixtureOpenFailed";return report;}
            @try {
                if(fstat(rootFD,&owned) || owned.st_uid!=geteuid() || (owned.st_mode&0077)){failure=@"fixtureOwnershipInvalid";return report;}
                [fixtureIdentities addObject:axs_cachekeeper_session_identity(owned)];
                for(NSString *phase in @[@"control-producer",@"control-verifier",@"producer",@"verifier"]){
                    if(!axs_cachekeeper_session_same_directory(root,owned)){failure=@"fixtureDirectoryChanged";return report;}
                    NSDictionary *expected=@{@"sourceRevision":sourceRevision,@"toolVersion":toolVersion,@"evidenceScope":expectedScope,@"phase":phase,@"initializer":kind};
                    NSMutableDictionary *row=[axs_cachekeeper_session_phase(tool,root,rootFD,phase,kind,phaseTimeout,expected) mutableCopy];
                    [phases addObject:row];NSDictionary *result=row[@"result"];failure=row[@"reason"];
                    if(!failure && !axs_cachekeeper_session_same_directory(root,owned))failure=@"fixtureDirectoryChanged";
                    if(!failure){
                        for(NSString *key in expected)if(![result[key] isKindOfClass:NSString.class] || ![result[key] isEqual:expected[key]]){failure=@"resultIdentityMismatch";break;}
                    }
                    if(!failure && (![result[@"pid"] isKindOfClass:NSNumber.class] || ![result[@"pid"] isEqual:row[@"spawnedPID"]] || [pids containsObject:row[@"spawnedPID"]] || [result[@"pid"] intValue]==getpid()))failure=@"resultPIDMismatch";
                    NSString *identity=result[@"processIdentity"];
                    if(!failure && (![identity isKindOfClass:NSString.class] || !identity.length || [identities containsObject:identity]))failure=@"processIdentityReused";
                    if(!failure && ![result[@"state"] isEqual:@"passed"])failure=@"verificationFailed";
                    if(failure){row[@"state"]=@"failed";row[@"reason"]=failure;return report;}
                    [pids addObject:row[@"spawnedPID"]];[identities addObject:identity];row[@"state"]=@"passed";
                }
            } @finally {close(rootFD);}
        }
        BOOL removedAny=NO;
        BOOL cleaned=axs_cachekeeper_session_cleanup(directory,reportDirectory,parent,fixtures,fixtureIdentities,&removedAny);
        report[@"fixtureCleanupPerformed"]=@(removedAny);
        if(!cleaned){failure=@"fixtureCleanupFailed";report[@"retention"]=removedAny ? @"partiallyCleanedOwnedFixtures" : @"retainedOwnedFixtures";return report;}
        report[@"retention"]=@"cleanedOwnedFixtures";report[@"state"]=@"passed";return report;
    } @finally {
        if([failure isEqual:@"fixtureDirectoryChanged"] || [failure isEqual:@"outputDirectoryChanged"])
            report[@"retentionIdentity"]=@"directoryChangedOriginalLocationUnknown";
        if(directory>=0)close(directory);
        report[@"reason"]=failure ?: @"allPhasesPassed";
        report[@"finishedAt"]=@(NSDate.date.timeIntervalSince1970);
        report[@"elapsedSeconds"]=@(NSProcessInfo.processInfo.systemUptime-began);
    }
}
