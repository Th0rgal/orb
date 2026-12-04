import { afterEach, expect, it, vi } from "vitest";
import { localAgentForLaunch, localAgentsScanning, refreshLocalAgents } from "../src/localAgents";
afterEach(() => { delete (window as any).__TAURI__; vi.restoreAllMocks(); });
it("deduplicates scans, reuses recent results and keeps inventory while refreshing", async () => {
 let finish!: (value: unknown) => void;
 const invoke = vi.fn(() => new Promise(resolve => { finish = resolve; }));
 (window as any).__TAURI__ = { core: { invoke } };
 const a=refreshLocalAgents(true), b=refreshLocalAgents(false);
 expect(a).toBe(b); expect(localAgentsScanning()).toBe(true);
 const rows=[{id:'codex',bin:'codex',path:'/tmp/codex',installed:true}];
 finish(rows); await a;
 expect(localAgentsScanning()).toBe(false);
 expect(await refreshLocalAgents(false)).toEqual(rows);
 expect(invoke).toHaveBeenCalledTimes(1);
 invoke.mockRejectedValueOnce(new Error('scan unavailable'));
 expect(await refreshLocalAgents(true)).toEqual(rows);
 expect(invoke).toHaveBeenCalledTimes(2);
 expect(localAgentsScanning()).toBe(false);
 vi.spyOn(Date,'now').mockReturnValue(Date.now()+61_000);
 invoke.mockImplementationOnce(()=>new Promise(resolve=>{finish=resolve;}));
 expect(await localAgentForLaunch('codex')).toEqual(rows[0]);
 expect(localAgentsScanning()).toBe(true);
 finish(rows);await refreshLocalAgents(false);
});

it("preserves previously probed local models across re-scans when binary path is unchanged", async () => {
 let finishProbe!: (value: unknown) => void;
 let scanCount = 0;
 const invoke = vi.fn((cmd: string) => {
  if (cmd === "local_agents_scan") {
   scanCount++;
   return Promise.resolve([{ id: "antigravity", bin: "agy", path: "/usr/bin/agy", installed: true }]);
  }
  if (cmd === "local_antigravity_models") {
   if (scanCount === 1) return Promise.resolve([["gemini-4-neon", "Gemini 4 Neon"]]);
   return new Promise(resolve => { finishProbe = resolve; });
  }
  return Promise.resolve([]);
 });
 (window as any).__TAURI__ = { core: { invoke } };
 await refreshLocalAgents(true);
 // Flush first probe promise.
 await Promise.resolve();
 const afterFirst = await refreshLocalAgents(false);
 expect(afterFirst[0].models).toEqual([["gemini-4-neon", "Gemini 4 Neon"]]);
 // Re-scan while second probe is still pending: previous models must remain intact.
 const afterRescan = await refreshLocalAgents(true);
 expect(afterRescan[0].models).toEqual([["gemini-4-neon", "Gemini 4 Neon"]]);
 finishProbe([["gemini-4-carbon", "Gemini 4 Carbon"]]);
 await Promise.resolve();
});
