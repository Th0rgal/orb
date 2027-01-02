import { For, Show, createEffect, createSignal, onCleanup } from "solid-js";
import {
  approveItems,
  answerDecision,
  type MissionDecision,
  allBatch,
  denyItem,
  getApprovalQueue,
  itemDetail,
  itemRequester,
  itemTitle,
  normalBatch,
  type ApprovalItem,
} from "./approvalQueue";
import { listBitwardenProjects } from "./bitwardenApi";
import { ApprovalCancelled } from "./deviceApproval";
import { CloseIcon } from "./icons";
import { FingerprintIcon } from "./approvalIcons";
import { bunkerStateLabel, unbunkerFleet } from "./privilegeAccessApi";
import { dismissToast, hasToast, notify } from "./toast";

/**
 * Every pending approval (secret, privileged and mission access) shares one
 * bottom card, centred on the composer. One request shows its title, who
 * asks, why, and Deny / Allow; several show one row each, a summary by risk,
 * and "Approve all", which signs exactly the rows on screen. Critical rows
 * (root, secret delete or move) stand out and stay out of "Approve all"
 * unless ticked.
 */
const KEY = "approval-queue";
const BUNKER_KEY = "bunker-mode-active";
const [pending, setPending] = createSignal<ApprovalItem[]>([]);
/** Closed with the X, or being answered right now. */
const [hidden, setHidden] = createSignal<ReadonlySet<string>>(new Set());
/** When the visible set last changed: a batch must not catch a request that just appeared. */
const [changedAt, setChangedAt] = createSignal(0);
const [bunkerLevel, setBunkerLevel] = createSignal(0);
const [bunkerDismissedForLevel, setBunkerDismissedForLevel] = createSignal(0);
const SETTLE_MS = 1500;
let lastKeys = "";
let openReview = () => {};
let openBunkerSettings = () => {};
/** Bitwarden project names, loaded once a secret request names a project. */
const [projectNames, setProjectNames] = createSignal<Record<string, string> | null>(null);
let projectsLoading = false;
const projectName = (id: string) => projectNames()?.[id] || id.slice(0, 8);
const detail = (i: ApprovalItem) => itemDetail(i, projectName);

const key = (i: Pick<ApprovalItem, "kind" | "id">) => `${i.kind}:${i.id}`;
const visible = () => pending().filter((i) => !hidden().has(key(i)));
const hide = (items: ApprovalItem[], on: boolean) =>
  setHidden((prev) => {
    const next = new Set(prev);
    for (const i of items) on ? next.add(key(i)) : next.delete(key(i));
    return next;
  });

const DECISIONS = "mission-decisions";
const [decisions, setDecisions] = createSignal<MissionDecision[]>([]);
const dismissed = new Set<string>();
const decisionKey = (d: MissionDecision) => d.id + ":" + d.digest;

export function syncDecisions(incoming: MissionDecision[]) {
  const live = new Set(incoming.map(decisionKey));
  for (const id of dismissed) if (!live.has(id)) dismissed.delete(id);
  const previous = new Map(decisions().map((d) => [decisionKey(d), d]));
  const rows = incoming.filter((d) => !dismissed.has(decisionKey(d)))
    .map((d) => previous.get(decisionKey(d)) ?? d);
  if (!rows.length) {
    setDecisions([]);
    if (hasToast(DECISIONS)) dismissToast(DECISIONS);
    return;
  }
  if (rows.length !== previous.size || rows.some((d, index) => decisions()[index] !== d)) setDecisions(rows);
  if (!hasToast(DECISIONS)) notify({
    key: DECISIONS, kind: "info", variant: "secret", title: "",
    content: () => <div class="secret-card"><div class="secret-rows" style={{ "max-height": "45vh", overflow: "auto" }}>
      <For each={decisions()}>{(d) => <DecisionRow decision={d} />}</For>
    </div></div>,
  });
}

function DecisionRow(props: { decision: MissionDecision }) {
  const d = props.decision;
  const [busy, setBusy] = createSignal(false);
  const [error, setError] = createSignal("");
  function close() {
    dismissed.add(decisionKey(d));
    setDecisions((rows) => rows.filter((row) => decisionKey(row) !== decisionKey(d)));
    if (!decisions().length) dismissToast(DECISIONS);
  }
  async function choose(choice: string) {
    if (busy()) return;
    setBusy(true);
    try {
      await answerDecision(d, choice);
      close();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
      setBusy(false);
    }
  }
  return <div class="secret-card-top">
    <div class="toast-body" style={{ "overflow-wrap": "anywhere" }}>
      <strong>Mission {d.mission_id.slice(0, 8)}</strong>
      <span>{d.question}</span>
      <For each={d.options}>{(choice) =>
        <button type="button" class="toast-btn" style={{ "white-space": "normal", "max-width": "100%" }}
          disabled={busy()} onClick={() => void choose(choice)}>{choice}</button>}
      </For>
      <Show when={error()}><span role="alert">{error()}</span></Show>
    </div>
    <button type="button" class="icon-btn toast-icon-btn" aria-label="Dismiss" disabled={busy()} onClick={close}><CloseIcon size={13} /></button>
  </div>;
}

