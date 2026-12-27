/-
Fast inner-loop entry point for the same managed-provider contract tests used by
Core's full self-test. No live provider/vault calls. Full Core CI remains required.
-/
import OrbCore.ManagedProviderTests
import OrbCore.ManagedProviderLeanciTests
import OrbCore.ManagedAttackPreflightTests
import OrbCore.ManagedAttackLeaseTests
import OrbCore.ManagedAttackBroker
import OrbCore.ManagedAttackTransportTests
import OrbCore.ManagedAttackRelayTests
import OrbCore.ManagedProviderColabTests
import OrbCore.ManagedColabAccountsTests
import OrbCore.ManagedProvisioningTests
import OrbCore.ManagedProviderSealingTests
import OrbCore.AirVpnSettingsTests
import OrbCore.ManagedProviderAvailabilityTests
import OrbCore.ManagedSpawnActionsTests
import OrbCore.ManagedResumeTests

open OrbCore.Store

def main : IO UInt32 := do
  let stamp ← IO.monoNanosNow
  let root := s!"/tmp/orb-managed-provider-test-{stamp}"
  let .ok store ← openCoreStore root
    | do IO.eprintln "managed provider test store unavailable"; return 1
  try
    OrbCore.ManagedProviderTests.run
    OrbCore.ManagedProviderLeanciTests.run
    OrbCore.ManagedAttackPreflightTests.run
    OrbCore.ManagedAttackRelayTests.run
    OrbCore.ManagedProviderColabTests.run
    OrbCore.ManagedColabAccountsTests.run
    OrbCore.ManagedProvisioningTests.run root
    OrbCore.ManagedAttackLeaseTests.run root
    OrbCore.ManagedAttackTransportTests.run root
    OrbCore.ManagedProviderSealingTests.run root
    OrbCore.AirVpnSettingsTests.run root
    OrbCore.ManagedProviderAvailabilityTests.run root
    OrbCore.ManagedSpawnActionsTests.run store
    OrbCore.ManagedResumeTests.run root
    IO.println "{\"ok\":true,\"suite\":\"managed-providers\",\"live_provider_calls\":0}"
    return 0
  catch error =>
    IO.eprintln s!"managed provider test failed: {error}"
    return 1
  finally
    closeCoreStore store
