import type { Mission, QueuedMessage } from "../api";
import type { SideEvent } from "../sideQuestionClient";
import type { StoredEvent } from "../stream";
import { createDemoFixtures, DEMO_NOW_ISO, type DemoPresetData } from "./demoFixtures";
import { getDemoConfig, registerDemoResetHook, type DemoPreset } from "./demoMode";

const ENCODER = new TextEncoder();

interface StreamSubscriber {
  missionFilter: string | null;
  send: (eventType: string, payload: Record<string, unknown>) => void;
  close: () => void;
}

class DemoState {
  data: DemoPresetData;
  nextEventId = 50_000;
  subscribers = new Set<StreamSubscriber>();
  activeTimers = new Set<ReturnType<typeof setTimeout>>();

  constructor(preset: DemoPreset) {
    this.data = createDemoFixtures(preset);
  }

  reset(preset: DemoPreset): void {
    for (const timer of this.activeTimers) clearTimeout(timer);
    this.activeTimers.clear();
    for (const sub of this.subscribers) sub.close();
    this.subscribers.clear();
    this.nextEventId = 50_000;
    this.data = createDemoFixtures(preset);
  }

  schedule(fn: () => void, ms: number, signal?: AbortSignal): ReturnType<typeof setTimeout> | null {
    if (signal?.aborted) return null;
    const handle = setTimeout(() => {
      this.activeTimers.delete(handle);
      if (!signal?.aborted) fn();
    }, ms);
    this.activeTimers.add(handle);
    if (signal) {
      const onAbort = () => {
        clearTimeout(handle);
        this.activeTimers.delete(handle);
      };
      signal.addEventListener("abort", onAbort, { once: true });
    }
    return handle;
  }

  broadcast(missionId: string, eventType: string, payload: Record<string, unknown>): void {
    for (const sub of this.subscribers) {
      if (!sub.missionFilter || sub.missionFilter === missionId) {
        sub.send(eventType, { mission_id: missionId, ...payload });
      }
    }
  }

  appendEvent(missionId: string, partial: Omit<StoredEvent, "id" | "sequence" | "mission_id" | "timestamp"> & { timestamp?: string }): StoredEvent {
    const list = this.data.eventsByMission[missionId] ?? (this.data.eventsByMission[missionId] = []);
    const nextSeq = (list.at(-1)?.sequence ?? 0) + 1;
    const ev: StoredEvent = {
      id: this.nextEventId++,
      mission_id: missionId,
      sequence: nextSeq,
      timestamp: partial.timestamp ?? DEMO_NOW_ISO,
      event_type: partial.event_type,
      content: partial.content,
      ...(partial.event_id ? { event_id: partial.event_id } : {}),
      ...(partial.tool_call_id ? { tool_call_id: partial.tool_call_id } : {}),
      ...(partial.tool_name ? { tool_name: partial.tool_name } : {}),
      ...(partial.metadata ? { metadata: partial.metadata } : {}),
    };
    list.push(ev);
    return ev;
  }
}

let state: DemoState | null = null;

function getState(): DemoState {
  const cfg = getDemoConfig();
  if (!state || state.data.preset !== cfg.preset) {
    if (state) state.reset(cfg.preset);
    else state = new DemoState(cfg.preset);
  }
  return state;
}

registerDemoResetHook((preset: DemoPreset) => {
  if (state) state.reset(preset);
  else state = new DemoState(preset);
});

export function getActiveDemoTimerCount(): number {
  return state ? state.activeTimers.size : 0;
}

export function getDemoFixturesSnapshot(): DemoPresetData {
  return getState().data;
}

function jsonResponse(body: unknown, status = 200, extraHeaders?: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "X-Orb-Demo": "1",
      ...(extraHeaders ?? {}),
    },
  });
}

function notFound(path: string): Response {
  return jsonResponse({ error: "not_found", path, demo: true }, 404);
}

