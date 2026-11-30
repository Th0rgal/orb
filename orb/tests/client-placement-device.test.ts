import { describe, expect, it } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/client-placement-device.json";
import { clientMachineLabel, clientPlacementDevice, isOnThisDevice } from "../src/missionTree";

describe("client placement device (shared fixture)", () => {
  for (const c of fixture.cases) {
    it(c.name, () => {
      const device = clientPlacementDevice(c.mission);
      expect(device?.id ?? null).toBe(c.device_id);
      expect(device?.label ?? null).toBe(c.device_label);
      expect(isOnThisDevice(c.mission, c.this_device_id, c.has_local_binding)).toBe(c.on_this_device);
      expect(clientMachineLabel(c.mission, c.this_device_id, c.has_local_binding, fixture.this_device_label)).toBe(c.machine_label);
    });
  }
});
