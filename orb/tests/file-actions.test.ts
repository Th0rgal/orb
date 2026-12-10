import { afterEach, expect, it, vi } from "vitest";
import { blockingFolderMissions, didServerCascadeFolderTransfer, fileDestination, folderWorkError, readFileReference, transferProjectFile } from "../src/fileActions";
import { setApiUrl, type Mission } from "../src/api";
import { resetMissionHierarchy } from "../src/missionHierarchy";
import folderFixture from "../../shared/orb-spec/fixtures/folder-delete-blocking.json";
afterEach(() => { vi.restoreAllMocks(); resetMissionHierarchy(); });
it("renames exactly and moves to the root without allowing traversal", () => {
  expect(fileDestination("notes/context.md", "README", true)).toBe("notes/README");
  expect(fileDestination("notes/context.md", "", false)).toBe("context.md");
  expect(fileDestination("notes/context.md", "archive/nested", false)).toBe("archive/nested/context.md");
  for (const value of ["../escape", "/absolute", "a//b", "a\\b"]) expect(() => fileDestination("notes/context.md", value, false)).toThrow();
  expect(() => fileDestination("notes/context.md", "notes", false)).toThrow();
});
it("accepts only file clipboard payloads from this backend", () => {
  setApiUrl("https://example.test");
  const payload = { slug: "test", path: "context.md", copy: false, backend: "https://example.test", account: "", nonce: "one" };
  expect(readFileReference("orb:file:" + JSON.stringify(payload))).toEqual(payload);
  expect(readFileReference("orb:file:" + JSON.stringify({...payload, backend: "https://other.test"}))).toBeNull();
  expect(readFileReference("some text")).toBeNull();
});
it("sends a transfer to the authoritative API, commits moved_missions, and surfaces an old backend", async () => {
  const fetch = vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response(JSON.stringify({
    path: "notes/context.md",
    moved_missions: [{ mission_id: "m1", project: "test", folder: "notes", placement_revision: 3 }],
  }), {status:200}));
  await transferProjectFile("test", "context.md", "notes/context.md", true);
  expect(JSON.parse(String(fetch.mock.calls[0][1]?.body))).toEqual({path:"context.md",destination:"notes/context.md",copy:true});
  fetch.mockResolvedValue(new Response('Not found', {status:404}));
  await expect(transferProjectFile("test", "context.md", "renamed.md")).rejects.toThrow("Update the backend");
});

it("blocks folder deletion when a nested active agent exists in folder_prefix", async () => {
  const { assertFolderHasNoWork } = await import('../src/fileActions');
  const fetch = vi.spyOn(globalThis, 'fetch')
    .mockResolvedValueOnce(new Response(JSON.stringify([{id:'nested',project:'test',status:'completed',folder:'notes/deep',tags:[]}])));
  await expect(assertFolderHasNoWork('test','notes')).rejects.toThrow('"nested" is still in this folder. Move or archive it');
  expect(String(fetch.mock.calls[0][0])).toContain('folder_prefix=notes');
  expect(String(fetch.mock.calls[0][0])).not.toContain('all=true');
});
it("allows deleting a crons folder without requesting the retired cron API or blocking on archived/superseded missions", async () => {
  const { assertFolderHasNoWork } = await import('../src/fileActions');
  const fetch = vi.spyOn(globalThis,'fetch').mockResolvedValue(new Response(JSON.stringify([
    { id: 'arch-cron', project: 'test', status: 'acknowledged', folder: 'crons', tags: [] },
    { id: 'sup-cron', project: 'test', status: 'completed', folder: 'crons/nightly', superseded_by_mission_id: 'next', tags: [] },
  ])));
  await expect(assertFolderHasNoWork('test','crons')).resolves.toBeUndefined();
  expect(fetch.mock.calls.some(call => String(call[0]).includes('/crons'))).toBe(false);
  expect(String(fetch.mock.calls[0][0])).not.toContain('all=true');
});