function parseBody(init?: RequestInit): Record<string, unknown> {
  if (!init?.body) return {};
  if (typeof init.body === "string") {
    try {
      const parsed = JSON.parse(init.body);
      return parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : {};
    } catch {
      return {};
    }
  }
  return {};
}

function sseFrame(event: string | null, data: unknown): Uint8Array {
  const lines: string[] = [];
  if (event) lines.push(`event: ${event}`);
  lines.push(`data: ${JSON.stringify(data)}`);
  return ENCODER.encode(`${lines.join("\n")}\n\n`);
}

function createControlStreamResponse(url: URL, signal?: AbortSignal): Response {
  const s = getState();
  const cfg = getDemoConfig();
  const missionFilter = url.searchParams.get("mission_id");
  const localTimers = new Set<ReturnType<typeof setTimeout>>();

  let subRef: StreamSubscriber | null = null;
  let closed = false;

  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      const cleanup = () => {
        if (closed) return;
        closed = true;
        for (const t of localTimers) {
          clearTimeout(t);
          s.activeTimers.delete(t);
        }
        localTimers.clear();
        if (subRef) {
          s.subscribers.delete(subRef);
          subRef = null;
        }
        try {
          controller.close();
        } catch {
          /* already closed */
        }
      };

      const safeEnqueue = (chunk: Uint8Array) => {
        if (closed) return;
        try {
          controller.enqueue(chunk);
        } catch {
          cleanup();
        }
      };

      subRef = {
        missionFilter,
        send(eventType, payload) {
          safeEnqueue(sseFrame(eventType, payload));
        },
        close: cleanup,
      };
      s.subscribers.add(subRef);

      if (signal) {
        if (signal.aborted) {
          cleanup();
          return;
        }
        signal.addEventListener("abort", cleanup, { once: true });
      }

      // Initial connected frame
      safeEnqueue(sseFrame("connected", { demo: true, preset: cfg.preset, at: DEMO_NOW_ISO }));

      // In stress preset (when not frozen), emit deterministic rapid streaming deltas
      if (cfg.preset === "stress" && !cfg.freeze && (!missionFilter || missionFilter === "demo-stress-scroll")) {
        const chunks = [
          "Checking scroll-lock anchor ",
          "under rapid streaming deltas ",
          "(batch 1/3 — viewport pinned)... ",
          "verified 0px drift.",
        ];
        chunks.forEach((delta, idx) => {
          const t = s.schedule(
            () => {
              localTimers.delete(t!);
              safeEnqueue(
                sseFrame("text_delta", {
                  mission_id: "demo-stress-scroll",
                  content: delta,
                  mode: "delta",
                  delta,
                  at: DEMO_NOW_ISO,
                }),
              );
            },
            25 * (idx + 1),
            signal,
          );
          if (t) localTimers.add(t);
        });
      }
    },
    cancel() {
      closed = true;
      for (const t of localTimers) {
        clearTimeout(t);
        s.activeTimers.delete(t);
      }
      localTimers.clear();
      if (subRef) {
        s.subscribers.delete(subRef);
        subRef = null;
      }
    },
  });

  return new Response(stream, {
    status: 200,
    headers: {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      "X-Orb-Demo": "1",
    },
  });
}

