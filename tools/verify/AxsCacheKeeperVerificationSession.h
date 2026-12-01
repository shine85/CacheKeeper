#pragma once
#import <Foundation/Foundation.h>

// reportDirectory must already belong to this collector invocation. Each kind gets
// a fresh 0700 child directory. Success removes only validated owned fixtures;
// failure retains them, with paths relative to this folder.
// expectedScope is explicit so desktop orchestration never claims device evidence.
NSDictionary *axs_cachekeeper_verify_session(NSString *tool, NSString *reportDirectory,
    NSString *sourceRevision, NSString *toolVersion, NSString *expectedScope, NSTimeInterval phaseTimeout);
