#pragma once
#include <stdbool.h>

typedef enum {
    AxsCacheKeeperNetworkRequestUnknown, AxsCacheKeeperNetworkRequestOff,
    AxsCacheKeeperNetworkRequestUnrestricted, AxsCacheKeeperNetworkRequestLimit
} AxsCacheKeeperNetworkPolicyRequest;

typedef enum {
    AxsCacheKeeperNetworkUnrestricted, AxsCacheKeeperNetworkLimitApplied,
    AxsCacheKeeperNetworkLimitUnverified, AxsCacheKeeperNetworkRestorePending,
    AxsCacheKeeperNetworkRestoredOff, AxsCacheKeeperNetworkRestoredEnabled,
    AxsCacheKeeperNetworkUnverifiedRestorePending
} AxsCacheKeeperNetworkPolicyPhase;

static inline bool axs_cachekeeper_network_needs_restore(AxsCacheKeeperNetworkPolicyPhase phase) {
    return phase == AxsCacheKeeperNetworkLimitApplied || phase == AxsCacheKeeperNetworkLimitUnverified ||
           phase == AxsCacheKeeperNetworkRestorePending || phase == AxsCacheKeeperNetworkUnverifiedRestorePending;
}

// Keep the observed configuration outcome for repeat notifications of the same mode.
static inline AxsCacheKeeperNetworkPolicyPhase axs_cachekeeper_network_phase_after(
    AxsCacheKeeperNetworkPolicyPhase previous, AxsCacheKeeperNetworkPolicyRequest request, bool applied) {
    if (request == AxsCacheKeeperNetworkRequestLimit) {
        // The receipt reports this call's result, while the phase remembers any success in this limit epoch.
        bool appliedThisEpoch = applied || previous == AxsCacheKeeperNetworkLimitApplied;
        return appliedThisEpoch ? AxsCacheKeeperNetworkLimitApplied : AxsCacheKeeperNetworkLimitUnverified;
    }
    // 部分应用也必须撤销。重试成功只能证明这次撤销完成，不能倒推上次限制已生效。
    bool hadAppliedLimit = previous == AxsCacheKeeperNetworkLimitApplied || previous == AxsCacheKeeperNetworkRestorePending;
    if (!applied) return hadAppliedLimit ? AxsCacheKeeperNetworkRestorePending : AxsCacheKeeperNetworkUnverifiedRestorePending;
    if (request == AxsCacheKeeperNetworkRequestUnknown) return AxsCacheKeeperNetworkUnrestricted;
    AxsCacheKeeperNetworkPolicyPhase restored = request == AxsCacheKeeperNetworkRequestOff ? AxsCacheKeeperNetworkRestoredOff : AxsCacheKeeperNetworkRestoredEnabled;
    return hadAppliedLimit || previous == restored
        ? restored : AxsCacheKeeperNetworkUnrestricted;
}