function createBtwStreamResponse(missionId: string, question: string, signal?: AbortSignal): Response {
  const s = getState();
  const cfg = getDemoConfig();
  const answer = `Demo /btw answer for "${question.trim().slice(0, 80)}": checked mission ${missionId} in ${cfg.preset} preset — main agent state is unaffected.`;
  const tokens = answer.match(/\S+\s*/g) ?? [answer];
  const localTimers = new Set<ReturnType<typeof setTimeout>>();
  let closed = false;

  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      const cleanup = () => {
        if (closed) return;
        closed = true;
        for (const t of localTimers) {
          clearTimeout(t);
          s.activeTimers.delete(t);
        }
        localTimers.clear();
        try {
          controller.close();
        } catch {
          /* already closed */
        }
      };

      const push = (ev: SideEvent) => {
        if (closed) return;
        try {
          controller.enqueue(sseFrame(null, ev));
        } catch {
          cleanup();
        }
      };

      if (signal) {
        if (signal.aborted) {
          cleanup();
          return;
        }
        signal.addEventListener("abort", cleanup, { once: true });
      }

      push({ type: "start", model: "google-ai-ultra/gemini-4-neon", startedAt: DEMO_NOW_ISO });
      const delayStep = cfg.freeze ? 0 : 12;

      if (delayStep === 0) {
        for (const token of tokens) push({ type: "delta", text: token });
        push({ type: "done", answer });
        const list = s.data.btwHistoryByMission[missionId] ?? (s.data.btwHistoryByMission[missionId] = []);
        list.push({ id: `btw-${Date.now()}`, question, answer, at: DEMO_NOW_ISO });
        cleanup();
        return;
      }

      tokens.forEach((token, idx) => {
        const t = s.schedule(
          () => {
            localTimers.delete(t!);
            push({ type: "delta", text: token });
            if (idx === tokens.length - 1) {
              push({ type: "done", answer });
              const list = s.data.btwHistoryByMission[missionId] ?? (s.data.btwHistoryByMission[missionId] = []);
              list.push({ id: `btw-${s.nextEventId++}`, question, answer, at: DEMO_NOW_ISO });
              cleanup();
            }
          },
          delayStep * (idx + 1),
          signal,
        );
        if (t) localTimers.add(t);
      });
    },
    cancel() {
      closed = true;
      for (const t of localTimers) {
        clearTimeout(t);
        s.activeTimers.delete(t);
      }
      localTimers.clear();
    },
  });

  return new Response(stream, {
    status: 200,
    headers: {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      "X-Orb-Demo": "1",
    },
  });
}

function createMessageStreamResponse(missionId: string, content: string, signal?: AbortSignal): Response {
  const s = getState();
  const cfg = getDemoConfig();
  const userEv = s.appendEvent(missionId, {
    event_type: "user_message",
    content,
  });
  const replyText = `Demo reply (${cfg.preset}): received "${content.trim().slice(0, 120)}". All invariants remain green.`;
  const tokens = replyText.match(/\S+\s*/g) ?? [replyText];
  const localTimers = new Set<ReturnType<typeof setTimeout>>();
  let closed = false;

  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      const cleanup = () => {
        if (closed) return;
        closed = true;
        for (const t of localTimers) {
          clearTimeout(t);
          s.activeTimers.delete(t);
        }
        localTimers.clear();
        try {
          controller.close();
        } catch {
          /* already closed */
        }
      };

      const push = (eventType: string, payload: Record<string, unknown>) => {
        if (closed) return;
        try {
          controller.enqueue(sseFrame(eventType, payload));
        } catch {
          cleanup();
        }
      };

      if (signal) {
        if (signal.aborted) {
          cleanup();
          return;
        }
        signal.addEventListener("abort", cleanup, { once: true });
      }

      push("user_message", { mission_id: missionId, sequence: userEv.sequence, content });
      const step = cfg.freeze ? 0 : 12;

      const finish = () => {
        const assistantEv = s.appendEvent(missionId, {
          event_type: "assistant_message",
          content: replyText,
          metadata: { success: true },
        });
        push("assistant_message", {
          mission_id: missionId,
          sequence: assistantEv.sequence,
          content: replyText,
          success: true,
          at: DEMO_NOW_ISO,
        });
        s.broadcast(missionId, "assistant_message", {
          sequence: assistantEv.sequence,
          content: replyText,
          success: true,
          at: DEMO_NOW_ISO,
        });
        cleanup();
      };

      if (step === 0) {
        for (const token of tokens) {
          push("text_delta", { mission_id: missionId, content: token, mode: "delta", delta: token });
        }
        finish();
        return;
      }

      tokens.forEach((token, idx) => {
        const t = s.schedule(
          () => {
            localTimers.delete(t!);
            push("text_delta", { mission_id: missionId, content: token, mode: "delta", delta: token });
            s.broadcast(missionId, "text_delta", { content: token, mode: "delta", delta: token });
            if (idx === tokens.length - 1) finish();
          },
          step * (idx + 1),
          signal,
        );
        if (t) localTimers.add(t);
      });
    },
    cancel() {
      closed = true;
      for (const t of localTimers) {
        clearTimeout(t);
        s.activeTimers.delete(t);
      }
      localTimers.clear();
    },
  });

  return new Response(stream, {
    status: 200,
    headers: {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      "X-Orb-Demo": "1",
    },
  });
}

