#pragma once
#import <Foundation/Foundation.h>

// 宿主进程只订阅一次，订阅状态常驻到进程结束。构造函数可能不在主线程，首次配置必须立即应用，
// 其间收到的变更在首次应用结束后由主队列重新读取，避免旧快照覆盖新设置。
typedef struct {
    dispatch_group_t initial;
    void (*refresh)(void);
} AxsCacheKeeperPreferenceRefresh;

static inline void axs_cachekeeper_preferences_changed(CFNotificationCenterRef center,void *observer,
    CFNotificationName name,const void *object,CFDictionaryRef userInfo) {
    (void)center;(void)name;(void)object;(void)userInfo;
    AxsCacheKeeperPreferenceRefresh *state=observer;
    dispatch_group_notify(state->initial,dispatch_get_main_queue(),^{state->refresh();});
}
static inline void axs_cachekeeper_start_preference_refresh(AxsCacheKeeperPreferenceRefresh *state,
    NSString *name,void (*refresh)(void)) {
    state->initial=dispatch_group_create();state->refresh=refresh;
    dispatch_group_enter(state->initial);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),state,
        axs_cachekeeper_preferences_changed,(__bridge CFStringRef)name,NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
    refresh();
    dispatch_group_leave(state->initial);
}
