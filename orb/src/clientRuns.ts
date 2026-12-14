import { api, ApiError, clientReceiptFields, currentCapabilityEpochKey, getApiUrl, getJwt } from "./api";
export interface ClientRunReceipt { run_id: string; generation: number; generation_decimal?: string; legacy?: boolean }
import { nativeInvoke } from "./native";
export { nativeInvoke };
export async function machineIdentity(): Promise<string> {
  const invoke = nativeInvoke();
  if (!invoke) throw new Error("Open Orb desktop to move a conversation to or from this computer.");
  return await invoke("local_machine_identity") as string;
}
const receipts = new Map<string, ClientRunReceipt>();
const legacyEpochLatches = new Map<string, boolean>();
const key = (id: string) => `${currentCapabilityEpochKey()}:${id}`;
export function rememberClientRunReceipt(id: string, receipt: ClientRunReceipt) {
  if (receipt?.legacy) return;
  if (!clientReceiptFields(receipt)) throw new Error("Missing local launch receipt");
  receipts.set(key(id), receipt);
}
async function legacyBackend(id: string): Promise<boolean> {
  const epochKey = currentCapabilityEpochKey();
  if (legacyEpochLatches.get(epochKey) === false) return false;
  try {
    await api(`/api/control/missions/${id}/machine-transfer`);
    legacyEpochLatches.set(epochKey, false);
    return false;
  } catch (e) {
    if (e instanceof ApiError && [404, 405, 501].includes(e.status)) {
      // Two route-level 404s can also mean the mission itself is unavailable.
      const mission = await api<{ id: string }>(`/api/control/missions/${id}?include_history=false`, {});
      return mission?.id === id && currentCapabilityEpochKey() === epochKey;
    }
    throw e;
  }
}
const legacyReceipt = (): ClientRunReceipt => ({ run_id: "00000000-0000-0000-0000-000000000000", generation: 0, legacy: true });
export async function clientRunReceipt(id: string): Promise<ClientRunReceipt> {
  const cached = receipts.get(key(id));
  if (!cached) throw new Error("Missing local launch receipt");
  return cached;
}

export async function beginClientRun(id: string, prompt: string, cwd: string, sessionId?: string) {
  const epoch = currentCapabilityEpochKey();
  let client_id: string;
  let nativeLegacy = false;
  try { client_id = await machineIdentity(); }
  catch (error) {
    const detail = error instanceof Error ? error.message : String(error);
    if (!/unknown command|command .* not found|not found.*command/i.test(detail)) {
      throw new Error(`Could not identify this computer: ${detail}`);
    }
    if (!await legacyBackend(id)) throw new Error("Update Orb desktop before continuing on this computer.");
    client_id = "00000000-0000-0000-0000-000000000000"; nativeLegacy = true;
  }
  let receipt: ClientRunReceipt & { prompt: string };
  try {
    if (nativeLegacy) receipt = { ...legacyReceipt(), prompt };
    else {
      if (epoch !== currentCapabilityEpochKey()) throw new Error("Connection changed");
      receipt = await api<ClientRunReceipt & { prompt: string }>(`/api/control/missions/${id}/client-run`, {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ op: "begin", client_id, prompt, cwd, session_id: sessionId }),
      });
      if (receipt.legacy) throw new Error("Unexpected legacy launch receipt");
    }
  } catch (error) {
    if (!(error instanceof ApiError && [404, 405].includes(error.status)) || !await legacyBackend(id)) throw error;
    receipt = { ...legacyReceipt(), prompt };
  }
  if (epoch !== currentCapabilityEpochKey()) throw new Error("Connection changed");
  if (!receipt.legacy) rememberClientRunReceipt(id, receipt);
  return { receipt, nativeLegacy, permit: { ...receipt, client_id, api_url: getApiUrl(), token: getJwt() } };
}
