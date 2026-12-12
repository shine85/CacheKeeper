#import <Foundation/Foundation.h>
#import "AxsCacheKeeperNetworkVerification.h"
#include <string.h>
#include <stdio.h>

int main(int argc,const char **argv) {
    @autoreleasepool {
        NSMutableDictionary *arguments=[NSMutableDictionary dictionary];
        NSString *rejection=nil;
        for (int i=1;i<argc;i+=2) {
            if (i+1>=argc) { rejection=@"cli-missing-value";break; }
            NSString *key=[NSString stringWithUTF8String:argv[i]],*value=[NSString stringWithUTF8String:argv[i+1]];
            if (!key || !value || ![@[@"--phase",@"--fixture",@"--initializer",@"--output"] containsObject:key] || arguments[key]) {
                rejection=@"cli-invalid-option";break;
            }
            arguments[key]=value;
        }
        NSString *phase=arguments[@"--phase"],*root=arguments[@"--fixture"],*kind=arguments[@"--initializer"],*output=arguments[@"--output"];
        if (!rejection && (!phase || !root || !kind || !output)) rejection=@"cli-missing-option";
        if (!rejection && (!root.isAbsolutePath || !output.isAbsolutePath)) rejection=@"cli-nonabsolute-path";
        // Standardizing the existing root and absent result separately can drop
        // /private from only one side. Core validates the supplied root and
        // publishes through its owned directory descriptor. Keep this contract lexical.
        if (!rejection && ![output isEqual:[root stringByAppendingPathComponent:
            [NSString stringWithFormat:@"phase-%@.json",phase]]]) rejection=@"cli-output-mismatch";
        NSDictionary *result=rejection ? axs_cachekeeper_verify_cli_rejection(phase,kind,rejection) :
            axs_cachekeeper_verify_network(root,phase,kind);
        NSError *error=nil;NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:&error];
        if (!json || error) { fputs("ckverify: result JSON serialization failed\n",stderr);return 11; }
        if (fwrite(json.bytes,1,json.length,stdout)!=json.length || fputc('\n',stdout)==EOF || fflush(stdout)) return 12;
        if (rejection) return 10;
        return [result[@"state"] isEqual:@"passed"] ? 0 : ([result[@"state"] isEqual:@"unavailable"] ? 2 : 1);
    }
}
