import { afterEach, expect, it, vi } from "vitest";
import { clearConnection, listProjects, peekCachedProjects, retireProject, setConnection } from "../src/api";

afterEach(() => {
  clearConnection();
  vi.unstubAllGlobals();
});

it("retireProject sends Idempotency-Key, hides optimistically in cache, and rolls back on failure", async () => {
  setConnection("http://retire.test", "test");
  let releaseDelete!: () => void;
  const deletePending = new Promise<void>((resolve) => { releaseDelete = resolve; });
  let capturedHeaders: Record<string, string> | undefined;

  const fetcher = vi.fn()
    .mockResolvedValueOnce(new Response(JSON.stringify({
      projects: [
        { slug: "misc", title: "Misc", status: "active" },
        { slug: "orb", title: "Orb", status: "active" },
      ],
    })))
    .mockImplementationOnce(async (_url: string, init?: RequestInit) => {
      capturedHeaders = init?.headers as Record<string, string> | undefined;
      await deletePending;
      return new Response(JSON.stringify({ error: "upstream_timeout" }), { status: 504 });
    })
    .mockResolvedValueOnce(new Response(JSON.stringify({ ok: true })));
  vi.stubGlobal("fetch", fetcher);

  const initial = await listProjects(true);
  expect(initial.map((p) => p.slug)).toEqual(["misc", "orb"]);

  // While DELETE action is in flight, peekCachedProjects must already hide "misc".
  const failedAttempt = retireProject("misc", "delete");
  expect(peekCachedProjects()?.map((p) => p.slug)).toEqual(["orb"]);

  releaseDelete();
  await expect(failedAttempt).rejects.toThrow();
  expect(capturedHeaders?.["Idempotency-Key"]).toBeTruthy();

  // After failure, "misc" must be restored in the cached roster.
  expect(peekCachedProjects()?.map((p) => p.slug)).toEqual(["misc", "orb"]);

  // Retry succeeds and hides "misc" permanently from the roster.
  await retireProject("misc", "delete");
  expect(peekCachedProjects()?.map((p) => p.slug)).toEqual(["orb"]);
});
