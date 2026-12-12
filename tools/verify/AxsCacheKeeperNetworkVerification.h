#pragma once
#import <Foundation/Foundation.h>

// 每阶段必须是独立进程；fixtureRoot 是 launcher 创建的 0700 专属空目录。
// 顺序：control-producer → control-verifier → producer → verifier。
// 每阶段原子保存 phase-<phase>.json；失败留存，绝不清理用户目录。
NSDictionary *axs_cachekeeper_verify_network(NSString *fixtureRoot, NSString *phase, NSString *initializerKind);
// CLI 拒绝也携带同一构建和进程身份；不读取或创建夹具文件。
NSDictionary *axs_cachekeeper_verify_cli_rejection(NSString *phase, NSString *initializerKind, NSString *reason);