function handleMissionEvents(missionId: string, url: URL): Response {
  const s = getState();
  const all = s.data.eventsByMission[missionId];
  if (!all) return notFound(url.pathname);

  const sinceRaw = url.searchParams.get("since") ?? url.searchParams.get("since_seq");
  const beforeRaw = url.searchParams.get("before") ?? url.searchParams.get("before_seq");
  const limitRaw = url.searchParams.get("limit");
  const limit = Math.max(1, Math.min(500, Number(limitRaw) || 200));

  let filtered = all;
  if (sinceRaw !== null) {
    const since = Number(sinceRaw);
    if (Number.isFinite(since)) filtered = filtered.filter((ev) => ev.sequence > since);
  }
  if (beforeRaw !== null) {
    const before = Number(beforeRaw);
    if (Number.isFinite(before)) filtered = filtered.filter((ev) => ev.sequence < before);
  }

  const hasMore = filtered.length > limit;
  const page = hasMore ? filtered.slice(filtered.length - limit) : filtered;
  const maxSeq = all.at(-1)?.sequence ?? 0;
  const pageMax = page.at(-1)?.sequence ?? maxSeq;
  const nextCursor = page.length > 0 ? page[0].sequence : 0;

  return jsonResponse(page, 200, {
    "X-Orb-Events-Protocol": "1",
    "X-Has-More": hasMore ? "true" : "false",
    "X-Next-Cursor": String(nextCursor),
    "X-Page-Max-Sequence": String(pageMax),
    "X-Max-Sequence": String(maxSeq),
  });
}

