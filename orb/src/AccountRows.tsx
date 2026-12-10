/**
 * Pieces shared by every list of signed-in accounts: inference provider
 * accounts (Providers.tsx) and the Google accounts behind managed compute
 * (ColabAccounts.tsx). One email label, one priority control with drag and
 * drop, one row frame with its action menu, and one OAuth sign-in dialog
 * whose start / paste / poll steps come from a driver.
 */
import { Show, createSignal, onCleanup, onMount, type JSX } from "solid-js";
import { Menu, MenuList, type MenuEntry } from "./Menu";
import { Dialog, DialogButton, Field } from "./Dialog";
import { ErrorNotice } from "./ErrorNotice";
import { openExternalUrl } from "./api";
import { swallow } from "./log";
import * as Ic from "./icons";

export function EmailLabel(p: { email: string }) {
  const at = () => p.email.lastIndexOf("@");
  return (
    <span class="p-account-email" title={p.email}>
      <span class="sr-only">{p.email}</span>
      <span class="p-email-local" aria-hidden="true">{at() > 0 ? p.email.slice(0, at()) : p.email}</span>
      <Show when={at() > 0}><span class="p-email-domain" aria-hidden="true">{p.email.slice(at())}</span></Show>
    </span>
  );
}

/** An account's place among its peers and how to move it. */
export type AccountRank = { index: number; count: number; move: (to: number) => void; moveFrom: (fromId: string, to: number) => void };

const ORDINALS = ["1st", "2nd", "3rd"];
export const ordinal = (n: number) => ORDINALS[n - 1] ?? `${n}th`;

export const RANK_DRAG_TYPE = "application/x-orb-account-rank";

/** The rank as a small badge next to the account's name. */
export function RankBadge(p: { rank: AccountRank; title: string }) {
  return <span class="p-rank" title={`Tried ${ordinal(p.rank.index + 1)} of ${p.rank.count} ${p.title} accounts`}>{ordinal(p.rank.index + 1)}</span>;
}

/** The account's place among its provider's accounts, with up/down buttons
 * and a drag handle (drop on another account row). Lives in the row body so
 * the header keeps its columns. */
export function RankControls(p: { rank: AccountRank; id: string; name: string; title: string }) {
  const r = () => p.rank;
  return (
    <div class="p-rank-row">
      <span class="s-row-desc" title={`Tried ${ordinal(r().index + 1)} of ${r().count} ${p.title} accounts`}>Tried {ordinal(r().index + 1)} of {r().count}</span>
      <div class="p-rank-actions">
      <span class="p-rank-grip" draggable="true" title="Drag onto another account to change the order" aria-hidden="true"
        onDragStart={e => { e.dataTransfer?.setData(RANK_DRAG_TYPE, p.id); if (e.dataTransfer) e.dataTransfer.effectAllowed = "move"; }}>⠿</span>
      <button type="button" class="icon-btn" aria-label={`Try ${p.name} earlier`} disabled={r().index === 0} onClick={() => r().move(r().index - 1)}>
        <Ic.FindPrevIcon size={13} />
      </button>
      <button type="button" class="icon-btn" aria-label={`Try ${p.name} later`} disabled={r().index === r().count - 1} onClick={() => r().move(r().index + 1)}>
        <Ic.FindNextIcon size={13} />
      </button>
      </div>
    </div>
  );
}

/** "Try earlier" / "Try later" entries for an account's action menu. */
export function rankMenuItems(rank: AccountRank | undefined): MenuEntry[] {
  if (!rank) return [];
  return [
    ...(rank.index > 0 ? [{ kind: "item" as const, label: "Try earlier", icon: Ic.FindPrevIcon, onClick: () => rank.move(rank.index - 1) }] : []),
    ...(rank.index < rank.count - 1 ? [{ kind: "item" as const, label: "Try later", icon: Ic.FindNextIcon, onClick: () => rank.move(rank.index + 1) }] : []),
  ];
}