export function syncApprovalQueue(items: ApprovalItem[], review: () => void) {
  openReview = review;
  // An unchanged poll must not replace the card under the pointer.
  if (hasToast(KEY) && visible().length && JSON.stringify(items) === JSON.stringify(pending())) return;
  setPending(items);
  if (!projectsLoading && items.some((i) => i.kind === "secret" && i.request.project_id)) {
    projectsLoading = true;
    listBitwardenProjects()
      .then((ps) => setProjectNames(Object.fromEntries(ps.map((p) => [p.id, p.name]))))
      .catch(() => { projectsLoading = false; });
  }
  const live = new Set(items.map(key));
  setHidden((prev) => new Set([...prev].filter((k) => live.has(k))));
  // A changed item (new digest) counts as a change too.
  const keys = visible().map((i) => `${key(i)}:${i.digest}`).join(",");
  if (keys !== lastKeys) { lastKeys = keys; setChangedAt(Date.now()); }
  if (!visible().length) return dismissToast(KEY);
  notify({ key: KEY, kind: "info", variant: "secret", title: "", content: () => <ApprovalQueueCard /> });
}

export function syncBunkerNotice(state: number, open: () => void) {
  openBunkerSettings = open;
  // A missing or malformed state (older Core, failed parse) is not a lockdown.
  const bunkerState = Number.isInteger(state) && state > 0 ? state : 0;
  setBunkerLevel(bunkerState);
  if (bunkerState <= 0) {
    setBunkerDismissedForLevel(0);
    dismissToast(BUNKER_KEY);
  } else if (bunkerDismissedForLevel() !== bunkerState) {
    notify({ key: BUNKER_KEY, kind: "error", variant: "secret", title: "", content: () => <BunkerModeCard /> });
  }
}

function BunkerModeCard() {
  const close = () => {
    setBunkerDismissedForLevel(bunkerLevel());
    dismissToast(BUNKER_KEY);
  };
  const exitBunker = () => {
    void (async () => {
      try {
        await unbunkerFleet();
        setBunkerLevel(0);
        setBunkerDismissedForLevel(0);
        dismissToast(BUNKER_KEY);
      } catch (e) {
        if (e instanceof ApprovalCancelled) return;
        notify({
          key: "approval-error:unbunker",
          kind: "error",
          title: "Could not exit Bunker Mode",
          message: e instanceof Error ? e.message : String(e),
        });
      }
    })();
  };
  return (
    <div class="secret-card access-card" data-testid="bunker-mode-notice-card">
      <div class="secret-card-top">
        <span class="toast-glyph" aria-hidden="true"><FingerprintIcon size={18} /></span>
        <div class="toast-body">
          <span class="toast-title">
            <strong>Fleet Bunker Mode: {bunkerStateLabel(bunkerLevel())}</strong>
          </span>
          <span class="toast-message">
            New privileged requests are locked and active root/deploy grants are revoked.
          </span>
        </div>
        <button type="button" class="icon-btn toast-icon-btn" aria-label="Dismiss" onClick={close}><CloseIcon size={13} /></button>
      </div>
      <div class="secret-bar">
        <span class="secret-grace">Touch ID required</span>
        <button type="button" class="toast-link" onClick={() => { close(); openBunkerSettings(); }}>Review</button>
        <button type="button" class="toast-btn primary" onClick={exitBunker}>
          <FingerprintIcon size={14} />Exit Bunker Mode
        </button>
      </div>
    </div>
  );
}

function act(items: ApprovalItem[], approve: boolean) {
  if (!items.length) return;
  hide(items, true);
  if (!visible().length) dismissToast(KEY);
  void (async () => {
    try {
      if (approve) await approveItems(items);
      else for (const i of items) await denyItem(i);
    } catch (e) {
      hide(items, false);
      let stillPendingCount = items.length;
      try {
        const { items: fresh } = await getApprovalQueue();
        const freshKeys = new Set(fresh.map(key));
        stillPendingCount = items.filter((i) => freshKeys.has(key(i))).length;
        syncApprovalQueue(fresh, openReview);
      } catch {
        syncApprovalQueue(pending(), openReview);
      }
      if (e instanceof ApprovalCancelled) return;
      if (stillPendingCount === 0) return;
      const rawMessage = e instanceof Error ? e.message : String(e);
      const staleBatch =
        rawMessage.includes("is no longer pending") || rawMessage.includes("changed since it was shown");
      notify({
        key: `approval-error:${approve ? "approve" : "deny"}`,
        kind: "error",
        title: approve ? "Could not approve" : "Could not deny",
        message: staleBatch
          ? "Approval queue updated — review the remaining requests and approve again."
          : rawMessage,
      });
    }
  })();
}