export async function handleDemoRequest(pathOrUrl: string, init?: RequestInit): Promise<Response> {
  const s = getState();
  const method = (init?.method ?? "GET").toUpperCase();
  const url = pathOrUrl.startsWith("http://") || pathOrUrl.startsWith("https://")
    ? new URL(pathOrUrl)
    : new URL(pathOrUrl.startsWith("/") ? pathOrUrl : `/${pathOrUrl}`, "https://demo.orb.local");
  const pathname = url.pathname;

  // Health & Auth
  if (pathname === "/api/health" && method === "GET") {
    return jsonResponse(s.data.health);
  }
  if (pathname === "/api/auth/me" && method === "GET") {
    return jsonResponse(s.data.authMe);
  }

  // Projects
  if (pathname === "/api/projects") {
    if (method === "GET") {
      return jsonResponse({ projects: s.data.projects });
    }
    if (method === "PUT" || method === "POST") {
      const body = parseBody(init);
      const slug = String(body.slug ?? "new-project").trim();
      const created = {
        slug,
        title: typeof body.title === "string" ? body.title : slug,
        objective: typeof body.objective === "string" ? body.objective : null,
        status: "active",
        updated_at: DEMO_NOW_ISO,
        color: typeof body.color === "string" ? body.color : "blue",
      };
      const idx = s.data.projects.findIndex((p) => p.slug === slug);
      if (idx >= 0) s.data.projects[idx] = { ...s.data.projects[idx], ...created };
      else s.data.projects.push(created);
      return jsonResponse(created);
    }
  }

  const projectMissionsMatch = /^\/api\/projects\/([^/]+)\/missions$/.exec(pathname);
  if (projectMissionsMatch && method === "GET") {
    const slug = decodeURIComponent(projectMissionsMatch[1]);
    const list = s.data.missions.filter((m) => m.project === slug);
    return jsonResponse(list);
  }

  const projectFilesMatch = /^\/api\/projects\/([^/]+)\/files$/.exec(pathname);
  if (projectFilesMatch && method === "GET") {
    const slug = decodeURIComponent(projectFilesMatch[1]);
    return jsonResponse({ entries: s.data.filesByProject[slug] ?? [] });
  }

  const projectControllerMatch = /^\/api\/projects\/([^/]+)\/controller-mission$/.exec(pathname);
  if (projectControllerMatch && method === "GET") {
    const slug = decodeURIComponent(projectControllerMatch[1]);
    const proj = s.data.projects.find((p) => p.slug === slug);
    const m = proj?.controller_mission_id
      ? s.data.missions.find((x) => x.id === proj.controller_mission_id) ?? null
      : null;
    return jsonResponse({ mission: m });
  }

  const projectDetailMatch = /^\/api\/projects\/([^/]+)$/.exec(pathname);
  if (projectDetailMatch && method === "GET") {
    const slug = decodeURIComponent(projectDetailMatch[1]);
    const proj = s.data.projects.find((p) => p.slug === slug);
    if (!proj) return notFound(pathname);
    return jsonResponse(proj);
  }

  // Control SSE stream
  if (pathname === "/api/control/stream" && method === "GET") {
    return createControlStreamResponse(url, init?.signal ?? undefined);
  }

  // Queue endpoints
  if (pathname === "/api/control/queue" && method === "GET") {
    const mid = url.searchParams.get("mission_id");
    const items: QueuedMessage[] = mid
      ? (s.data.queuedByMission[mid] ?? [])
      : Object.values(s.data.queuedByMission).flat();
    return jsonResponse({ items, revision: 1 });
  }
  const queueItemMatch = /^\/api\/control\/queue\/([^/]+)$/.exec(pathname);
  if (queueItemMatch) {
    const qid = decodeURIComponent(queueItemMatch[1]);
    if (method === "PATCH") {
      const body = parseBody(init);
      for (const list of Object.values(s.data.queuedByMission)) {
        const row = list.find((q) => q.id === qid);
        if (row && typeof body.content === "string") {
          row.content = body.content;
          row.revision = (row.revision ?? 1) + 1;
          return jsonResponse({ ok: true, item: row });
        }
      }
      return notFound(pathname);
    }
    if (method === "DELETE") {
      for (const [mid, list] of Object.entries(s.data.queuedByMission)) {
        const next = list.filter((q) => q.id !== qid);
        if (next.length !== list.length) {
          s.data.queuedByMission[mid] = next;
          return jsonResponse({ ok: true });
        }
      }
      return notFound(pathname);
    }
  }

  // Standard message send (`POST /api/control/message`)
  if (pathname === "/api/control/message" && method === "POST") {
    const body = parseBody(init);
    const missionId = String(body.mission_id ?? s.data.defaultMissionId);
    const content = String(body.content ?? "");
    const clientMessageId = String(body.client_message_id ?? `msg-${s.nextEventId++}`);
    const mission = s.data.missions.find((m) => m.id === missionId);
    if (!mission) return notFound(pathname);
    const userEv = s.appendEvent(missionId, {
      event_type: "user_message",
      event_id: clientMessageId,
      content,
    });
    const replyText = `Demo response (${s.data.preset}): acknowledged "${content.trim().slice(0, 120)}".`;
    const assistantEv = s.appendEvent(missionId, {
      event_type: "assistant_message",
      content: replyText,
      metadata: { success: true },
    });
    mission.updated_at = DEMO_NOW_ISO;
    mission.last_output_at = DEMO_NOW_ISO;
    s.broadcast(missionId, "user_message", { sequence: userEv.sequence, content, id: clientMessageId });
    s.broadcast(missionId, "assistant_message", { sequence: assistantEv.sequence, content: replyText, success: true, at: DEMO_NOW_ISO });
    return jsonResponse({
      mission_id: missionId,
      id: clientMessageId,
      queued: false,
      message_accepted: true,
    });
  }

  // Missions collection
  if (pathname === "/api/control/missions") {
    if (method === "GET") {
      return jsonResponse(s.data.missions);
    }
    if (method === "POST") {
      const body = parseBody(init);
      const id = `demo-mission-${s.nextEventId++}`;
      const mission: Mission = {
        id,
        title: typeof body.title === "string" && body.title.trim() ? body.title : "New Demo Mission",
        status: "awaiting_user",
        project: typeof body.project === "string" ? body.project : "verity",
        backend: typeof body.backend === "string" ? body.backend : "claudecode",
        model_override: typeof body.model_override === "string" ? body.model_override : "claude-opus-5-5",
        history: [],
        run_generation: 1,
        state_revision: 1,
        created_at: DEMO_NOW_ISO,
        updated_at: DEMO_NOW_ISO,
      };
      s.data.missions.unshift(mission);
      s.data.eventsByMission[id] = [];
      return jsonResponse(mission, 201);
    }
  }

  // Mission sub-routes
  const missionMatch = /^\/api\/control\/missions\/([^/]+)(?:\/(.*))?$/.exec(pathname);
  if (missionMatch) {
    const missionId = decodeURIComponent(missionMatch[1]);
    const sub = missionMatch[2] ?? "";
    const mission = s.data.missions.find((m) => m.id === missionId);

    if (!sub) {
      if (method === "GET") {
        if (!mission) return notFound(pathname);
        return jsonResponse(mission);
      }
      if (method === "DELETE") {
        const idx = s.data.missions.findIndex((m) => m.id === missionId);
        if (idx < 0) return notFound(pathname);
        s.data.missions.splice(idx, 1);
        return jsonResponse({ deleted_ids: [missionId] });
      }
    }

    if (sub === "open" && method === "GET") {
      if (!mission) return notFound(pathname);
      const events = s.data.eventsByMission[missionId] ?? [];
      const maxSeq = events.at(-1)?.sequence ?? 0;
      return jsonResponse({
        protocol: 1,
        mission,
        events,
        spine: events,
        queue: s.data.queuedByMission[missionId] ?? [],
        max_seq: maxSeq,
        has_more: false,
        spine_has_more: false,
        next_cursor: events[0]?.sequence ?? 0,
        page_max_seq: maxSeq,
        reset: false,
      });
    }

    if (sub === "events" && method === "GET") {
      return handleMissionEvents(missionId, url);
    }

    const toolCallMatch = /^tool-calls\/([^/]+)$/.exec(sub);
    if (toolCallMatch && method === "GET") {
      const callId = decodeURIComponent(toolCallMatch[1]);
      const rows = s.data.toolCallsByMission[missionId]?.[callId] ?? [];
      return jsonResponse(rows);
    }

    if (sub === "files" && method === "GET") {
      return jsonResponse({ entries: s.data.filesByMission[missionId] ?? [] });
    }

    if ((sub === "crons" || sub === "automations") && method === "GET") {
      return jsonResponse(s.data.cronsByMission[missionId] ?? []);
    }

    if (sub === "controller" && method === "GET") {
      return jsonResponse({
        mission_id: missionId,
        active: Boolean(mission),
        controller_mission_id: mission?.project === "verity" ? "demo-verity-001" : null,
      });
    }

    if (sub === "messages" && method === "POST") {
      if (!mission) return notFound(pathname);
      const body = parseBody(init);
      const content = String(body.content ?? body.message ?? "");
      return createMessageStreamResponse(missionId, content, init?.signal ?? undefined);
    }

    if (sub === "btw" && method === "POST") {
      if (!mission) return notFound(pathname);
      const body = parseBody(init);
      const question = String(body.question ?? "");
      return createBtwStreamResponse(missionId, question, init?.signal ?? undefined);
    }

    if (sub === "btw/agent" && method === "POST") {
      if (!mission) return notFound(pathname);
      const body = parseBody(init);
      const childId = `demo-btw-${s.nextEventId++}`;
      const child: Mission = {
        id: childId,
        parent_mission_id: missionId,
        title: String(body.side_question ?? "Side question").slice(0, 60),
        status: "completed",
        project: mission.project,
        backend: "pi",
        model_override: "google-ai-ultra/gemini-4-neon",
        history: [],
        created_at: DEMO_NOW_ISO,
        updated_at: DEMO_NOW_ISO,
      };
      s.data.missions.push(child);
      s.data.eventsByMission[childId] = [];
      return jsonResponse(child);
    }

    if (sub === "inbox-digest" && (method === "GET" || method === "POST")) {
      const digest = s.data.inboxDigests[missionId] ?? {
        mission_id: missionId,
        headline: mission?.title ?? "Demo mission",
        summary: "Latest mission state summarized in demo mode.",
        status: mission?.status ?? "awaiting_user",
        updated_at: DEMO_NOW_ISO,
      };
      return jsonResponse(digest);
    }

    if (sub === "cancel" && method === "POST") {
      if (!mission) return notFound(pathname);
      mission.status = "paused";
      if (mission.execution) mission.execution = { ...mission.execution, state: "stopped" };
      s.broadcast(missionId, "mission_status_changed", { status: "paused", reason: "cancelled" });
      return jsonResponse({ ok: true, id: missionId, status: mission.status });
    }

    if ((sub === "title" || sub === "rename") && method === "POST") {
      if (!mission) return notFound(pathname);
      const body = parseBody(init);
      if (typeof body.title === "string") mission.title = body.title;
      return jsonResponse({ ok: true, id: missionId, title: mission.title });
    }

    if (sub === "archive" && method === "POST") {
      if (!mission) return notFound(pathname);
      const body = parseBody(init);
      const archived = body.archived !== false;
      mission.status = archived ? "acknowledged" : "paused";
      return jsonResponse({ ok: true, id: missionId, status: mission.status });
    }

    if (sub === "status" && method === "POST") {
      if (!mission) return notFound(pathname);
      const body = parseBody(init);
      if (typeof body.status === "string") mission.status = body.status;
      return jsonResponse({ ok: true, id: missionId, status: mission.status });
    }

    if (sub === "opened" && method === "POST") {
      if (!mission) return notFound(pathname);
      mission.first_viewed_at = DEMO_NOW_ISO;
      return jsonResponse({ ok: true });
    }
  }

  // Direct convenience paths mentioned in contract (`/tool-calls/:id`, `/files`, `/crons`, `/controller`, `/inbox-digest`)
  const directToolCallMatch = /^\/tool-calls\/([^/]+)$/.exec(pathname);
  if (directToolCallMatch && method === "GET") {
    const callId = decodeURIComponent(directToolCallMatch[1]);
    for (const map of Object.values(s.data.toolCallsByMission)) {
      if (map[callId]) return jsonResponse(map[callId]);
    }
    return jsonResponse([]);
  }
  if (pathname === "/files" && method === "GET") {
    return jsonResponse({ entries: s.data.filesByMission[s.data.defaultMissionId] ?? [] });
  }
  if (pathname === "/crons" && method === "GET") {
    return jsonResponse(s.data.cronsByMission[s.data.defaultMissionId] ?? []);
  }
  if (pathname === "/controller" && method === "GET") {
    return jsonResponse({ active: true, controller_mission_id: s.data.defaultMissionId });
  }
  if (pathname === "/inbox-digest" && (method === "GET" || method === "POST")) {
    return jsonResponse({ digests: Object.values(s.data.inboxDigests) });
  }

  // Providers & Inference
  if (pathname === "/api/ai/providers" && method === "GET") {
    return jsonResponse(s.data.providers);
  }
  if (pathname === "/api/ai/providers/usage" && method === "GET") {
    return jsonResponse({ entries: s.data.providerUsage });
  }
  if (pathname === "/api/ai/providers/cli-proxy-login" && method === "GET") {
    return jsonResponse({
      available: true,
      providers: [
        { id: "anthropic", name: "Claude Pro/Max" },
        { id: "openai", name: "ChatGPT Plus/Pro" },
        { id: "google", name: "Google AI Ultra" },
        { id: "xai", name: "SuperGrok" },
      ],
    });
  }
  const providerUsageMatch = /^\/api\/ai\/providers\/([^/]+)\/usage$/.exec(pathname);
  if (providerUsageMatch && method === "GET") {
    const id = decodeURIComponent(providerUsageMatch[1]);
    const usage = s.data.providerUsage[id];
    if (!usage) return notFound(pathname);
    return jsonResponse(usage);
  }
  if (pathname === "/api/backends" && method === "GET") {
    const names: Record<string, string> = { claudecode: "Claude Code", codex: "Codex", opencode: "OpenCode", pi: "Pi", antigravity: "Antigravity CLI", grok: "Grok" };
    return jsonResponse(Object.keys(s.data.backendModels).map((id) => ({ id, name: names[id] ?? id })));
  }
  if (pathname === "/api/providers/backend-models" && method === "GET") {
    return jsonResponse({ backends: s.data.backendModels });
  }
  if (pathname === "/api/providers/discovery" && method === "GET") {
    return jsonResponse(s.data.discovery);
  }

  // Model routing
  if (pathname === "/api/model-routing" && method === "GET") {
    return jsonResponse({
      chains: s.data.modelRoutingChains,
      health: s.data.modelRoutingHealth,
    });
  }
  if (pathname === "/api/model-routing/chains" && method === "GET") {
    return jsonResponse(s.data.modelRoutingChains);
  }
  if (pathname === "/api/model-routing/health" && method === "GET") {
    return jsonResponse(s.data.modelRoutingHealth);
  }
  if (pathname === "/api/model-routing/fallback-events" && method === "GET") {
    return jsonResponse([]);
  }

  // Inbox state & tool_result
  if (pathname === "/api/control/inbox-state" && method === "GET") {
    return jsonResponse(s.data.inboxState);
  }
  if (pathname.startsWith("/api/control/inbox-state/") && method === "PUT") {
    const body = parseBody(init);
    const subKey = pathname.slice("/api/control/inbox-state/".length);
    if (subKey === "preferences") {
      s.data.inboxState = { ...s.data.inboxState, preferences: body };
    } else if (subKey.startsWith("seen/")) {
      const mid = decodeURIComponent(subKey.slice(5));
      s.data.inboxState = { ...s.data.inboxState, [`seen:${mid}`]: body.stamp ?? Date.now() };
    }
    return jsonResponse({ ok: true, state: s.data.inboxState });
  }
  if (pathname === "/api/control/tool_result" && method === "POST") {
    const body = parseBody(init);
    const callId = typeof body.tool_call_id === "string" ? body.tool_call_id : "";
    if (callId === "tc-approval-babylon-1") {
      const m = s.data.missions.find((x) => x.id === "demo-core-approval");
      if (m) m.status = "completed";
      s.appendEvent("demo-core-approval", {
        event_type: "tool_result",
        tool_call_id: callId,
        tool_name: String(body.name ?? "request_user_decision"),
        content: JSON.stringify(body.result ?? { action: "accept" }),
      });
    }
    return jsonResponse({ delivered: true });
  }

  if (pathname === "/api/cloud/accounts" && method === "GET") {
    return jsonResponse([]);
  }

  // Fleet / Remote nodes
  if (pathname === "/api/remote-nodes" && method === "GET") {
    return jsonResponse(s.data.remoteNodes);
  }

  // Resources
  if (pathname.startsWith("/api/resources/") && method === "GET") {
    return jsonResponse(s.data.resourcesOverview);
  }

  // File download
  if (pathname === "/api/fs/download" && method === "GET") {
    const filePath = url.searchParams.get("path") ?? "README.md";
    const content = s.data.fileContents[filePath] ?? `// Demo file content for ${filePath}\n`;
    return new Response(content, {
      status: 200,
      headers: {
        "Content-Type": "text/plain; charset=utf-8",
        "X-Orb-Demo": "1",
      },
    });
  }

  // FAIL CLOSED: unknown routes return synthetic 404 JSON, never real fetch()
  return notFound(pathname);
}