it("allows deleting a folder containing a legacy tag-archived mission and acknowledges its status on Core", async () => {
  const { assertFolderHasNoWork } = await import('../src/fileActions');
  const tagArchived = { id: '3e18a8a5', project: 'refinery', status: 'awaiting_user', folder: 'orb', tags: ['pr-writer', 'placement:client', 'archived'] };
  const fetch = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = String(input);
    if (init?.method === 'POST' && url.endsWith('/api/control/missions/3e18a8a5/status')) {
      return new Response(JSON.stringify({ ok: true, mission_id: '3e18a8a5', status: 'acknowledged' }));
    }
    if (url.includes('/api/control/missions/3e18a8a5')) {
      return new Response(JSON.stringify(tagArchived));
    }
    return new Response(JSON.stringify([tagArchived]));
  });
  await expect(assertFolderHasNoWork('refinery', 'orb')).resolves.toBeUndefined();
  const ackCall = fetch.mock.calls.find(([url, init]) => init?.method === 'POST' && String(url).endsWith('/api/control/missions/3e18a8a5/status'));
  expect(ackCall).toBeDefined();
  expect(JSON.parse(String(ackCall![1]?.body))).toEqual({ status: 'acknowledged' });
});

it("synchronously flags only active non-superseded missions inside a folder", () => {
  expect(folderWorkError("test", "Audits", [])).toBeNull();
  expect(folderWorkError("test", "Audits", [{ id: "m1", title: null, status: "completed", project: "test", folder: "Audits/sub", history: [] }])).toBe('"m1" is still in this folder. Move or archive it before deleting the folder.');
  expect(folderWorkError("test", "crons", [{ id: "m-arch", title: null, status: "acknowledged", project: "test", folder: "crons", history: [] }])).toBeNull();
  expect(folderWorkError("refinery", "orb", [{ id: "3e18a8a5", title: "Orb monitor", status: "awaiting_user", project: "refinery", folder: "orb", tags: ["pr-writer", "placement:client", "archived"], history: [] }])).toBeNull();
  expect(folderWorkError("test", "crons", [{ id: "m-sup", title: null, status: "completed", project: "test", folder: "crons/sub", superseded_by_mission_id: "m-next", history: [] }])).toBeNull();
  expect(folderWorkError("test", "Audits", [{ id: "m2", title: null, status: "completed", project: "other", folder: "Audits", history: [] }])).toBeNull();
  expect(folderWorkError("test", "Audits", [{ id: "m3", title: null, status: "completed", project: "test", folder: "", tags: ["orb-folder:Audits"], history: [] }])).toBeNull();
});

// Regression: "Couldn't delete infrastructure: Move or archive the agents in this folder" on a
// folder the sidebar shows empty. Launched workers filed there (shown under their parent), /btw
// side sessions, archived and superseded rows, siblings and other projects must not block.
it("applies the shared folder-delete rule and names what blocks", () => {
  for (const c of folderFixture.cases) {
    const missions = c.missions.map(m => ({ history: [], ...m })) as unknown as Mission[];
    expect(blockingFolderMissions(c.project, c.folder, missions).map(m => m.id), c.name).toEqual(c.blocking);
    expect(folderWorkError(c.project, c.folder, missions), c.name).toBe(c.message);
  }
});
it("deletes an empty-looking folder holding only hidden work, ignoring a stale local journal row", async () => {
  vi.doMock("../src/localOrigins", async (orig) => ({
    ...(await orig<typeof import("../src/localOrigins")>()),
    // Core accepted this mission and moved it out; the journal still says `infrastructure`.
    localOrigins: async () => [{ id: "moved-1", title: "Moved away", status: "completed", project: "orb", folder: "infrastructure", local_sync_pending: false, local_run_active: false, history: [] }],
  }));
  try {
    const { assertFolderHasNoWork } = await import("../src/fileActions");
    const hidden = folderFixture.cases[0].missions.filter(m => m.project === "orb" && (m.folder === "infrastructure" || m.folder.startsWith("infrastructure/")));
    const fetch = vi.spyOn(globalThis, "fetch").mockImplementation(async (_input, init) => new Response(JSON.stringify(init?.method === "POST" ? { ok: true } : hidden)));
    await expect(assertFolderHasNoWork("orb", "infrastructure")).resolves.toBeUndefined();
    expect(fetch.mock.calls.some(([url]) => String(url).includes("folder_prefix=infrastructure"))).toBe(true);
    const live = { id: "live-1", title: "Deploy canary", status: "awaiting_user", project: "orb", folder: "infrastructure/deploy", tags: [] };
    fetch.mockImplementation(async (_input, init) => new Response(JSON.stringify(init?.method === "POST" ? { ok: true } : [...hidden, live])));
    await expect(assertFolderHasNoWork("orb", "infrastructure")).rejects.toThrow('"Deploy canary" is still in this folder. Move or archive it before deleting the folder.');
  } finally {
    vi.doUnmock("../src/localOrigins");
  }
});

