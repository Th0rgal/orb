// Priority request scheduler (`P0 > P1 > P2`) governed by `orb_client_link_budget_step`.
// - `P0`: user mutations, approvals, auth/health checks -> dispatched immediately (0 queueing)
//         and increments `p0InFlight` so `P2` background sweeps pause until the mutation settles.
// - `P1`: active conversation transcript/mission reads & sidebar sync -> bounded by `p1Cap`.
// - `P2`: background software sweeps, transcript prefetches, stats, file tree warmups -> bounded
//         by `p2Cap` (`0` whenever `p0InFlight > 0`, `srtt > 1200 ms`, `consecutiveFailures > 0`, or constrained).
import { adjustP0InFlight, currentLinkBudget, onLinkBudgetChange } from "./networkHealth";

export type RequestPriority = "p0" | "p1" | "p2";

type QueuedTask = {
  priority: "p1" | "p2";
  signal?: AbortSignal | null;
  start: () => void;
  abortHandler?: () => void;
};

let p1Active = 0;
let p2Active = 0;
let activeNavigationMissionId = "";
const p1Queue: QueuedTask[] = [];
const p2Queue: QueuedTask[] = [];

export function setActiveNavigationMission(missionId: string | null | undefined): void {
  activeNavigationMissionId = (missionId ?? "").trim();
}

function isActiveNavigationPath(path?: string): boolean {
  if (!activeNavigationMissionId || !path) return false;
  const clean = path.split("?")[0] ?? path;
  const prefix = `/api/control/missions/${encodeURIComponent(activeNavigationMissionId)}`;
  return (
    clean === prefix ||
    clean === `${prefix}/events`
  );
}

export function isP2QueuePaused(): boolean {
  return p2Queue.length > 0 && currentLinkBudget().p2Cap <= 0;
}

export function classifyClientRequestPriority(
  methodRaw: string | undefined,
  path: string,
  explicit?: RequestPriority,
): RequestPriority {
  if (explicit) return explicit;
  const method = (methodRaw ?? "GET").trim().toUpperCase();
  const cleanPath = path.split("?")[0] ?? path;
  if (cleanPath.startsWith("/api/usage-telemetry")) {
    return "p2";
  }
  if (
    cleanPath === "/api/file-resources" ||
    cleanPath.endsWith("/inbox-digest") ||
    cleanPath.endsWith("/opened") ||
    cleanPath.startsWith("/api/control/inbox-state/seen/")
  ) {
    return "p1";
  }
  if (method !== "GET" && method !== "HEAD" && method !== "OPTIONS") {
    return "p0";
  }
  if (
    cleanPath === "/api/health" ||
    cleanPath === "/api/approvals/devices" ||
    cleanPath.startsWith("/api/auth/") ||
    cleanPath.startsWith("/api/bitwarden/") ||
    cleanPath.startsWith("/api/privilege-access/")
  ) {
    return "p0";
  }
  if (
    cleanPath.startsWith("/api/software") ||
    cleanPath.startsWith("/api/stats") ||
    cleanPath.startsWith("/api/providers/antigravity-models") ||
    cleanPath.startsWith("/api/antigravity-models") ||
    cleanPath.startsWith("/api/library/skill-delivery") ||
    cleanPath.startsWith("/api/ai/providers/usage") ||
    cleanPath === "/api/privilege-access" ||
    cleanPath.startsWith("/api/remote-nodes") ||
    cleanPath.endsWith("/context/conflicts") ||
    cleanPath.endsWith("/context/manifest") ||
    cleanPath.endsWith("/automations") ||
    path.includes("exclude_content=true") ||
    (cleanPath === "/api/control/missions" && /[?&]offset=[1-9]/.test(path)) ||
    cleanPath.endsWith("/files") ||
    cleanPath.includes("/files/")
  ) {
    return "p2";
  }
  return "p1";
}

function pumpQueues(): void {
  const budget = currentLinkBudget();
  const p1Limit = Math.max(1, budget.p1Cap);
  while (p1Active < p1Limit && p1Queue.length > 0) {
    const task = p1Queue.shift()!;
    if (task.signal && task.abortHandler) {
      task.signal.removeEventListener("abort", task.abortHandler);
    }
    if (task.signal?.aborted) continue;
    p1Active++;
    task.start();
  }
  const p2Limit = Math.max(0, budget.p2Cap);
  while (p2Active < p2Limit && p2Queue.length > 0) {
    const task = p2Queue.shift()!;
    if (task.signal && task.abortHandler) {
      task.signal.removeEventListener("abort", task.abortHandler);
    }
    if (task.signal?.aborted) continue;
    p2Active++;
    task.start();
  }
}

