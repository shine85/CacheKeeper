#pragma once
#include <stddef.h>
#include <string.h>

// Fixed upstream revisions reviewed with the complete owner/queue/writer contract.
// This identifies candidates; runtime ABI, image, instance and scope gates still apply.
typedef struct {
    const char *version;
    const char *revision;
} AxsCacheKeeperImageFrameworkSource;
static const AxsCacheKeeperImageFrameworkSource AxsCacheKeeperImageFrameworkSources[]={
    {"5.15.5","fb50c1d20f24db5322b2f8f379de3618f75fe08e"},
    {"5.18.7","e278c13e46e8d20c895c221e922c6ac6b72aaca9"},
    {"5.18.8","fd010e54231331fc19338f81c6d072cd9ace2825"},
    {"5.18.11","b11493f76481dff17ac8f45274a6b698ba0d3af5"},
    {"5.19.1","f6afa0132961d593f07970d84e2d8b588c29ea04"},
    {"5.21.1","b62cb63bf4ed1f04c961a56c9c6c9d5ab8524ec6"},
    {"5.21.3","2053b120767c42a70bcba21095f34e4cfb54a75d"},
    {"5.21.7","2de3a496eaf6df9a1312862adcfd54acd73c39c0"},
};
static inline int AxsCacheKeeperImageFrameworkVersionSupported(const char *version,size_t length) {
    if (!version) return 0;
    for (size_t index=0;index<sizeof(AxsCacheKeeperImageFrameworkSources)/sizeof(AxsCacheKeeperImageFrameworkSources[0]);index++)
        if (length==strlen(AxsCacheKeeperImageFrameworkSources[index].version) &&
            !memcmp(version,AxsCacheKeeperImageFrameworkSources[index].version,length)) return 1;
    return 0;
}
