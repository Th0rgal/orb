import { execFileSync } from "node:child_process";
import { expect, test } from "@playwright/test";
import { privilegeSnapshot } from "./privilegeAccessFixture";

for (const bunkerState of [0, 2]) {
test(`Inbox surfaces Needs You and Ready for Review while keeping working agents quiet, with keyboard triage and inline reply (Bunker ${bunkerState})`, async ({
  page,
}) => {
  await page.addInitScript(() => {
    localStorage.setItem("orb.apiUrl", location.origin);
    localStorage.setItem("orb.jwt", "test-token");
    localStorage.setItem("orb-theme", "dark");
  });

  const statusUpdates: Array<{ id: string; status: string }> = [];
  const sentMessages: Array<{ id: string; content: string }> = [];
  const toolResults: Array<Record<string, unknown>> = [];

  const missions = [
    {
      id: "m-working",
      title: "Compile Lean proof on Spark",
      status: "running",
      project: "paloma",
      backend: "claudecode",
      remote_node_id: "dgx-spark",
      history: [],
      created_at: "2026-04-17T11:50:00Z",
      updated_at: "2026-04-17T11:58:00Z",
    },
    {
      id: "m-perm",
      title: "Migrate mission schema",
      status: "running",
      project: "orb",
      backend: "claudecode",
      history: [],
      created_at: "2026-04-17T11:40:00Z",
      updated_at: "2026-04-17T11:56:00Z",
    },
    {
      id: "m-question",
      title: "Design iOS Inbox gesture",
      status: "awaiting_user",
      project: "orb",
      backend: "codex",
      history: [
        { role: "user", content: "Propose the swipe gesture for Orb iOS Inbox." },
        {
          role: "assistant",
          content:
            "Should swipe-right mark the conversation as Done immediately with an Undo toast, or open a confirmation sheet?",
        },
      ],
      created_at: "2026-04-17T11:20:00Z",
      updated_at: "2026-04-17T11:52:00Z",
    },
    {
      id: "m-failed",
      title: "CTRL-G Docker/Lean inspection",
      status: "failed",
      project: "paloma",
      backend: "claudecode",
      terminal_reason: "Docker daemon unreachable in host workspace.",
      created_at: "2026-04-17T11:10:00Z",
      updated_at: "2026-04-17T11:51:00Z",
    },
    {
      id: "m-done",
      title: "Fix sidebar scroll thumb",
      status: "completed",
      project: "paloma",
      backend: "claudecode",
      history: [
        { role: "user", content: "Hide the sidebar scroll thumb until hover." },
        {
          role: "assistant",
          content:
            "Updated the scroll thumb track to remain hidden until pointer hover and verified all Playwright checks pass.",
        },
      ],
      created_at: "2026-04-17T10:00:00Z",
      updated_at: "2026-04-17T11:30:00Z",
    },
    {
      id: "m-child-fail",
      title: "Track G-4 Proof Closure",
      status: "failed",
      project: "paloma",
      parent_mission_id: "m-done",
      created_at: "2026-04-17T11:25:00Z",
      updated_at: "2026-04-17T11:32:00Z",
    },
  ];

  await page.route("**/api/**", async (route) => {
    const req = route.request();
    const url = new URL(req.url());
    const path = url.pathname;

    if (path === "/api/privilege-access") {
      await route.fulfill({ json: privilegeSnapshot(bunkerState) });
      return;
    }
    if (path === "/api/projects") {
      await route.fulfill({
        json: {
          projects: [
            { slug: "orb", title: "Orb", color: "blue" },
            { slug: "paloma", title: "Paloma", color: "amber" },
          ],
        },
      });
      return;
    }

    if (path === "/api/control/missions" && req.method() === "GET") {
      const proj = url.searchParams.get("project");
      const list = proj ? missions.filter((m) => m.project === proj) : missions;
      await route.fulfill({ json: list });
      return;
    }

    if (path === "/api/control/missions/m-perm/events") {
      await route.fulfill({
        headers: {
          "X-Orb-Events-Protocol": "1",
          "X-Has-More": "false",
          "X-Next-Cursor": "1",
          "X-Page-Max-Sequence": "1",
          "X-Max-Sequence": "1",
        },
        json: [
          {
            id: 1,
            sequence: 1,
            event_type: "tool_call",
            timestamp: "2026-10-07T11:56:00Z",
            tool_call_id: "call-perm-99",
            tool_name: "ui_native_request",
            content: JSON.stringify({
              method: "permission",
              params: {
                tool: "Bash",
                input: {
                  command: "sqlx migrate run",
                  description: "Apply the pending SQLite migration.",
                },
              },
            }),
          },
        ],
      });
      return;
    }

    if (path.endsWith("/events")) {
      await route.fulfill({
        headers: {
          "X-Orb-Events-Protocol": "1",
          "X-Has-More": "false",
        },
        json: [],
      });
      return;
    }

    if (path.endsWith("/queue") && req.method() === "GET") {
      await route.fulfill({ json: [] });
      return;
    }

    if (path === "/api/control/tool_result" && req.method() === "POST") {
      const body = req.postDataJSON() as Record<string, unknown>;
      toolResults.push(body);
      await route.fulfill({ json: { delivered: true } });
      return;
    }

    const getMissionMatch = path.match(/^\/api\/control\/missions\/([^/]+)$/);
    if (getMissionMatch && req.method() === "GET") {
      const id = decodeURIComponent(getMissionMatch[1]);
      const found = missions.find((m) => m.id === id);
      await route.fulfill({ json: found ?? { id, status: "completed", history: [] } });
      return;
    }

    const statusMatch = path.match(/^\/api\/control\/missions\/([^/]+)\/status$/);
    if (statusMatch && req.method() === "POST") {
      const id = decodeURIComponent(statusMatch[1]);
      const body = req.postDataJSON() as { status: string };
      statusUpdates.push({ id, status: body.status });
      const target = missions.find((m) => m.id === id);
      if (target) target.status = body.status;
      await route.fulfill({ json: { ok: true } });
      return;
    }

    if (path === "/api/control/message" && req.method() === "POST") {
      const body = req.postDataJSON() as { mission_id: string; content: string };
      sentMessages.push({ id: body.mission_id, content: body.content });
      const target = missions.find((m) => m.id === body.mission_id);
      if (target) {
        target.status = "running";
        target.history = [
          ...(target.history ?? []),
          { role: "user", content: body.content },
        ];
      }
      await route.fulfill({ json: { id: route.request().postDataJSON().client_message_id, queued: false } });
      return;
    }

    if (path === "/api/control/stream" && req.method() === "GET") {
      const mid = url.searchParams.get("mission");
      if (mid === "m-question" && sentMessages.some((m) => m.id === "m-question")) {
        const sseBody = [
          `event: text_delta\ndata: ${JSON.stringify({ content: "Implemented swipe-right with Undo toast.", sequence: 10 })}\n\n`,
          `event: assistant_message\ndata: ${JSON.stringify({ content: "Implemented swipe-right with Undo toast.", sequence: 11 })}\n\n`,
        ].join("");
        await route.fulfill({
          status: 200,
          headers: { "Content-Type": "text/event-stream" },
          body: sseBody,
        });
        return;
      }
      await route.fulfill({
        status: 200,
        headers: { "Content-Type": "text/event-stream" },
        body: "",
      });
      return;
    }

    await route.fulfill({ json: {} });
  });

  await page.goto("/");

  // Sidebar shows Inbox with actionable badge count (4: m-perm, m-question, m-failed, m-done; m-working & m-child-fail are quiet/grouped)
  const inboxNav = page.locator("#orb-sidebar").getByRole("button", { name: /Inbox/ });
  await expect(inboxNav).toBeVisible({ timeout: 15000 });
  await expect(inboxNav.locator(".inbox-sb-badge")).toHaveText("4");
  const gtkIds = await page.evaluate(() =>
    (window as Window & { orbInboxBadgeIds: () => string[] }).orbInboxBadgeIds().sort());
  expect(gtkIds).toEqual(["m-done", "m-failed", "m-perm", "m-question"]);
  // The pending permission is available to the mounted WebView through its observed
  // transcript. The same Core summaries alone carry no such signal on m-perm.
  const nativeIds: string[] = JSON.parse(execFileSync("python3", ["-I", "-c", `
import json, sys
sys.path.insert(0, '../lean/OrbDesktop/OrbDesktop')
from live_transport import project_inbox
rows = {m['id']: m for m in json.load(sys.stdin)}
items = project_inbox([rows.values()], {}, [{'slug': 'orb'}, {'slug': 'paloma'}], '')
print(json.dumps([r[1] for r in items if r[0] == 'U']))
`], { input: JSON.stringify(missions), encoding: "utf8" }));
  expect(nativeIds.sort()).toEqual(["m-done", "m-failed", "m-question"]);
  expect(gtkIds.filter(id => !nativeIds.includes(id))).toEqual(["m-perm"]);


  // Open Inbox via ⌘I shortcut
  await page.keyboard.press("Meta+KeyI");
  await expect(page.locator(".inbox-page h2")).toHaveText("Inbox");

  // Unread filter is selected by default
  const unreadTab = page.locator('[data-inbox-filter="unread"]');
  await expect(unreadTab).toHaveClass(/on/);
  await expect(unreadTab).toContainText("Unread");

  // Working agent is quiet behind the "1 working" pill, not in the main list
  const workingPill = page.locator(".inbox-working-pill");
  await expect(workingPill).toContainText("1 working");
  await expect(page.locator(".inbox-page")).not.toContainText("Compile Lean proof on Spark");

  // Clicking the working pill reveals the quiet working section
  await workingPill.click();
  await expect(page.locator(".working-sec")).toContainText("Compile Lean proof on Spark");
  await workingPill.click();

  // Wait for prefetched transcript on m-perm to surface the interactive Approval badge and options
  const permRow = page.locator('[data-inbox-id="m-perm"]');
  await expect(permRow.locator(".inbox-badge")).toHaveText("Approval");
  await expect(permRow.locator(".inbox-summary")).toHaveText("Apply the pending SQLite migration.");
  await expect(permRow.locator(".inbox-perm-code")).toHaveText("sqlx migrate run");

  // Press '1' to approve the permission request on the focused first row
  await page.keyboard.press("1");
  await expect.poll(() => toolResults.length).toBe(1);
  expect(toolResults[0]).toMatchObject({
    tool_call_id: "call-perm-99",
    name: "ui_native_request",
    result: { action: "accept" },
  });

  // Navigate to m-failed and press Shift+R to retry inline
  const failedRow = page.locator('[data-inbox-id="m-failed"]');
  await failedRow.hover();
  await expect(failedRow.locator(".inbox-act-btn.retry")).toContainText("Retry");
  await page.keyboard.press("Shift+KeyR");
  await expect.poll(() => sentMessages.length).toBe(1);
  expect(sentMessages[0]).toEqual({
    id: "m-failed",
    content: "Continue from where you left off.",
  });
  await expect(failedRow).toBeHidden();

  // Navigate to m-question and open unified Peek & Reply drawer with 'r'
  const questionRow = page.locator('[data-inbox-id="m-question"]');
  await questionRow.hover();
  // Verify there is no duplicate unread dot inside the row next to the project dot
  await expect(questionRow.locator(".inbox-unread-dot")).toHaveCount(0);
  await expect(questionRow.locator(".inbox-project-dot")).toHaveCount(1);
  // Verify keyboard shortcut badges are visible on row actions
  await expect(questionRow.locator(".inbox-act-btn", { hasText: "Peek & Reply" }).locator("kbd")).toHaveText("Space");
  await expect(questionRow.locator(".inbox-act-btn.done").locator("kbd")).toHaveText("E");

  await page.keyboard.press("r");
  await expect(questionRow.locator(".inbox-peek-drawer")).toBeVisible();
  await expect(questionRow.locator(".inbox-summary")).toContainText("Should swipe-right mark the conversation as Done");
  await expect(questionRow.locator(".inbox-peek-composer .composer")).toBeVisible();
  await expect(questionRow.locator(".inbox-peek-composer .plus")).toBeVisible();
  const replyInput = questionRow.locator(".inbox-peek-composer textarea");
  await expect(replyInput).toBeFocused();
  await replyInput.fill("Use swipe-right with an Undo toast.");
  await expect(questionRow.locator(".inbox-peek-composer .send")).toBeVisible();
  await replyInput.press("Enter");

  await expect.poll(() => sentMessages.length).toBe(2);
  expect(sentMessages[1]).toEqual({
    id: "m-question",
    content: "Use swipe-right with an Undo toast.",
  });
  // Peek drawer stays open after sending a message, row transitions from unread to read in-place,
  // and both the sent user message and live-streamed assistant response appear inside Peek
  await expect(questionRow).toBeVisible();
  await expect(questionRow.locator(".inbox-peek-drawer")).toBeVisible();
  await expect(questionRow).toHaveAttribute("data-inbox-unread", "false");
  await expect(questionRow.locator(".inbox-peek-transcript .user").last()).toContainText(
    "Use swipe-right with an Undo toast.",
  );
  await expect(questionRow.locator(".inbox-peek-transcript .st-text").last()).toContainText(
    "Implemented swipe-right with Undo toast.",
  );
  // Close the Peek drawer on m-question with Escape
  await replyInput.press("Escape");
  await expect(questionRow.locator(".inbox-peek-drawer")).toBeHidden();

  // Verify m-done shows the Asked/outcome overview, omits redundant Completed badge, shows failed child track pill, and supports Space unified peek & reply preview
  const doneRow = page.locator('[data-inbox-id="m-done"]');
  await expect(doneRow.locator(".inbox-task-text")).toHaveCount(0);
  await expect(doneRow.locator(".inbox-badge")).toHaveCount(0);
  await expect(doneRow.locator(".inbox-summary")).toContainText(
    "Updated the scroll thumb track to remain hidden until pointer hover and verified all Playwright checks pass.",
  );
  await expect(doneRow.locator(".inbox-child-pill.failed")).toContainText(
    "1 track failed: Track G-4 Proof Closure",
  );
  await doneRow.hover();

  // Verify the triage toolbar sits in the header row and never overlaps the summary or task text
  const toolbarBox = await doneRow.locator(".inbox-triage-btns").boundingBox();
  const summaryBox = await doneRow.locator(".inbox-summary").boundingBox();
  expect(toolbarBox).not.toBeNull();
  expect(summaryBox).not.toBeNull();
  expect(toolbarBox!.y + toolbarBox!.height).toBeLessThanOrEqual(summaryBox!.y + 4);

  await page.keyboard.press("Space");
  await expect(doneRow.locator(".inbox-peek-drawer")).toBeVisible();
  await expect(doneRow.locator(".inbox-mission-context")).not.toHaveAttribute("open", "");
  await doneRow.locator(".inbox-mission-context summary").click();
  await doneRow.getByRole("button", { name: "Original conversation", exact: true }).click();
  await expect(doneRow.locator(".inbox-task-text")).toHaveText("Hide the sidebar scroll thumb until hover.");
  await expect(doneRow.locator(".inbox-peek-transcript .user")).toContainText(
    "Hide the sidebar scroll thumb until hover.",
  );
  // Verify there is no legacy vertical .inbox-peek-role.user box
  await expect(doneRow.locator(".inbox-peek-role")).toHaveCount(0);
  await expect(doneRow.locator(".inbox-peek-transcript .st-text")).toContainText(
    "Updated the scroll thumb track to remain hidden",
  );
  await expect(doneRow.locator(".inbox-mission-context")).not.toContainText(
    "Updated the scroll thumb track to remain hidden",
  );
  // Verify the Peek scroll container is anchored to the bottom on open
  const scrollMetrics = await doneRow.locator(".inbox-peek-scroll").evaluate((el) => ({
    scrollTop: el.scrollTop,
    clientHeight: el.clientHeight,
    scrollHeight: el.scrollHeight,
  }));
  expect(scrollMetrics.scrollTop + scrollMetrics.clientHeight).toBeGreaterThanOrEqual(
    scrollMetrics.scrollHeight - 8,
  );
  await page.keyboard.press("Escape");
  await expect(doneRow.locator(".inbox-peek-drawer")).toBeHidden();

  // Mark m-done as Done with 'e'; exercise keyboard and toast-button Undo.
  await page.keyboard.press("e");
  await expect(doneRow).toBeHidden();
  await expect(page.locator('.inbox-row.focused .inbox-row-title-btn')).toBeFocused();
  // A real fleet warning may coexist with Undo. Assert both independently;
  // never dismiss the security warning to make a singleton toast selector pass.
  const doneToast = page.locator(".toast").filter({ hasText: "Marked Fix sidebar scroll thumb done" });
  await expect(doneToast).toHaveCount(1);
  await expect(doneToast).toContainText("Undo");
  await expect(page.getByTestId("bunker-mode-notice-card")).toHaveCount(bunkerState > 0 ? 1 : 0);
  if (bunkerState > 0) await expect(page.getByTestId("bunker-mode-notice-card")).toContainText("Hard Lockdown");
  await expect.poll(() => statusUpdates.at(-1)).toEqual({
    id: "m-done",
    status: "acknowledged",
  });

  if (bunkerState > 0) {
    await doneToast.getByRole("button", { name: "Undo" }).click();
  } else {
    await page.keyboard.press("z");
  }
  await expect.poll(() => statusUpdates.at(-1)).toEqual({
    id: "m-done",
    status: "paused",
  });
  await expect(doneRow).toBeVisible();
  if (bunkerState > 0) await expect(page.getByTestId("bunker-mode-notice-card")).toBeVisible();

  // The compact settings control keeps the current model in its accessible label and opens Agents → Inbox & summaries.
  const modelPill = page.locator(".inbox-model-pill");
  await expect(modelPill).toHaveAttribute("aria-label", "Inbox settings (AI · builtin/smart)");
  await modelPill.click();
  await expect(page.locator(".settings-page > .s-inner > h2")).toHaveText("Agents");
  await expect(page.getByRole("tab", { name: "Inbox & summaries", exact: true })).toHaveAttribute("aria-selected", "true");
  await expect(page.getByLabel("AI summaries", { exact: true })).toHaveValue("builtin/smart");
});
}