it("moves a file to another project through its own route", async () => {
  const roster = () => new Response(JSON.stringify({projects:[{slug:"test"},{slug:"other"},{slug:"gone",status:"archived"}]}));
  const fetch = vi.spyOn(globalThis, "fetch").mockImplementation(async input => String(input).endsWith("/api/projects") ? roster() : new Response('{}', {status:200}));
  await transferProjectFile("test", "notes/context.md", "context.md", false, "other");
  expect(String(fetch.mock.calls[1][0])).toContain("/api/projects/test/file/transfer/other");
  expect(JSON.parse(String(fetch.mock.calls[1][1]?.body))).toEqual({path:"notes/context.md",destination:"context.md",copy:false});
  await expect(transferProjectFile("test", "context.md", "context.md", false, "gone")).rejects.toThrow("no longer exists");
  expect(fetch.mock.calls.filter(call => String(call[0]).includes("/transfer/")).length).toBe(1);
  fetch.mockImplementation(async input => String(input).endsWith("/api/projects") ? roster() : new Response('Not found', {status:404}));
  await expect(transferProjectFile("test", "context.md", "context.md", false, "other")).rejects.toThrow("between projects");
});
it("keeps the folder flag on the clipboard and rejects a malformed one", async () => {
  setApiUrl("https://example.test");
  const payload = { slug: "test", path: "notes", copy: false, directory: true, backend: "https://example.test", account: "", nonce: "one" };
  expect(readFileReference("orb:file:" + JSON.stringify(payload))?.directory).toBe(true);
  expect(readFileReference("orb:file:" + JSON.stringify({...payload, directory: "yes"}))).toBeNull();
});
it("moves nested agents with moveFolderWork fallback and reports failures", async () => {
  const { moveFolderWork } = await import('../src/fileActions');
  const missions = [
    {id:'inside',project:'test',folder:'notes/deep',tags:['pinned']},
    {id:'sibling',project:'test',folder:'notes',tags:[]},
    {id:'stuck',project:'test',folder:'notes',tags:[]},
  ];
  const sent: Array<{url:string;body:any}> = [];
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = String(input), body = init?.body ? JSON.parse(String(init.body)) : undefined;
    if (init?.method && init.method !== 'GET') {
      sent.push({url, body});
      if (url.endsWith('/api/control/missions/move') && body?.mission_ids?.includes('stuck')) {
        return new Response('busy', {status:409});
      }
      if (url.endsWith('/api/control/missions/move')) {
        return new Response(JSON.stringify({
          moved: body.mission_ids.map((mid: string) => ({ mission_id: mid, project: body.project, folder: body.folder, placement_revision: 2 })),
        }));
      }
      return new Response('{}');
    }
    return new Response(JSON.stringify(missions));
  });
  await expect(moveFolderWork('test','notes','archive/renamed')).rejects.toThrow(/stuck.*could not follow/);
  expect(sent.find(call => call.url.endsWith('/api/control/missions/move') && call.body.mission_ids.includes('inside'))?.body).toMatchObject({
    mission_ids:['inside'],
    project:'test',
    folder:'archive/renamed/deep',
  });
  expect(sent.find(call => call.url.endsWith('/api/control/missions/move') && call.body.mission_ids.length === 1 && call.body.mission_ids[0] === 'sibling')?.body).toMatchObject({
    mission_ids:['sibling'],
    project:'test',
    folder:'archive/renamed',
  });
  expect(sent.some(call => call.url.includes('/crons/far'))).toBe(false);
});

it("marks local-context transfers with { local: true } so desktop callers relocate folder work", async () => {
  const projectContext = await import("../src/projectContext");
  const spy = vi.spyOn(projectContext, "localContextFile").mockResolvedValueOnce({} as never);
  const fetch = vi.spyOn(globalThis, "fetch");
  const res = await transferProjectFile("test", "notes", "archive", false);
  expect(res).toEqual({ local: true });
  expect(didServerCascadeFolderTransfer(res)).toBe(false);
  expect(didServerCascadeFolderTransfer({ path: "archive", moved_missions: [] })).toBe(false);
  expect(didServerCascadeFolderTransfer({ path: "archive", moved_missions: [], moved_crons: 0 })).toBe(true);
  expect(didServerCascadeFolderTransfer({ local: true, moved_missions: [], moved_crons: 0 })).toBe(false);
  expect(spy).toHaveBeenCalledWith("test", "move", "notes", "archive", undefined, undefined);
  expect(fetch).not.toHaveBeenCalled();
});
