#pragma once
#include <stdbool.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
typedef CRITICAL_SECTION AxsCacheKeeperImageRootGate;
#else
#include <pthread.h>
typedef pthread_mutex_t AxsCacheKeeperImageRootGate;
#endif
static inline bool axs_cachekeeper_qq_image_identity(const char *bundle,const char *version,const char *build) {
 return bundle && version && build && !strcmp(bundle,"com.tencent.mqq") &&
  !strcmp(version,"9.3.90") && !strcmp(build,"9.3.90.610");
}
static inline bool axs_cachekeeper_qq_image_relative(const char *relative) {
 return relative && !strcmp(relative,"Library/Caches/QMusic/ImageCache");
}
static inline bool axs_cachekeeper_image_root_gate_init(AxsCacheKeeperImageRootGate *gate) {
#ifdef _WIN32
 InitializeCriticalSection(gate);return true;
#else
 pthread_mutexattr_t attributes;
 if (pthread_mutexattr_init(&attributes)) return false;
 int code=pthread_mutexattr_settype(&attributes,PTHREAD_MUTEX_RECURSIVE);
 if (!code) code=pthread_mutex_init(gate,&attributes);
 pthread_mutexattr_destroy(&attributes);return !code;
#endif
}
static inline void axs_cachekeeper_image_root_gate_enter(AxsCacheKeeperImageRootGate *gate) {
#ifdef _WIN32
 EnterCriticalSection(gate);
#else
 pthread_mutex_lock(gate);
#endif
}
static inline void axs_cachekeeper_image_root_gate_leave(AxsCacheKeeperImageRootGate *gate) {
#ifdef _WIN32
 LeaveCriticalSection(gate);
#else
 pthread_mutex_unlock(gate);
#endif
}
static inline void axs_cachekeeper_image_root_gate_destroy(AxsCacheKeeperImageRootGate *gate) {
#ifdef _WIN32
 DeleteCriticalSection(gate);
#else
 pthread_mutex_destroy(gate);
#endif
}
