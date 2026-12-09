import { cleanup, fireEvent, render, screen, within } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import { BitwardenSettings } from "../src/BitwardenSettings";
import { createBitwardenSecret, listBitwardenProjects, type BitwardenProject } from "../src/bitwardenApi";

vi.mock("../src/api", () => ({ connectionVersion: () => 1, isConnected: () => true }));
vi.mock("../src/deviceApproval", () => ({ enrolledDeviceId: () => "test-device" }));
vi.mock("../src/SecretAccessPanel", () => ({ SecretAccessPanel: () => null }));
vi.mock("../src/bitwardenApi", async importOriginal => ({
  ...await importOriginal<typeof import("../src/bitwardenApi")>(),
  getBiometricStatus: async () => ({ available: false, kind: "none", label: "" }),
  getBitwardenStatus: async () => ({ configured: true, bws_installed: true }),
  listBitwardenProjects: vi.fn(),
  listAllBitwardenSecrets: async () => [],
  createBitwardenSecret: vi.fn(async () => ({ key: "TEST_KEY" })),
}));
afterEach(() => { cleanup(); vi.clearAllMocks(); });

it.each([false, true])("saves to the displayed project when projects load after opening (choose another: %s)", async chooseAnother => {
  let load!: (projects: BitwardenProject[]) => void;
  vi.mocked(listBitwardenProjects).mockReturnValue(new Promise(resolve => { load = resolve; }));
  render(() => <BitwardenSettings />);
  fireEvent.click(await screen.findByRole("button", { name: /New secret/i }));
  const dialog = within(await screen.findByRole("dialog", { name: "New Secret" }));
  fireEvent.input(dialog.getByLabelText("Name (Key)"), { target: { value: "TEST_KEY" } });
  expect(dialog.getByRole<HTMLButtonElement>("button", { name: "Create Secret" }).disabled).toBe(true);
  load([{ id: "p1", name: "First" }, { id: "p2", name: "Second" }]);
  const select = await dialog.findByRole("combobox", { name: "Bitwarden Project" });
  if (chooseAnother) {
    fireEvent.pointerDown(select, { button: 0 });
    fireEvent.pointerDown(within(await screen.findByRole("listbox")).getByRole("option", { name: "Second" }), { button: 0 });
  }
  expect(dialog.getByText('Create a secret in Bitwarden project "' + (chooseAnother ? "Second" : "First") + '".')).toBeTruthy();
  fireEvent.click(dialog.getByRole("button", { name: "Create Secret" }));
  await vi.waitFor(() => expect(createBitwardenSecret).toHaveBeenCalledWith(chooseAnother ? "p2" : "p1", expect.objectContaining({ key: "TEST_KEY" })));
});