test("Inbox Peek renders shared Transcript with inline images, attached context, WorkFold, and bottom-anchored scroll without reset on poll", async ({
  page,
}) => {
  await page.addInitScript(() => {
    localStorage.setItem("orb.apiUrl", location.origin);
    localStorage.setItem("orb.jwt", "test-token");
    localStorage.setItem("orb-theme", "dark");
  });

  const tinyPngDataUrl =
    "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

  const userPrompt = [
    "[Image #1] Lorsque j'ajoute une image dans l'application de bureau, cela devrait aussi m'ajouter l'image comme dans un bloc.",
    "",
    `[Image #1] [Uploaded: ${tinyPngDataUrl}]`,
    "",
    "<!-- paloma:attachment:11111111-2222-3333-4444-555555555555 -->",
    "Attached context: read `.paloma/messages/11111111-2222-3333-4444-555555555555/.paloma/attach.md` (paths in that manifest are relative to `.paloma/messages/11111111-2222-3333-4444-555555555555`).",
  ].join("\n");

  const longAssistantReply = [
    "### Analyse & Correctif",
    "",
    "1. Réutilisation du composant `<Transcript>` dans `orb/src/Inbox.tsx` afin de partager exactement le rendu de `MissionView`.",
    "2. Prise en charge native des miniatures `<MessageImage>` avec `<Lightbox>` et du badge `Attached context`.",
    "3. Ancrage du scroll en bas à l'ouverture sur le dernier message et suppression des remounts DOM lors des polls.",
    "",
    "```tsx",
    "export function renderPeekTranscript(items: StreamItem[]) {",
    "  return <Transcript items={items} />;",
    "}",
    "```",
    "",
    "Paragraphe supplémentaire 1 pour dépasser la hauteur de 360px du conteneur de défilement et vérifier que le scroll démarre bien tout en bas.",
    "",
    "Paragraphe supplémentaire 2 : toutes les vérifications unitaires et navigateur passent sans aucun clignotement.",
    "",
    "Paragraphe final visible tout en bas du tiroir Peek.",
  ].join("\n");

  const missions = [
    {
      id: "m-peek-rich",
      title: "Tu travailles sur l'ORB, enfin anciennement sandbox.sh",
      status: "completed",
      project: "orb",
      backend: "claudecode",
      history: [
        { role: "user", content: userPrompt },
        { role: "assistant", content: longAssistantReply },
      ],
      created_at: "2026-10-08T12:00:00Z",
      updated_at: "2026-10-08T12:30:00Z",
    },
  ];

  await page.route("**/api/**", async (route) => {
    const req = route.request();
    const url = new URL(req.url());
    const path = url.pathname;

    if (path === "/api/projects") {
      await route.fulfill({
        json: { projects: [{ slug: "orb", title: "Sandboxed", color: "blue" }] },
      });
      return;
    }
    if (path === "/api/control/missions" && req.method() === "GET") {
      await route.fulfill({ json: missions });
      return;
    }
    if (path === "/api/control/missions/m-peek-rich/events") {
      await route.fulfill({
        headers: {
          "X-Orb-Events-Protocol": "1",
          "X-Has-More": "false",
          "X-Next-Cursor": "3",
          "X-Page-Max-Sequence": "3",
          "X-Max-Sequence": "3",
        },
        json: [
          {
            id: 1,
            sequence: 1,
            event_type: "user_message",
            timestamp: "2026-10-08T12:00:00Z",
            content: userPrompt,
          },
          {
            id: 2,
            sequence: 2,
            event_type: "tool_call",
            timestamp: "2026-10-08T12:05:00Z",
            tool_call_id: "call-edit-1",
            tool_name: "Edit",
            content: JSON.stringify({ file_path: "orb/src/Inbox.tsx" }),
          },
          {
            id: 3,
            sequence: 3,
            event_type: "tool_result",
            timestamp: "2026-10-08T12:05:02Z",
            tool_call_id: "call-edit-1",
            tool_name: "Edit",
            content: "ok",
          },
          {
            id: 4,
            sequence: 4,
            event_type: "agent_message",
            timestamp: "2026-10-08T12:30:00Z",
            content: longAssistantReply,
          },
        ],
      });
      return;
    }
    if (path.endsWith("/queue") && req.method() === "GET") {
      await route.fulfill({ json: [] });
      return;
    }
    await route.fulfill({ json: {} });
  });

  await page.goto("/");
  const inboxNav = page.locator("#orb-sidebar").getByRole("button", { name: /Inbox/ });
  await expect(inboxNav).toBeVisible({ timeout: 15000 });
  await page.keyboard.press("Meta+KeyI");
  const row = page.locator('[data-inbox-id="m-peek-rich"]');
  await expect(row).toBeVisible();

  // Verify legacy "Sandboxed" project title for slug "orb" is normalized to "Orb"
  await expect(row.locator(".inbox-project-name")).toHaveText("Orb");

  // Open Peek drawer
  await row.locator(".inbox-row-title-btn").focus();
  await page.keyboard.press("Space");
  const drawer = row.locator(".inbox-peek-drawer");
  await expect(drawer).toBeVisible();

  // Verify shared Composer is rendered inside Peek with "Send follow-up" placeholder and + attachment button
  const composer = drawer.locator(".inbox-peek-composer .composer");
  await expect(composer).toBeVisible();
  await expect(composer.locator(".plus")).toBeVisible();
  await expect(composer.locator("textarea")).toHaveAttribute("placeholder", /Send follow-up/);

  // The default compact preview fits; expanding optional context may scroll the page.
  const pageScrollMetrics = await page.locator(".inbox-page").evaluate((el) => ({
    scrollHeight: el.scrollHeight,
    clientHeight: el.clientHeight,
  }));
  expect(pageScrollMetrics.scrollHeight).toBeLessThanOrEqual(pageScrollMetrics.clientHeight);

  await expect(row.locator(".inbox-mission-context")).not.toHaveAttribute("open", "");
  await row.locator(".inbox-mission-context summary").click();
  await drawer.getByRole("button", { name: "Original conversation", exact: true }).click();
  // Verify the Asked row stripped [Image #1] and [Uploaded: ...] cleanly.
  await expect(row.locator(".inbox-task-text")).toContainText(
    "Lorsque j'ajoute une image dans l'application de bureau",
  );
  await expect(row.locator(".inbox-task-text")).not.toContainText("[Uploaded:");

  // Verify shared Transcript elements render: .user bubble, .message-image thumbnail, .user-context badge, .st-work fold, and .st-text Markdown
  const userBubble = drawer.locator(".inbox-peek-transcript .user");
  await expect(userBubble).toBeVisible();
  await expect(userBubble.locator(".message-image img")).toBeVisible();
  await expect(userBubble.locator(".message-image span")).toHaveText("#1");
  await expect(userBubble.locator(".user-context")).toHaveText("Attached context");
  await expect(drawer.locator(".inbox-peek-transcript .st-work")).toContainText("Edited 1 file");
  await expect(drawer.locator(".inbox-peek-transcript .st-text")).toContainText(
    "Paragraphe final visible tout en bas du tiroir Peek.",
  );

  // Verify scroll started at the bottom (on the latest message)
  const scroller = drawer.locator(".inbox-peek-scroll");
  await expect
    .poll(async () => {
      const m = await scroller.evaluate((el) => ({
        top: el.scrollTop,
        ch: el.clientHeight,
        sh: el.scrollHeight,
      }));
      return m.sh > m.ch && m.top + m.ch >= m.sh - 8;
    })
    .toBe(true);

  if (process.env.ORB_SCREENSHOT_DIR) {
    await page.screenshot({
      path: `${process.env.ORB_SCREENSHOT_DIR}/orb-desktop-inbox-rich-peek.png`,
    });
  }

  // Tag the DOM node inside .inbox-peek-transcript, scroll up to 40px, and wait across a 5.5s poll cycle
  // to verify neither DOM identity nor scrollTop resets/blinks.
  await scroller.evaluate((el) => {
    (el.querySelector(".user") as HTMLElement & { __peekTag?: string }).__peekTag = "alive";
    el.scrollTop = 40;
    el.dispatchEvent(new Event("scroll"));
  });
  await page.waitForTimeout(5500);
  const afterPoll = await scroller.evaluate((el) => ({
    scrollTop: el.scrollTop,
    tag: (el.querySelector(".user") as HTMLElement & { __peekTag?: string })?.__peekTag,
  }));
  expect(afterPoll.tag).toBe("alive");
  expect(afterPoll.scrollTop).toBe(40);

  if (process.env.ORB_SCREENSHOT_DIR) {
    await scroller.evaluate((el) => {
      el.scrollTop = 0;
    });
    await page.screenshot({
      path: `${process.env.ORB_SCREENSHOT_DIR}/orb-desktop-inbox-rich-peek-top.png`,
    });
  }
});

