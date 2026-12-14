#include "../AxsCacheKeeperNetworkPolicyReceipt.h"
#include <stdio.h>

#define CK_CHECK(test, message) do { if (!(test)) { fprintf(stderr, "FAIL: %s\n", message); return 1; } } while (0)

int main(void) {
    AxsCacheKeeperNetworkPolicyPhase initial = AxsCacheKeeperNetworkUnrestricted;
    AxsCacheKeeperNetworkPolicyPhase requested = axs_cachekeeper_network_phase_after(initial, AxsCacheKeeperNetworkRequestLimit, true);
    AxsCacheKeeperNetworkPolicyPhase restored = axs_cachekeeper_network_phase_after(requested, AxsCacheKeeperNetworkRequestOff, true);
#if AXS_CACHEKEEPER_NETWORK_UNKNOWN_OBSERVATION
    CK_CHECK(axs_cachekeeper_network_action(initial,AxsCacheKeeperNetworkRequestUnknown,false)==AxsCacheKeeperNetworkSkip,
             "an unconfigured process creates no network report or policy changes");
    CK_CHECK(axs_cachekeeper_network_action(restored,AxsCacheKeeperNetworkRequestUnknown,true)==AxsCacheKeeperNetworkObserveUnknown &&
             axs_cachekeeper_network_action(initial,AxsCacheKeeperNetworkRequestUnknown,true)==AxsCacheKeeperNetworkObserveUnknown,
             "a lost policy supersedes pending and saved off reports without calling the cache");
    CK_CHECK(axs_cachekeeper_network_action(requested,AxsCacheKeeperNetworkRequestUnknown,true)==AxsCacheKeeperNetworkApply &&
             axs_cachekeeper_network_action(AxsCacheKeeperNetworkRestorePending,AxsCacheKeeperNetworkRequestUnknown,true)==AxsCacheKeeperNetworkApply,
             "lost policy still unwinds active limits and retries failed restores");
    CK_CHECK(axs_cachekeeper_network_action(initial,AxsCacheKeeperNetworkRequestOff,false)==AxsCacheKeeperNetworkObserveOff &&
             axs_cachekeeper_network_action(restored,AxsCacheKeeperNetworkRequestOff,true)==AxsCacheKeeperNetworkApply &&
             axs_cachekeeper_network_action(initial,AxsCacheKeeperNetworkRequestLimit,false)==AxsCacheKeeperNetworkApply,
             "known requests retain prior off and limit behavior");
#else
    CK_CHECK(false,"a lost policy cannot invalidate the previous pending network receipt");
#endif
    CK_CHECK(restored == AxsCacheKeeperNetworkRestoredOff, "the completed disable reports a restoration");
    CK_CHECK(axs_cachekeeper_network_phase_after(restored, AxsCacheKeeperNetworkRequestOff, true) == restored,
             "returning to the foreground while disabled preserves the completed restoration");
    CK_CHECK(axs_cachekeeper_network_phase_after(initial, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "a newly launched disabled process has no restoration history");
    AxsCacheKeeperNetworkPolicyPhase pending = axs_cachekeeper_network_phase_after(requested, AxsCacheKeeperNetworkRequestOff, false);
    CK_CHECK(pending == AxsCacheKeeperNetworkRestorePending && axs_cachekeeper_network_needs_restore(pending),
             "failed restoration remains pending until an explicit retry succeeds");
    CK_CHECK(axs_cachekeeper_network_phase_after(pending, AxsCacheKeeperNetworkRequestOff, true) == restored,
             "successful retry is reported on the next foreground event");
    CK_CHECK(axs_cachekeeper_network_phase_after(restored, AxsCacheKeeperNetworkRequestUnrestricted, true) == initial &&
             axs_cachekeeper_network_phase_after(restored, AxsCacheKeeperNetworkRequestUnknown, true) == initial,
             "a different configuration does not inherit the off result");
    AxsCacheKeeperNetworkPolicyPhase clean = axs_cachekeeper_network_phase_after(requested, AxsCacheKeeperNetworkRequestUnrestricted, true);
    CK_CHECK(clean == AxsCacheKeeperNetworkRestoredEnabled &&
             axs_cachekeeper_network_phase_after(clean, AxsCacheKeeperNetworkRequestUnrestricted, true) == clean &&
             axs_cachekeeper_network_phase_after(clean, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "independent unrestricted and disabled epochs retain only their own restore result");
    AxsCacheKeeperNetworkPolicyPhase unverified = axs_cachekeeper_network_phase_after(restored, AxsCacheKeeperNetworkRequestLimit, false);
    CK_CHECK(axs_cachekeeper_network_needs_restore(unverified) &&
             axs_cachekeeper_network_phase_after(unverified, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "a failed restriction is unwound without claiming it had applied");
    AxsCacheKeeperNetworkPolicyPhase retry = axs_cachekeeper_network_phase_after(unverified, AxsCacheKeeperNetworkRequestOff, false);
    CK_CHECK(axs_cachekeeper_network_needs_restore(retry) &&
             axs_cachekeeper_network_phase_after(retry, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "a successful retry cannot upgrade an unverified restriction to a verified restoration");
    CK_CHECK(axs_cachekeeper_network_phase_after(requested, AxsCacheKeeperNetworkRequestUnknown, true) == initial,
             "unreadable policy cannot prove an explicit disable");
    AxsCacheKeeperNetworkPolicyPhase missing = axs_cachekeeper_network_phase_after(requested, AxsCacheKeeperNetworkRequestUnknown, false);
    CK_CHECK(missing == pending && axs_cachekeeper_network_needs_restore(missing),
             "missing configuration must not erase a failed restore");
    missing = axs_cachekeeper_network_phase_after(missing, AxsCacheKeeperNetworkRequestUnknown, false);
    CK_CHECK(missing == pending && axs_cachekeeper_network_phase_after(missing, AxsCacheKeeperNetworkRequestUnknown, true) == initial,
             "a retry after configuration loss cannot certify an explicit disable");
    AxsCacheKeeperNetworkPolicyPhase incomplete = axs_cachekeeper_network_phase_after(unverified, AxsCacheKeeperNetworkRequestUnknown, false);
    CK_CHECK(incomplete != unverified && incomplete != pending && axs_cachekeeper_network_needs_restore(incomplete),
             "failed unwind after an unverified limit must be distinct from a failed limit and a verified limit");
    CK_CHECK(axs_cachekeeper_network_phase_after(incomplete, AxsCacheKeeperNetworkRequestUnknown, false) == incomplete &&
             axs_cachekeeper_network_phase_after(incomplete, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "retry after an unverified limit must never certify restoration of a previously applied limit");
    AxsCacheKeeperNetworkPolicyPhase refreshFailure = axs_cachekeeper_network_phase_after(requested, AxsCacheKeeperNetworkRequestLimit, false);
    refreshFailure = axs_cachekeeper_network_phase_after(refreshFailure, AxsCacheKeeperNetworkRequestLimit, false);
    CK_CHECK(axs_cachekeeper_network_phase_after(refreshFailure, AxsCacheKeeperNetworkRequestOff, true) == restored,
             "repeated failed refreshes must preserve the successful limit of the current epoch");
    AxsCacheKeeperNetworkPolicyPhase offRetry = axs_cachekeeper_network_phase_after(refreshFailure, AxsCacheKeeperNetworkRequestOff, false);
    CK_CHECK(axs_cachekeeper_network_phase_after(offRetry, AxsCacheKeeperNetworkRequestOff, true) == restored,
             "a failed refresh followed by an off retry can still confirm restoration");
    AxsCacheKeeperNetworkPolicyPhase nextEpoch = axs_cachekeeper_network_phase_after(restored, AxsCacheKeeperNetworkRequestLimit, false);
    nextEpoch = axs_cachekeeper_network_phase_after(nextEpoch, AxsCacheKeeperNetworkRequestLimit, false);
    CK_CHECK(axs_cachekeeper_network_phase_after(nextEpoch, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "repeated failed requests in a new epoch cannot inherit an earlier success");
    AxsCacheKeeperNetworkPolicyPhase resumed = axs_cachekeeper_network_phase_after(pending, AxsCacheKeeperNetworkRequestLimit, false);
    CK_CHECK(axs_cachekeeper_network_phase_after(resumed, AxsCacheKeeperNetworkRequestOff, true) == initial,
             "re-requesting limit after a failed off begins a new epoch without inherited success");
    puts("PASS: process-local URLCache recovery receipt across foreground refresh, retry, policy change and restart");
    return 0;
}