/** The outer frame of an account row: drop target for reordering, the
 * expandable header, the action menu and the body. */
export function AccountRowFrame(p: {
  id: string;
  /** `data-*` attribute naming the row for tests and styles. */
  dataAttr?: Record<string, string>;
  rank?: AccountRank;
  disabled?: boolean;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  menuLabel: string;
  menuItems: () => MenuEntry[];
  header: JSX.Element;
  /** Controls between the header button and the menu button. */
  headerExtras?: JSX.Element;
  children?: JSX.Element;
}) {
  const [menu, setMenu] = createSignal(false);
  const [dropping, setDropping] = createSignal(false);
  let menuBtn!: HTMLButtonElement;
  return (
    <div class="p-acc-wrap" {...(p.dataAttr ?? {})} classList={{ "p-drop": dropping(), "is-disabled": !!p.disabled }}
      onDragOver={e => { if (p.rank && e.dataTransfer?.types.includes(RANK_DRAG_TYPE)) { e.preventDefault(); setDropping(true); } }}
      onDragLeave={() => setDropping(false)}
      onDrop={e => { setDropping(false); const fromId = e.dataTransfer?.getData(RANK_DRAG_TYPE); if (p.rank && fromId && fromId !== p.id) { e.preventDefault(); p.rank.moveFrom(fromId, p.rank.index); } }}>
      <div class="p-account-header">
        <button class="s-row p-acc p-acc-btn" aria-expanded={p.open} onClick={() => p.onOpenChange(!p.open)}>
          {p.header}
          <span class={`chev p-acc-chev ${p.open ? "open" : ""}`} aria-hidden="true"><Ic.ChevronRight size={14} /></span>
        </button>
        {p.headerExtras}
        <button ref={el => { menuBtn = el; }} class="icon-btn p-account-menu" aria-label={p.menuLabel} aria-haspopup="menu" aria-expanded={menu()} onClick={() => setMenu(m => !m)}><Ic.DotsIcon size={16} /></button>
      </div>
      <Show when={menu()}><Menu label="Actions" anchor={menuBtn} placement="bottom-end" width={196} class="popup-menu" onClose={() => setMenu(false)}><MenuList items={p.menuItems()} onPick={() => setMenu(false)} /></Menu></Show>
      <Show when={p.open}>
        <div class="p-acc-body">{p.children}</div>
      </Show>
    </div>
  );
}

/** One sign-in in progress: where to send the user and how it completes. */
export type OAuthLoginSession = { id: string; url: string; flow?: string; instructions?: string };
export type OAuthLoginStatus = { status: "completed" | "failed" | "pending" | string; message?: string };

/** The steps of one provider's browser sign-in. `poll` and `cancel` exist only
 * for sign-ins the server completes on its own. */
export interface OAuthLoginDriver {
  start(): Promise<OAuthLoginSession>;
  submit(session: OAuthLoginSession, pasted: string): Promise<OAuthLoginStatus>;
  poll?(session: OAuthLoginSession): Promise<OAuthLoginStatus>;
  cancel?(session: OAuthLoginSession): Promise<void>;
  /** A readable message for a failed step, and whether retrying can help. */
  describeError(error: unknown, step: "start" | "submit" | "poll"): { message: string; final?: boolean };
}

/**
 * The browser sign-in dialog: opens the provider's consent page, then either
 * waits for the server (polled flows, device codes) or takes the address the
 * browser landed on, which cannot load on this computer.
 */
