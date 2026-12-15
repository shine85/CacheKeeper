#pragma once
#import <Foundation/Foundation.h>

BOOL axs_cachekeeper_configure_network_cache(BOOL prevent);

#if defined(AXS_CACHEKEEPER_VERIFY_SOURCE)
// 仅独立验证进程读取自有夹具的容量账本，不能作为恢复成功的依据。
NSDictionary *axs_cachekeeper_network_capacity_evidence(NSURLCache *shared);
#endif
