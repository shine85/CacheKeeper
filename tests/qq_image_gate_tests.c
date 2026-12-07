#include "AxsCacheKeeperImageRootGate.h"
#include <stdio.h>
#include <stdlib.h>
#include <stdatomic.h>
#ifdef _WIN32
#include <process.h>
#else
#include <unistd.h>
#include <sched.h>
#endif
static void check(int value,const char *message) {if (!value) {fprintf(stderr,"FAIL: qq-image-gate: %s\n",message);exit(1);}}
static AxsCacheKeeperImageRootGate gate;
static atomic_int active,overlap,entered,disabled,forwarded,attempting;
#ifdef _WIN32
static unsigned __stdcall writer(void *unused) {
#else
static void *writer(void *unused) {
#endif
 (void)unused;atomic_store(&attempting,1);axs_cachekeeper_image_root_gate_enter(&gate);
 if (active) overlap=1;active=1;entered=1;
 if (disabled) forwarded=1;
 active=0;axs_cachekeeper_image_root_gate_leave(&gate);
 return 0;
}
int main(void) {
 check(axs_cachekeeper_qq_image_identity("com.tencent.mqq","9.3.90","9.3.90.610"),"current QQ build is admitted");
 check(!axs_cachekeeper_qq_image_identity("com.tencent.mqq","9.3.90","9.3.90.611"),"upgrade is not inherited");
 check(axs_cachekeeper_qq_image_relative("Library/Caches/QMusic/ImageCache"),"exact QMusic cache root is admitted");
 check(!axs_cachekeeper_qq_image_relative("Library/Caches/QMusic/ImageCache/child"),"child cannot expand host whole-root scope");
 check(!axs_cachekeeper_qq_image_relative("Library/Caches/ImageCache"),"upstream default is not QQ scope");
 check(axs_cachekeeper_image_root_gate_init(&gate),"gate initializes");
 axs_cachekeeper_image_root_gate_enter(&gate);
 axs_cachekeeper_image_root_gate_enter(&gate);axs_cachekeeper_image_root_gate_leave(&gate);
 active=1;
#ifdef _WIN32
 HANDLE thread=(HANDLE)_beginthreadex(NULL,0,writer,NULL,0,NULL);check(thread!=NULL,"writer starts");
 while (!atomic_load(&attempting)) SwitchToThread();
 check(WaitForSingleObject(thread,50)==WAIT_TIMEOUT,"writer is blocked until clear exits");
#else
 pthread_t thread;check(!pthread_create(&thread,NULL,writer,NULL),"writer starts");
 while (!atomic_load(&attempting)) sched_yield();
 usleep(50000);
#endif
 check(!entered,"concurrent writer cannot enter active host clear");
 disabled=1;active=0;axs_cachekeeper_image_root_gate_leave(&gate);
#ifdef _WIN32
 check(WaitForSingleObject(thread,5000)==WAIT_OBJECT_0,"writer completes");CloseHandle(thread);
#else
 check(!pthread_join(thread,NULL),"writer completes");
#endif
 check(!overlap && entered && forwarded,"waiting writer sees disabled policy after acquiring root gate");
 axs_cachekeeper_image_root_gate_destroy(&gate);
 puts("PASS: qq-image-gate exact root, current build, recursive ownership, concurrent clear, disabled forwarding");return 0;
}