function ApprovalQueueCard() {
  // The shared display clock pauses on blur. This is a one-shot deadline.
  const [settledAt, setSettledAt] = createSignal<number>();
  createEffect(() => {
    const changed = changedAt();
    const timer = setTimeout(() => setSettledAt(changed), Math.max(0, changed + SETTLE_MS - Date.now()));
    onCleanup(() => clearTimeout(timer));
  });
  const list = visible;
  const one = () => (list().length === 1 ? list()[0] : undefined);
  // One list: normal rows first, then the critical ones (red).
  const normal = () => list().filter((i) => i.risk !== "critical");
  const critical = () => list().filter((i) => i.risk === "critical");
  const normals = () => normalBatch(list());
  const everything = () => allBatch(list());
  const settled = () => settledAt() === changedAt();
  // Approve exactly what was on screen when the button became active.
  const approve = (items: () => ApprovalItem[]) => () => { if (Date.now() - changedAt() >= SETTLE_MS) act(items(), true); };
  const close = () => { hide(list(), true); dismissToast(KEY); };
  const row = (i: ApprovalItem) =>
    <div class="secret-row" classList={{ "approval-critical": i.risk === "critical" }} data-testid="approval-queue-row">
      <div class="toast-body">
        <strong class="secret-row-key">{itemTitle(i)}<Show when={detail(i)}><span class="approval-row-detail"> · {detail(i)}</span></Show></strong>
        <span class="secret-row-reason" title={i.reason}>{itemRequester(i)}{i.reason ? `: ${i.reason}` : ""}</span>
      </div>
      <button type="button" class="toast-btn" onClick={() => act([i], false)}>Deny</button>
      <button type="button" class="toast-btn primary secret-row-ok" title="Allow" aria-label="Allow" onClick={() => act([i], true)}><FingerprintIcon size={14} /></button>
    </div>;
  return <div class="secret-card access-card" data-testid="approval-queue-card">
    <div class="secret-card-top">
      <span class="toast-glyph" aria-hidden="true"><FingerprintIcon size={18} /></span>
      <div class="toast-body">
        <span class="toast-title">
          <Show when={one()} fallback={<>{list().length} approval requests</>}>
            {(i) => <strong classList={{ "approval-critical": i().risk === "critical" }}>{itemTitle(i())}</strong>}
          </Show>
          <Show when={one()}>{(i) => <span class="toast-sub" title={i().requester_mission_id || itemRequester(i())}>asked by {itemRequester(i())}</span>}</Show>
        </span>
        <Show when={one()?.reason}><span class="toast-message">{one()!.reason}</span></Show>
        <Show when={one() && detail(one()!)}><span class="access-scope">{detail(one()!)}</span></Show>
      </div>
      <button type="button" class="icon-btn toast-icon-btn" aria-label="Dismiss" onClick={close}><CloseIcon size={13} /></button>
    </div>
    <Show when={!one()}>
      <div class="secret-rows">
        <For each={normal()}>{row}</For>
        <Show when={normal().length && critical().length}>
          <div class="approval-normal-bar">
            <button type="button" class="toast-btn primary" data-testid="approval-approve-normal" disabled={!settled()} onClick={approve(normals)}>
              <FingerprintIcon size={14} />Approve {normals().length}
            </button>
          </div>
        </Show>
        <For each={critical()}>{row}</For>
      </div>
    </Show>
    <div class="secret-bar">
      <span class="secret-grace">Touch ID required</span>
      <button type="button" class="toast-link" onClick={() => { close(); openReview(); }}>Review</button>
      <Show when={one()} fallback={<button type="button" class="toast-btn" onClick={() => act(list(), false)}>Deny all</button>}>
        {(i) => <>
          <button type="button" class="toast-btn" onClick={() => act([i()], false)}>Deny</button>
          <button type="button" class="toast-btn primary" classList={{ danger: i().risk === "critical" }} onClick={() => act([i()], true)}><FingerprintIcon size={14} />Allow</button>
        </>}
      </Show>
      <Show when={!one()}>
        <button type="button" class="toast-btn primary" classList={{ danger: critical().length > 0 }} data-testid="approval-approve-all" disabled={!settled()} onClick={approve(everything)}>
          <FingerprintIcon size={14} />
          {critical().length ? `Approve all (${everything().length}, incl. ${everything().filter((i) => i.risk === "critical").length} critical)` : "Approve all"}
        </button>
      </Show>
    </div>
  </div>;
}
