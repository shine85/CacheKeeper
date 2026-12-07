#import <Foundation/Foundation.h>
#import "AxsCacheKeeperNetworkVerification.h"
#include <string.h>
#include <stdio.h>

int main(int argc,const char **argv) {
    @autoreleasepool {
        NSMutableDictionary *arguments=[NSMutableDictionary dictionary];
        for (int i=1;i<argc;i+=2) {
            if (i+1>=argc) { fputs("ckverify: every option requires a value\n",stderr);return 10; }
            NSString *key=[NSString stringWithUTF8String:argv[i]],*value=[NSString stringWithUTF8String:argv[i+1]];
            if (!key || !value || ![@[@"--phase",@"--fixture",@"--initializer",@"--output"] containsObject:key] || arguments[key]) {
                fputs("ckverify: invalid or repeated option\n",stderr);return 10;
            }
            arguments[key]=value;
        }
        NSString *phase=arguments[@"--phase"],*root=arguments[@"--fixture"],*kind=arguments[@"--initializer"],*output=arguments[@"--output"];
        if (!phase || !root || !kind || !output || !root.isAbsolutePath || !output.isAbsolutePath ||
            ![output.stringByStandardizingPath isEqual:[root.stringByStandardizingPath stringByAppendingPathComponent:[NSString stringWithFormat:@"phase-%@.json",phase]]]) {
            fputs("Usage: ckverify --phase PHASE --fixture ABSOLUTE_OWNED_DIRECTORY --initializer path|url --output FIXTURE/phase-PHASE.json\n",stderr);return 10;
        }
        NSDictionary *result=axs_cachekeeper_verify_network(root,phase,kind);
        NSError *error=nil;NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:&error];
        if (!json || error) { fputs("ckverify: result JSON serialization failed\n",stderr);return 11; }
        if (fwrite(json.bytes,1,json.length,stdout)!=json.length || fputc('\n',stdout)==EOF || fflush(stdout)) return 12;
        return [result[@"state"] isEqual:@"passed"] ? 0 : ([result[@"state"] isEqual:@"unavailable"] ? 2 : 1);
    }
}
