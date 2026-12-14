#pragma once
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
// 传入通知处理时已读取的当前 APP 状态。缺失或读取失败时立即放行写入。
void axs_cachekeeper_update_image_cache(BOOL containerEligible, BOOL configurationAccess, id appState);
#ifdef __cplusplus
}
#endif