test("Inbox renders live production missions and projects when ORB_INBOX_PROD=1", async ({ page }) => {
  test.skip(process.env.ORB_INBOX_PROD !== "1", "Opt-in live production verification");
  const { readFileSync } = await import("node:fs");
  const { homedir } = await import("node:os");
  const { join } = await import("node:path");
  const conn = JSON.parse(readFileSync(join(homedir(), ".orb/connection.json"), "utf8")) as {
    api_url: string;
    token: string;
  };
  await page.addInitScript(
    ({ apiUrl, token }) => {
      localStorage.setItem("orb.apiUrl", apiUrl);
      localStorage.setItem("orb.jwt", token);
      localStorage.setItem("orb-theme", "dark");
    },
    { apiUrl: conn.api_url, token: conn.token },
  );

  await page.goto("/");
  const inboxNav = page.locator("#orb-sidebar").getByRole("button", { name: /Inbox/ });
  await expect(inboxNav).toBeVisible({ timeout: 15000 });
  await inboxNav.click();
  await expect(page.locator(".inbox-page h2")).toHaveText("Inbox");
  // Wait for skeleton to finish and real production rows or zero state to appear
  await expect(page.locator(".inbox-skeleton")).toBeHidden({ timeout: 15000 });
  await page
    .locator('.inbox-summary[title^="AI summary"]')
    .first()
    .waitFor({ state: "attached", timeout: 12000 })
    .catch(() => {});
  await page.waitForTimeout(4500);
  const outDir = process.env.ORB_SCREENSHOT_DIR;
  if (outDir) {
    await page.screenshot({ path: join(outDir, "orb-desktop-inbox-prod-dark.png") });
    const firstRow = page.locator(".inbox-row").first();
    if ((await firstRow.count()) > 0) {
      await firstRow.hover();
      await firstRow.locator(".inbox-act-btn", { hasText: "Peek & Reply" }).click();
      await expect(firstRow.locator(".inbox-peek-drawer")).toBeVisible();
      await page.waitForTimeout(500);
      await page.screenshot({ path: join(outDir, "orb-desktop-inbox-prod-peek.png") });
      await firstRow.locator(".inbox-act-btn", { hasText: "Close" }).click();
    }
    await page.evaluate(() => {
      document.documentElement.dataset.theme = "light";
      localStorage.setItem("orb-theme", "light");
    });
    await page.waitForTimeout(300);
    await page.screenshot({ path: join(outDir, "orb-desktop-inbox-prod-light.png") });
  }
});