export function OAuthLoginDialog(p: {
  title: string;
  driver: OAuthLoginDriver;
  accountEmail?: string;
  /** Label and placeholder of the paste field. */
  pasteLabel?: (session: OAuthLoginSession) => string;
  pastePlaceholder?: (session: OAuthLoginSession) => string;
  /** One line shown above the steps (e.g. terms the sign-in agrees to). */
  notice?: string;
  onClose: () => void;
  onDone: () => void;
}) {
  const [session, setSession] = createSignal<OAuthLoginSession | null>(null);
  // checking: the server accepted the callback and is confirming the new credential.
  // done: signed in, with a note the user should read before the dialog closes.
  const [phase, setPhase] = createSignal<"starting" | "awaiting" | "finishing" | "checking" | "done" | "failed">("starting");
  const [note, setNote] = createSignal<string | null>(null);
  const [error, setError] = createSignal<string | null>(null);
  const [final, setFinal] = createSignal(false);
  const [paste, setPaste] = createSignal("");
  const [resetting, setResetting] = createSignal(false);
  const [closing, setClosing] = createSignal(false);
  let disposed = false;
  let completed = false;
  let pollGeneration = 0;
  let pollTimer: ReturnType<typeof setInterval> | undefined;

  const stopPolling = () => {
    pollGeneration++;
    if (pollTimer) clearInterval(pollTimer);
    pollTimer = undefined;
  };
  const cancelSession = (s: OAuthLoginSession | null) => {
    if (s && !completed && p.driver.cancel) return p.driver.cancel(s).catch(swallow("accounts.cancelLogin"));
    return Promise.resolve();
  };
  onCleanup(() => { disposed = true; stopPolling(); void cancelSession(session()); });

  const finish = (message?: string) => {
    stopPolling();
    completed = true;
    if (message && message !== "Connected") { setError(null); setNote(message); setPhase("done"); }
    else p.onDone();
  };

  const fail = (e: unknown, step: "start" | "submit" | "poll") => {
    const d = p.driver.describeError(e, step);
    setFinal(!!d.final);
    setError(d.message);
    setPhase("failed");
  };

  const startPolling = (s: OAuthLoginSession) => {
    const poll = p.driver.poll;
    if (!poll) return;
    stopPolling();
    const generation = pollGeneration;
    pollTimer = setInterval(() => {
      poll(s)
        .then(st => {
          if (disposed || generation !== pollGeneration) return;
          if (st.status === "completed") finish(st.message);
          else if (st.status === "completing" && phase() !== "finishing") {
            setPhase("checking");
            if (st.message) setNote(st.message);
          } else if (st.status === "failed") { stopPolling(); setError(st.message ?? "login failed"); setPhase("failed"); }
        })
        .catch((e: unknown) => {
          if (disposed || generation !== pollGeneration) return;
          stopPolling();
          fail(e, "poll");
        });
    }, 2000);
  };

  const begin = () => {
    setPhase("starting"); setError(null); setNote(null); setFinal(false); setPaste("");
    p.driver.start()
      .then(s => {
        if (disposed) { void cancelSession(s); return; }
        setSession(s);
        setPhase("awaiting");
        startPolling(s);
        void openExternalUrl(s.url).catch(e => setError(String(e)));
      })
      .catch((e: unknown) => fail(e, "start"));
  };
  onMount(begin);

  const close = async () => {
    if (closing() || phase() === "finishing") return;
    if (phase() === "done") { p.onDone(); return; }
    setClosing(true);
    stopPolling();
    try {
      await cancelSession(session());
      completed = true;
      p.onClose();
    } finally { setClosing(false); }
  };
  const retry = async () => {
    if (resetting()) return;
    setResetting(true);
    stopPolling();
    try {
      const s = session();
      if (s && !completed && p.driver.cancel) await p.driver.cancel(s);
      setSession(null);
      begin();
    } catch (e) { setError(`Could not reset sign-in: ${String(e)}`); }
    finally { setResetting(false); }
  };

  const submit = () => {
    const s = session();
    const pasted = paste().trim();
    if (!s || !pasted || phase() === "finishing" || phase() === "checking") return;
    setPhase("finishing");
    setError(null);
    setNote(null);
    p.driver.submit(s, pasted)
      .then(st => {
        if (disposed) return;
        if (st.status === "completed") { finish(st.message); return; }
        if (st.status === "failed") { setError(st.message ?? "callback rejected"); setPhase("failed"); }
        else if (st.status === "completing") {
          // Keep Submit disabled while the server confirms the credential; polling ends it.
          setNote(st.message ?? null);
          setPhase("checking");
        } else setPhase("awaiting");
      })
      .catch((e: unknown) => fail(e, "submit"));
  };

  return (
    <Dialog
      title={p.title}
      busy={phase() === "finishing" || closing()} dirty={!!paste().trim() && phase() !== "checking" && phase() !== "done"}
      onClose={() => void close()}
      footer={requestClose =>
        <>
          <Show when={phase() === "failed" && !final()}><DialogButton disabled={resetting()} onClick={() => void retry()}>Try again</DialogButton></Show>
          <DialogButton disabled={phase() === "finishing" || closing()} onClick={requestClose}>
            {phase() === "failed" || phase() === "done" ? "Close" : "Cancel"}
          </DialogButton>
          <Show when={(phase() === "awaiting" || phase() === "finishing" || phase() === "checking" || phase() === "failed") && !!session() && session()?.flow !== "device"}>
            <DialogButton variant="primary" disabled={phase() === "finishing" || phase() === "checking" || closing() || !paste().trim()} onClick={submit}>
              {phase() === "finishing" ? "Submitting…" : phase() === "checking" ? "Checking…" : "Submit callback"}
            </DialogButton>
          </Show>
        </>
      }
    >
      <Show when={p.notice}><p class="s-row-desc">{p.notice}</p></Show>
      <Show when={phase() === "starting"}>
        <p class="s-lead">Starting the account login…</p>
      </Show>
      <Show when={phase() === "done"}>
        <p class="s-lead">Signed in.</p>
        <p class="s-row-desc">{note()}</p>
      </Show>
      <Show when={phase() === "failed"}>
        <p class="s-lead">Could not complete the login.</p>
        <Show when={!session()}><ErrorNotice error={error()!} /></Show>
        <Show when={/^(404|405)\b/.test(error() ?? "")}>
          <p class="s-row-desc">This backend build does not expose the login endpoints yet. Deploy the updated Core backend first.</p>
        </Show>
      </Show>
      <Show when={phase() === "checking"}>
        <p class="s-lead" role="status">{note() ?? "Callback received. Checking the new sign-in…"}</p>
      </Show>
      <Show when={phase() === "awaiting" || phase() === "finishing" || (phase() === "failed" && !!session())}>
        <p class="s-lead">
          {session()?.instructions ?? (session()?.flow === "device"
            ? "Authorize in the browser window that just opened and enter the code shown — the login completes automatically."
            : "Authorize in the browser window that just opened. The redirect to localhost will fail — copy the full URL from the address bar and paste it here.")}
        </p>
        <div class="field">
          <Show when={p.accountEmail}><p>Sign in as {p.accountEmail} to reconnect this account.</p></Show>
          <span>Auth URL</span>
          <div class="p-url">
            <code>{session()?.url}</code>
            <DialogButton onClick={() => session() && void openExternalUrl(session()!.url)}>
              Open
            </DialogButton>
            <DialogButton onClick={() => { const url = session()?.url; if (url) void navigator.clipboard.writeText(url).catch(e => setError(String(e))); }}>Copy link</DialogButton>
          </div>
        </div>
        <Show when={session()?.flow !== "device"}>
          <Field label={session() && p.pasteLabel ? p.pasteLabel(session()!) : "Authorization code or redirect URL"}>
            <input
              type="text"
              placeholder={session() && p.pastePlaceholder ? p.pastePlaceholder(session()!) : "Paste the code or full redirect URL"}
              value={paste()}
              onInput={(e) => setPaste(e.currentTarget.value)}
              onKeyDown={(e) => { if (!e.isComposing && e.key === "Enter") { e.preventDefault(); submit(); } }}
            />
          </Field>
        </Show>
        <Show when={error()}>
          <ErrorNotice error={error()!} />
        </Show>
      </Show>
    </Dialog>
  );
}
