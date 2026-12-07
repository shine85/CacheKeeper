#pragma once
#include <stdbool.h>

typedef enum {
    AxsCacheKeeperNetworkRequestUnknown, AxsCacheKeeperNetworkRequestOff,
    AxsCacheKeeperNetworkRequestUnrestricted, AxsCacheKeeperNetworkRequestLimit
} AxsCacheKeeperNetworkPolicyRequest;

typedef enum {
    AxsCacheKeeperNetworkUnrestricted, AxsCacheKeeperNetworkLimitApplied,
    AxsCacheKeeperNetworkLimitUnverified, AxsCacheKeeperNetworkRestorePending,
    AxsCacheKeeperNetworkRestoredOff, AxsCacheKeeperNetworkRestoredEnabled
} AxsCacheKeeperNetworkPolicyPhase;

static inline bool axs_cachekeeper_network_needs_restore(AxsCacheKeeperNetworkPolicyPhase phase) {
    return phase == AxsCacheKeeperNetworkLimitApplied || phase == AxsCacheKeeperNetworkLimitUnverified ||
           phase == AxsCacheKeeperNetworkRestorePending;
}

// Keep the observed configuration outcome for repeat notifications of the same mode.
static inline AxsCacheKeeperNetworkPolicyPhase axs_cachekeeper_network_phase_after(
    AxsCacheKeeperNetworkPolicyPhase previous, AxsCacheKeeperNetworkPolicyRequest request, bool applied) {
    if (request == AxsCacheKeeperNetworkRequestLimit) {
        // The receipt reports this call's result, while the phase remembers any success in this limit epoch.
        bool appliedThisEpoch = applied || previous == AxsCacheKeeperNetworkLimitApplied;
        return appliedThisEpoch ? AxsCacheKeeperNetworkLimitApplied : AxsCacheKeeperNetworkLimitUnverified;
    }
    bool hadAppliedLimit = previous != AxsCacheKeeperNetworkUnrestricted && previous != AxsCacheKeeperNetworkLimitUnverified;
    if (!applied) return hadAppliedLimit ? AxsCacheKeeperNetworkRestorePending : AxsCacheKeeperNetworkLimitUnverified;
    if (request == AxsCacheKeeperNetworkRequestUnknown) return AxsCacheKeeperNetworkUnrestricted;
    AxsCacheKeeperNetworkPolicyPhase restored = request == AxsCacheKeeperNetworkRequestOff ? AxsCacheKeeperNetworkRestoredOff : AxsCacheKeeperNetworkRestoredEnabled;
    return previous == AxsCacheKeeperNetworkLimitApplied || previous == AxsCacheKeeperNetworkRestorePending || previous == restored
        ? restored : AxsCacheKeeperNetworkUnrestricted;
}