test("badge hydrates before opening Inbox and reloads receipts on account switch", async ({ page }) => {
  const token = (sub: string) => `header.${Buffer.from(JSON.stringify({ sub })).toString("base64url")}.fixture`;
  const ben = token("ben");
  const thomas = token("thomas");
  const stamp = Date.parse("2026-10-10T00:00:00Z");
  const missions = ["a", "b", "c", "d", "e", "f"].map((id, index) => ({
    id, title: id, project: "default", status: index < 4 ? "completed" : "running",
    backend: "claudecode", updated_at: new Date(stamp).toISOString(), history: [],
  }));
  await page.addInitScript(jwt => {
    localStorage.setItem("orb.apiUrl", location.origin);
    localStorage.setItem("orb.jwt", jwt);
  }, ben);
  let releaseBen!: () => void;
  const pendingBen = new Promise<void>(resolve => { releaseBen = resolve; });
  let benAttempts = 0;
  await page.route("**/api/**", async route => {
    const path = new URL(route.request().url()).pathname;
    if (path === "/api/control/inbox-state") {
      const isBen = route.request().headers().authorization === `Bearer ${ben}`;
      if (isBen) {
        if (++benAttempts === 1) return route.fulfill({ status: 503 });
        await pendingBen;
      }
      return route.fulfill({ json: {
        preferences: { aiSummary: false, includeAutonomous: false, model: "builtin/smart" },
        ...(isBen ? { "seen:a": stamp, "seen:b": stamp, "seen:c": stamp } : { "seen:d": stamp }),
      } });
    }
    if (path === "/api/projects") return route.fulfill({ json: { projects: [{ slug: "default", title: "Default" }] } });
    if (path === "/api/control/missions") return route.fulfill({ json: missions });
    if (path === "/api/control/stream") return route.fulfill({ contentType: "text/event-stream", body: "" });
    return route.fulfill({ json: {} });
  });
  await page.goto("/");
  const nav = page.locator("#orb-sidebar").getByRole("button", { name: /^Inbox/ });
  const ids = () => page.evaluate(() =>
    (window as Window & { orbInboxBadgeIds: () => string[] }).orbInboxBadgeIds().sort());
  await expect(nav).toBeVisible();
  await expect.poll(() => benAttempts).toBe(1);
  await expect.poll(async () => {
    await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
    return benAttempts;
  }).toBe(2);
  await expect(nav.locator(".inbox-sb-badge")).toHaveCount(0);
  releaseBen();
  await expect.poll(ids).toEqual(["d"]);
  await nav.click();
  await expect(page.locator(".inbox-page h2")).toHaveText("Inbox");
  await expect(nav.locator(".inbox-sb-badge")).toHaveText("1");
  await page.evaluate(async jwt => {
    const modulePath = "/src/api.ts";
    const api = await import(modulePath);
    api.setConnection(location.origin, jwt, { persist: false });
  }, thomas);
  await expect.poll(ids).toEqual(["a", "b", "c"]);
  await expect(nav.locator(".inbox-sb-badge")).toHaveText("3");
});

