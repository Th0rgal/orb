import { afterEach, describe, expect, it } from "vitest";
import { clearConnection, setConnection, storeRenewedSession } from "../src/api";
import { historyScope } from "../src/resourceCache";
import { readJson, readString, resetStorageCache, writeJson, writeString } from "../src/storage";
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
});
