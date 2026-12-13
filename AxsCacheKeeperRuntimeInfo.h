#pragma once
#import <Foundation/Foundation.h>
#include <math.h>

static inline BOOL axs_cachekeeper_runtime_version_valid(NSString *version) {
    if (![version isKindOfClass:NSString.class] || !version.length || version.length>48) return NO;
    NSRange match=[version rangeOfString:@"\\A[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9]+\\.[0-9]+)?\\z" options:NSRegularExpressionSearch];
    return match.location!=NSNotFound && match.length==version.length;
}
// Identifies the code that emitted this receipt, independently of the installed preference bundle.
static inline NSDictionary *axs_cachekeeper_runtime_info_projection(id value) {
    if (![value isKindOfClass:NSDictionary.class] || [value count]!=3 ||
        ![value[@"schemaVersion"] isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)value[@"schemaVersion"])==CFBooleanGetTypeID() ||
        [value[@"schemaVersion"] doubleValue]!=1 ||
        !axs_cachekeeper_runtime_version_valid(value[@"packageVersion"]) ||
        ![value[@"firstObserved"] isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)value[@"firstObserved"])==CFBooleanGetTypeID()) return nil;
    double observed=[value[@"firstObserved"] doubleValue];
    if (!isfinite(observed) || observed<=0 || observed>9007199254740991.0) return nil;
    return [value copy];
}
