import { afterEach, describe, expect, it, vi } from "vitest";
import { clearConnection, setConnection, storeRenewedSession, transferFence } from "../src/api";
import { putTransfer, restoreTransfer, transferForSource, transferScope } from "../src/forkTransfer";
import { historyScope } from "../src/resourceCache";
import { readJson, readString, resetStorageCache, writeJson, writeString } from "../src/storage";
import { isMultiplexSyncActive, setMultiplexSyncEnabledForTest } from "../src/stream";
import { sessionScopeIdentity } from "../src/tokenClaims";

describe("session-scoped local caches and quota recovery", () => {
  afterEach(() => {
    clearConnection({ persist: false });
    localStorage.clear();
    resetStorageCache();
  });

  it("keeps historyScope invariant across orb-jwt-v2 renewals while separating users, roles, epochs, and opaque tokens", () => {
    const t1 = "orb-jwt-v2:u-thomas:admin:4:1797200000.deadbeef";
    const t2 = "orb-jwt-v2:u-thomas:admin:4:1797299999.cafebabe";
    const tilde = "orb-jwt-v2~u-thomas~admin~4~1797399999.feedface";
    const newEpoch = "orb-jwt-v2:u-thomas:admin:5:1797299999.cafebabe";
    const otherUser = "orb-jwt-v2:u-bob:admin:4:1797200000.deadbeef";

    expect(sessionScopeIdentity(t1)).toBe("orb-jwt-v2:u-thomas:admin:4");
    expect(sessionScopeIdentity(t2)).toBe(sessionScopeIdentity(t1));
    expect(sessionScopeIdentity(tilde)).toBe(sessionScopeIdentity(t1));
    expect(sessionScopeIdentity(newEpoch)).not.toBe(sessionScopeIdentity(t1));
    expect(sessionScopeIdentity(otherUser)).not.toBe(sessionScopeIdentity(t1));
    expect(sessionScopeIdentity("opaque-token-a")).not.toBe(sessionScopeIdentity("opaque-token-b"));

    setConnection("https://orbcore.thomas.md", t1);
    const initialScope = historyScope();
    storeRenewedSession(t2);
    expect(historyScope()).toBe(initialScope);

    setConnection("https://orbcore.thomas.md", newEpoch);
    expect(historyScope()).not.toBe(initialScope);
  });

  it("evicts rebuildable catalog and software-inventory caches when localStorage hits quota", () => {
    localStorage.setItem("orb.catalog:111:/api/providers/backend-models", "x".repeat(1024));
    localStorage.setItem("orb.software.inventory.v1:https://orbcore.thomas.md:222", "y".repeat(1024));
    localStorage.setItem("orb.selectedConversation", "m:keep-me");

    const origSetItem = Storage.prototype.setItem;
    let attempts = 0;
    Storage.prototype.setItem = function (k: string, v: string) {
      attempts++;
      if (
        this === localStorage &&
        (localStorage.getItem("orb.catalog:111:/api/providers/backend-models") !== null ||
          localStorage.getItem("orb.software.inventory.v1:https://orbcore.thomas.md:222") !== null)
      ) {
        throw new DOMException("The quota has been exceeded.", "QuotaExceededError");
      }
      return origSetItem.call(this, k, v);
    };

    try {
      expect(writeJson("orb.btw:v1:[\"https://orbcore.thomas.md\",\"authenticated\",\"inbox-state:outbox:v1\"]", { seq: 7 })).toBe(true);
      expect(attempts).toBe(2);
      expect(localStorage.getItem("orb.catalog:111:/api/providers/backend-models")).toBeNull();
      expect(localStorage.getItem("orb.software.inventory.v1:https://orbcore.thomas.md:222")).toBeNull();
      expect(readString("orb.selectedConversation")).toBe("m:keep-me");
      expect(
        readJson<{ seq: number }>(
          "orb.btw:v1:[\"https://orbcore.thomas.md\",\"authenticated\",\"inbox-state:outbox:v1\"]",
          { seq: 0 },
        ),
      ).toEqual({ seq: 7 });
      expect(writeString("orb.inbox.sequence.v1", "42")).toBe(true);
    } finally {
      Storage.prototype.setItem = origSetItem;
    }
  });

  it("persists durable mission transfer receipts when localStorage is full of rebuildable caches instead of throwing QuotaExceededError", () => {
    setConnection("https://orbcore.thomas.md", "orb-jwt-v2:u-thomas:admin:4:1797200000.deadbeef");
    localStorage.setItem("orb.software.inventory.v1:https://orbcore.thomas.md:3330724886", "s".repeat(2048));
    localStorage.setItem("orb.btw:v1:[\"https://orbcore.thomas.md\",\"authenticated\",\"orb:inbox-digest:v7\"]", "d".repeat(2048));

    const origSetItem = Storage.prototype.setItem;
    Storage.prototype.setItem = function (k: string, v: string) {
      if (
        this === localStorage &&
        (localStorage.getItem("orb.software.inventory.v1:https://orbcore.thomas.md:3330724886") !== null ||
          localStorage.getItem("orb.btw:v1:[\"https://orbcore.thomas.md\",\"authenticated\",\"orb:inbox-digest:v7\"]") !== null)
      ) {
        throw new DOMException("The quota has been exceeded.", "QuotaExceededError");
      }
      return origSetItem.call(this, k, v);
    };

    try {
      const sourceId = "ef235b8e-f69f-4a54-a463-843803dceca5";
      const fence = transferFence({ state_revision: 277, run_generation: 138 });
      const saved = putTransfer({
        sourceId,
        targetSignature: "antigravity:gemini-4-carbon::standard:",
        payload: {
          id: "dest-1",
          idempotency_key: "dest-1",
          backend: "antigravity",
          model_override: "gemini-4-carbon",
          model_effort: "",
        },
        fence,
        stage: "source_stopped",
        archiveState: "idle",
      });
      expect(saved.stage).toBe("source_stopped");
      const scope = transferScope(sourceId);
      expect(scope).toContain(sourceId);
      expect(localStorage.getItem(scope)).toContain("\"backend\":\"antigravity\"");
      expect(localStorage.getItem("orb.software.inventory.v1:https://orbcore.thomas.md:3330724886")).toBeNull();
      expect(localStorage.getItem("orb.btw:v1:[\"https://orbcore.thomas.md\",\"authenticated\",\"orb:inbox-digest:v7\"]")).toBeNull();
      expect(transferForSource(sourceId)?.payload.backend).toBe("antigravity");
      restoreTransfer(sourceId);
    } finally {
      Storage.prototype.setItem = origSetItem;
    }
  });

  it("emits zero storage.write warnings across repeated orb-jwt-v2 session renewals and activates multiplex sync gating", () => {
    const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
    const origSetItem = Storage.prototype.setItem;
    try {
      setConnection("https://orbcore.thomas.md", "orb-jwt-v2:u-thomas:admin:4:1797200000.sig0");
      setMultiplexSyncEnabledForTest(true);
      expect(isMultiplexSyncActive()).toBe(true);
      const baselineScope = historyScope();
      localStorage.setItem("orb.catalog:stale:/api/providers/backend-models", "c".repeat(2048));

      Storage.prototype.setItem = function (k: string, v: string) {
        if (this === localStorage && localStorage.getItem("orb.catalog:stale:/api/providers/backend-models") !== null) {
          throw new DOMException("The quota has been exceeded.", "QuotaExceededError");
        }
        return origSetItem.call(this, k, v);
      };

      for (let i = 1; i <= 12; i++) {
        storeRenewedSession(`orb-jwt-v2:u-thomas:admin:4:${1797200000 + i * 300}.sig${i}`);
        expect(historyScope()).toBe(baselineScope);
        expect(writeJson(`orb.btw:v1:[${JSON.stringify(baselineScope)},"inbox-state:v1"]`, { tick: i })).toBe(true);
      }

      const storageWarns = warnSpy.mock.calls.filter(args => String(args[0] ?? "").includes("storage.write"));
      expect(storageWarns).toEqual([]);
    } finally {
      Storage.prototype.setItem = origSetItem;
      setMultiplexSyncEnabledForTest(false);
      warnSpy.mockRestore();
    }
  });
});
