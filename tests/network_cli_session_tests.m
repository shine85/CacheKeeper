#import <Foundation/Foundation.h>
#import "../tools/verify/AxsCacheKeeperVerificationSession.h"
#include <stdio.h>
#include <string.h>

int main(int argc,const char **argv) {
    @autoreleasepool {
        if(argc!=5)return 10;
        NSDictionary *report=axs_cachekeeper_verify_session(@(argv[1]),@(argv[2]),@(argv[3]),
            @"native-test",@"macos-algorithm-shim",45);
        NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:nil];
        if(!data || fwrite(data.bytes,1,data.length,stdout)!=data.length || fflush(stdout))return 11;
        BOOL failure=strcmp(argv[4],"invalid-output")==0;
        NSDictionary *phase=[report[@"phases"] firstObject];
        BOOL ok=failure ? ([report[@"state"] isEqual:@"failed"] &&
            [phase[@"childDiagnostic"][@"state"] isEqual:@"structuredFailure"] &&
            [phase[@"childDiagnostic"][@"reason"] isEqual:@"cli-output-mismatch"]) :
            ([report[@"state"] isEqual:@"passed"] && [report[@"phases"] count]==8);
        if(strcmp(argv[4],"disable-failed")==0) {
            NSDictionary *last=[report[@"phases"] lastObject];
            ok=[report[@"state"] isEqual:@"failed"] && [report[@"phases"] count]==3 &&
                [last[@"phase"] isEqual:@"producer"] && [last[@"exitCode"] isEqual:@1] &&
                [last[@"childDiagnostic"][@"reason"] isEqual:@"production-hook-disable-failed"];
        }
        if(!ok){fputs("FAIL: real CLI session contract\n",stderr);return 1;}
        return 0;
    }
}