test("cold startup publishes its first numeric badge after the late project window", async ({ page }) => {
  await page.addInitScript(() => {
    localStorage.setItem("orb.apiUrl", location.origin);
    localStorage.setItem("orb.jwt", "fixture");
    const receipt = { shellMs: 0, counts: [] as { count: string; ms: number; ids: string[] }[] };
    Object.assign(window, { startupReceipt: receipt });
    new MutationObserver(() => {
      const nav = document.querySelector('#orb-sidebar .inbox-sb-badge');
      if (!receipt.shellMs && document.querySelector("#orb-sidebar button")) receipt.shellMs = performance.now();
      const count = nav?.textContent;
      if (count && count !== receipt.counts.at(-1)?.count) {
        const ids = (window as Window & { orbInboxBadgeIds(): string[] }).orbInboxBadgeIds().sort();
        receipt.counts.push({ count, ms: performance.now(), ids });
      }
    }).observe(document, { subtree: true, childList: true, characterData: true });
  });
  const row = (id: string, project: string, status: string, extra = {}) => ({
    id, title: id, project, status, backend: "claudecode", updated_at: "2026-10-10T10:00:00Z", ...extra,
  });
  const current = [row("question", "first", "awaiting_user"), row("seen", "first", "completed"),
    ...Array.from({ length: 198 }, (_, i) => row("worker-" + i, "first", "running"))];
  const late = [row("older", "late", "awaiting_user"),
    row("automatic", "late", "failed", { origin: "hermes" })];
  let release!: () => void;
  const gate = new Promise<void>(resolve => { release = resolve; });
  let waiting = false;
  await page.route("**/api/**", async route => {
    const url = new URL(route.request().url()), path = url.pathname, q = url.searchParams;
    if (path === "/api/control/inbox-state") return route.fulfill({ json: {
      "seen:seen": Date.parse("2026-10-11"), preferences: { includeAutonomous: true, aiSummary: false, model: "builtin/smart" },
    } });
    if (path === "/api/projects") return route.fulfill({ json: { projects: ["first", "late"].map(slug => ({ slug, title: slug })) } });
    if (path === "/api/control/missions") {
      if (q.get("project") === "late") { waiting = true; await gate; }
      const rows = q.get("project") === "late" ? late : q.has("status") ? current.slice(1, 2) : current;
      const offset = Number(q.get("offset") ?? 0);
      return route.fulfill({ json: rows.slice(offset, offset + Number(q.get("limit") ?? 200)) });
    }
    if (path.endsWith("/events")) return route.fulfill({ headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false" }, json: [] });
    if (path === "/api/control/stream") return route.fulfill({ contentType: "text/event-stream", body: "" });
    return route.fulfill({ json: {} });
  });
  await page.goto("/");
  const nav = page.locator("#orb-sidebar").getByRole("button", { name: /^Inbox/ });
  await expect(nav).toBeVisible({ timeout: 15000 });
  await expect.poll(() => waiting).toBe(true);
  // Confirm the receipt has actually been applied while the project is held.
  await page.waitForFunction(() => {
    const key = "orb.btw:v1:" + JSON.stringify([location.origin, "authenticated", "mission-seen:shared-v1"]);
    return JSON.parse(localStorage.getItem(key) ?? "{}").seen === Date.parse("2026-10-11");
  });
  const ids = () => page.evaluate(() => (window as Window & { orbInboxBadgeIds(): string[] }).orbInboxBadgeIds().sort());
  await expect(page.locator(".inbox-page")).toHaveCount(0);
  const earlyIds = await ids();
  release();
  const expected = ["automatic", "older", "question"];
  await expect.poll(ids).toEqual(expected);
  const before = await ids();
  await nav.click();
  await expect(page.locator(".inbox-page h2")).toHaveText("Inbox");
  const after = await ids();
  const receipt = await page.evaluate(() => (window as Window & {
    startupReceipt: { shellMs: number; counts: { count: string; ms: number; ids: string[] }[] }
  }).startupReceipt);
  const evidence = JSON.stringify({ earlyIds, before, after, ...receipt });
  await test.info().attach("inbox-cold-start.json", { body: evidence, contentType: "application/json" });
  console.log("Inbox cold startup", evidence);
  expect(after).toEqual(before);
  expect(earlyIds).toEqual([]);
  expect(receipt.counts.map(x => [x.count, x.ids])).toEqual([["3", expected]]);
  expect(receipt.shellMs).toBeGreaterThan(0);
  expect(receipt.shellMs).toBeLessThan(receipt.counts[0].ms);
});
