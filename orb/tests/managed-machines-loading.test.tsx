import { cleanup, fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import * as apiModule from "../src/api";
import { clearConnection, setConnection } from "../src/api";
import { Machines } from "../src/Machines";
import { ManagedMachines } from "../src/ManagedMachines";
import { cacheReset } from "../src/pageCache";
import * as model from "../src/managedMachineModel";

class IdleSocket {
  static OPEN = 1;
  readyState = IdleSocket.OPEN;
  onopen: (() => void) | null = null;
  onmessage: ((ev: { data: string }) => void) | null = null;
  onerror: (() => void) | null = null;
  onclose: (() => void) | null = null;
  send() {}
  close() { this.readyState = 3; }
}

afterEach(() => {
  cleanup();
  cacheReset();
  clearConnection();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

it("shows loading and allows a failed first provider request to be retried", async () => {
  setConnection("https://orb.example", "test");
  let fail!: (error: Error) => void;
  const load = vi.spyOn(model, "listManagedMachines")
    .mockImplementationOnce(() => new Promise((_resolve, reject) => { fail = reject; }))
    .mockResolvedValueOnce(null);
  render(() => <ManagedMachines />);
  expect(screen.getByRole("status", { name: "Loading machine providers" })).toBeTruthy();
  fail(new Error("Provider inventory unavailable"));
  await waitFor(() => expect(screen.getByRole("alert").textContent).toContain("Provider inventory unavailable"));
  expect(screen.queryByLabelText("Loading machine providers")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "Retry" }));
  await waitFor(() => expect(load).toHaveBeenCalledTimes(2));
  await waitFor(() => expect(screen.queryByRole("alert")).toBeNull());
  expect(screen.queryByLabelText("Loading machine providers")).toBeNull();
});

it("MachinesPage consumes providers from GET /api/managed-machines without a redundant GET /api/managed-machines/providers", async () => {
  vi.stubGlobal("WebSocket", IdleSocket as unknown as typeof WebSocket);
  setConnection("https://orb-dedup.example", "test");
  vi.spyOn(apiModule, "getRemoteNodes").mockResolvedValue({ enabled: true, nodes: [] });
  const listProviders = vi.spyOn(model, "listManagedProviders").mockResolvedValue([]);
  const listMachines = vi.spyOn(model, "listManagedMachines").mockResolvedValue({
    enabled: true,
    machines: [],
    sizes: [],
    budget: {
      spent_today_usd: 0,
      daily_cap_usd: 20,
      active: 0,
      max_concurrent: 3,
      default_ttl_minutes: 60,
      max_ttl_minutes: 240,
      default_size: "small",
      max_size: "large",
    },
    providers: [
      {
        provider: "colab",
        display_name: "Google Colab",
        configured: true,
        enabled: true,
        effective_enabled: true,
        supports_snapshots: false,
        supports_free_stop: false,
        sizes: [{ size: "t4", cpu: 2, ram_gb: 12, disk_gb: 113, usd_per_hour: 0.1 }],
      },
    ],
  });
  const { container } = render(() => <Machines />);
  await waitFor(() => expect(listMachines).toHaveBeenCalledTimes(1));
  await waitFor(() => expect(container.querySelector('.fleet-provider-group[data-provider="colab"]')).toBeTruthy());
  expect(listProviders).not.toHaveBeenCalled();
});
