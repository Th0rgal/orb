import { swallow } from "./log";
import {
  Show,
  createEffect,
  createMemo,
  createSignal,
  createUniqueId,
  onCleanup,
} from "solid-js";
import { Popover } from "./Popover";
import * as Ic from "./icons";
import { PlanDetails, type PlanProgressData } from "./PlanProgress";
import { GoalTag } from "./goal";
import { localSessionGit } from "./localAgents";
import { getMission } from "./api";

export interface SessionPreviewData {
  id: string;
  title: string;
  local: boolean;
  destination: string;
  directory?: string | null;
  parent?: string;
  children?: number;
  project?: string | null;
  harness?: string;
  model?: string;
  effort?: string;
  context?: number | null;
}
export function SessionPreview(p: {
  data: SessionPreviewData;
  goal?: boolean;
  plan?: PlanProgressData;
  ownerUsername?: string | null;
  participant?: boolean;
  onOpenSettings?: () => void;
  onShare?: () => void;
}) {
  const tipId = createUniqueId();
  const [open, setOpen] = createSignal(false);
  const [git, setGit] = createSignal<{
    repository: string;
    branch?: string | null;
  } | null>(null);
  const [served, setServed] = createSignal<string | null>();
  let button!: HTMLButtonElement;
  let showTimer: ReturnType<typeof setTimeout> | undefined;
  let hideTimer: ReturnType<typeof setTimeout> | undefined;
  let generation = 0;
  let checkedAt = 0;
  const cancelTimers = () => {
    clearTimeout(showTimer);
    clearTimeout(hideTimer);
  };
  const close = () => {
    cancelTimers();
    setOpen(false);
  };
  const show = () => {
    cancelTimers();
    setOpen(true);
    if (Date.now() - checkedAt < (p.data.local ? 15000 : 3000)) return;
    const epoch = generation;
    if (!p.data.local) {
      if (!p.data.id || !p.data.harness) return;
      checkedAt = Date.now();
      // A route can move to another model between turns, so ask each time the card opens.
      void getMission(p.data.id, { coreOnly: true, includeHistory: false })
        .then((mission) => {
          if (epoch === generation) setServed(mission.served_model);
        })
        .catch(swallow("sessionPreview.model"));
      return;
    }
    if (!p.data.directory) return;
    checkedAt = Date.now();
    void localSessionGit(p.data.directory)
      .then((value) => {
        if (epoch === generation) setGit(value);
      })
      .catch(swallow("sessionPreview.git"));
  };
  const hover = () => {
    clearTimeout(hideTimer);
    if (!open()) showTimer = setTimeout(show, 220);
  };
  const leave = () => {
    clearTimeout(showTimer);
    hideTimer = setTimeout(close, 140);
  };
  const identity = createMemo(
    () => `${p.data.id}\0${p.data.directory ?? ""}\0${p.data.local}`,
  );
  createEffect(() => {
    identity();
    generation++;
    checkedAt = 0;
    setGit(null);
    setServed(null);
    close();
  });
  onCleanup(() => {generation++; cancelTimers();});
  return (
    <>
      <button
        ref={button}
        class="session-title"
        aria-label={`Session details: ${p.data.title}`}
        aria-describedby={open() ? tipId : undefined}
        onPointerEnter={hover}
        onPointerLeave={leave}
        onFocus={show}
        onBlur={leave}
        onClick={show}
      >
        <Show when={p.goal}><GoalTag class="small" /></Show>
        <Show when={p.plan}><span class="goal-tag small plan-tag"><Ic.PlanIcon size={12}/><span class="goal-tag-label">Plan</span></span></Show>
        <span class="session-title-text">{p.data.title}</span>
        <Show when={p.data.local} fallback={<Ic.CloudIcon />}>
          <Ic.LaptopIcon />
        </Show>
      </button>
      <Show when={open()}>
        <Popover anchor={button} id={tipId} label="Session details" class="session-preview" width={360} trap={false} restoreFocus={false} onClose={close} onMouseEnter={() => clearTimeout(hideTimer)} onMouseLeave={leave}>
            <div class="session-preview-title">{p.data.title}</div>
            <Show when={p.participant && p.ownerUsername}>
              <div class="session-preview-row">
                <Ic.UsersIcon />
                <span>Shared by @{p.ownerUsername} · Participant</span>
              </div>
            </Show>
            <Show when={p.data.parent}><div class="session-preview-row"><span>Parent session</span><span>{p.data.parent}</span></div></Show>
            <Show when={p.data.children}><div class="session-preview-row"><span>Worker sessions</span><span>{p.data.children}</span></div></Show>
            <Show when={git()}>
              {(g) => (
                <div class="session-preview-row">
                  <Ic.BranchIcon />
                  <div>
                    {g().repository}
                    <Show when={g().branch}>
                      <span class="session-preview-secondary">
                        {g().branch}
                      </span>
                    </Show>
                  </div>
                </div>
              )}
            </Show>
            <Show when={p.data.directory}>
              <div class="session-preview-row">
                <Ic.FolderIcon />
                <span>{p.data.directory}</span>
              </div>
            </Show>
            <div class="session-preview-row">
              <Show when={p.data.local} fallback={<Ic.CloudIcon />}>
                <Ic.LaptopIcon />
              </Show>
              <span>{p.data.destination}</span>
            </div>
            <Show when={p.data.model || p.data.harness}>
              <div class="session-preview-row">
                <Ic.CubeIcon />
                <div>
                  {p.data.model || "Default model"}
                  {p.data.effort ? ` · ${p.data.effort}` : ""}
                  <Show when={served()}><span class="session-preview-served"> {served()}</span></Show>
                  <Show when={p.data.harness}>
                    <span class="session-preview-secondary">
                      {p.data.harness}
                    </span>
                  </Show>
                </div>
              </div>
            </Show>
            <Show when={p.data.context != null}>
              <div class="session-preview-row">
                <Ic.ContextRing pct={p.data.context!} />
                <span>
                  ≈ {p.data.context}% context
                  <span class="session-preview-secondary">
                    Estimated from the visible conversation
                  </span>
                </span>
              </div>
            </Show>
            <Show when={p.plan}>{plan=><PlanDetails data={plan()}/>}</Show>
            <Show when={p.data.project}>
              <div class="session-preview-project">
                Project · {p.data.project}
              </div>
            </Show>
            <Show when={(p.onOpenSettings || p.onShare) && !p.data.local}>
              <div class="popover-foot">
                <Show when={p.onShare}>
                  <button
                    type="button"
                    class="s-btn sm"
                    onClick={() => {
                      close();
                      p.onShare?.();
                    }}
                  >
                    <Ic.UsersIcon />
                    <span>Share…</span>
                  </button>
                </Show>
                <Show when={p.onOpenSettings}>
                  <button
                    type="button"
                    class="s-btn sm"
                    onClick={() => {
                      close();
                      p.onOpenSettings?.();
                    }}
                  >
                    <Ic.SlidersIcon />
                    <span>Mission settings</span>
                  </button>
                </Show>
              </div>
            </Show>
        </Popover>
      </Show>
    </>
  );
}