onLinkBudgetChange(pumpQueues);

function makeAbortError(signal: AbortSignal): unknown {
  if (signal.reason !== undefined) return signal.reason;
  return new DOMException("The operation was aborted.", "AbortError");
}

export function scheduleTransportRequest<T>(
  priority: RequestPriority,
  signal: AbortSignal | null | undefined,
  execute: (effectivePriority: RequestPriority) => Promise<T>,
  path?: string,
): Promise<T> {
  if (signal?.aborted) {
    return Promise.reject(makeAbortError(signal));
  }
  if (priority === "p0") {
    adjustP0InFlight(1);
    let p: Promise<T>;
    try {
      p = execute("p0");
    } catch (err) {
      adjustP0InFlight(-1);
      return Promise.reject(err);
    }
    void p.then(
      () => adjustP0InFlight(-1),
      () => adjustP0InFlight(-1),
    );
    return p;
  }

  const urgentNav = priority === "p1" && isActiveNavigationPath(path);
  const budget = currentLinkBudget();
  const baseLimit = priority === "p1" ? Math.max(1, budget.p1Cap) : Math.max(0, budget.p2Cap);
  const limit = urgentNav ? baseLimit + 1 : baseLimit;
  const activeCount = priority === "p1" ? p1Active : p2Active;
  const targetQueue = priority === "p1" ? p1Queue : p2Queue;
  if ((urgentNav || targetQueue.length === 0) && activeCount < limit) {
    if (priority === "p1") p1Active++;
    else p2Active++;
    let runPromise: Promise<T>;
    try {
      runPromise = execute(priority);
    } catch (err) {
      if (priority === "p1") p1Active = Math.max(0, p1Active - 1);
      else p2Active = Math.max(0, p2Active - 1);
      pumpQueues();
      return Promise.reject(err);
    }
    void runPromise.then(
      () => {
        if (priority === "p1") p1Active = Math.max(0, p1Active - 1);
        else p2Active = Math.max(0, p2Active - 1);
        pumpQueues();
      },
      () => {
        if (priority === "p1") p1Active = Math.max(0, p1Active - 1);
        else p2Active = Math.max(0, p2Active - 1);
        pumpQueues();
      },
    );
    return runPromise;
  }

  return new Promise<T>((resolve, reject) => {
    const task: QueuedTask = {
      priority,
      signal,
      start: () => {
        const lane = task.priority;
        let runPromise: Promise<T>;
        try {
          runPromise = execute(lane);
        } catch (err) {
          if (lane === "p1") p1Active = Math.max(0, p1Active - 1);
          else p2Active = Math.max(0, p2Active - 1);
          pumpQueues();
          reject(err);
          return;
        }
        runPromise.then(
          (val) => {
            if (lane === "p1") p1Active = Math.max(0, p1Active - 1);
            else p2Active = Math.max(0, p2Active - 1);
            pumpQueues();
            resolve(val);
          },
          (err) => {
            if (lane === "p1") p1Active = Math.max(0, p1Active - 1);
            else p2Active = Math.max(0, p2Active - 1);
            pumpQueues();
            reject(err);
          },
        );
      },
    };
    if (signal) {
      const onAbort = () => {
        const queue = task.priority === "p1" ? p1Queue : p2Queue;
        const idx = queue.indexOf(task);
        if (idx >= 0) {
          queue.splice(idx, 1);
          reject(makeAbortError(signal));
        }
      };
      task.abortHandler = onAbort;
      signal.addEventListener("abort", onAbort, { once: true });
    }
    if (urgentNav) targetQueue.unshift(task);
    else targetQueue.push(task);
    pumpQueues();
  });
}

export function promoteScheduledRequests(signal: AbortSignal): void {
  let moved = false;
  for (let i = 0; i < p2Queue.length; ) {
    const task = p2Queue[i]!;
    if (task.signal === signal) {
      p2Queue.splice(i, 1);
      task.priority = "p1";
      p1Queue.unshift(task);
      moved = true;
    } else {
      i++;
    }
  }
  if (moved) pumpQueues();
}

export function transportSchedulerStats(): {
  p1Active: number;
  p2Active: number;
  p1Queued: number;
  p2Queued: number;
} {
  return {
    p1Active,
    p2Active,
    p1Queued: p1Queue.length,
    p2Queued: p2Queue.length,
  };
}

export function resetTransportSchedulerForTest(): void {
  p1Active = 0;
  p2Active = 0;
  activeNavigationMissionId = "";
  p1Queue.length = 0;
  p2Queue.length = 0;
}
