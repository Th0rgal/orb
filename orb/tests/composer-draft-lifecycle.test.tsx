import { cleanup, fireEvent, render, screen } from "@solidjs/testing-library";
import { Show, createSignal } from "solid-js";
import { afterEach, expect, it, vi } from "vitest";
import { Composer } from "../src/composer/Composer";
import { readComposerDraft, saveComposerDraft, type ComposerDraft } from "../src/composerDrafts";

vi.mock("../src/composerDrafts", async original => ({
  ...await original<typeof import("../src/composerDrafts")>(),
  readComposerDraft: vi.fn(),
  saveComposerDraft: vi.fn().mockResolvedValue(undefined),
}));
afterEach(() => { cleanup(); vi.clearAllMocks(); });

it("flushes a draft typed before storage hydration when the composer closes", () => {
  vi.mocked(readComposerDraft).mockReturnValue(new Promise(() => {}));
  const view = render(() => <Composer scope="m:quick" placeholder="Reply" busy={false} onSend={() => {}} />);
  fireEvent.input(screen.getByPlaceholderText("Reply"), { target: { value: "Keep my unfinished reply" } });
  view.unmount();
  expect(saveComposerDraft).toHaveBeenCalledWith("m:quick", expect.objectContaining({ text: "Keep my unfinished reply" }));
});

it("does not overwrite an unseen stored draft if the composer closes before loading", () => {
  vi.mocked(readComposerDraft).mockReturnValue(new Promise(() => {}));
  const view = render(() => <Composer scope="m:untouched" placeholder="Reply" busy={false} onSend={() => {}} />);
  view.unmount();
  expect(saveComposerDraft).not.toHaveBeenCalled();
});

it("cancels a pending debounced draft save when a message is sent quickly so remounting stays empty", async () => {
  vi.useFakeTimers();
  try {
    vi.mocked(readComposerDraft).mockResolvedValue(undefined);
    const view = render(() => <Composer scope="m:archived-resume" placeholder="Reply" busy={false} onSend={async () => true} />);
    await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("m:archived-resume"));
    const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
    fireEvent.input(input, { target: { value: "quel est le statut de l’EV bench ?" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await vi.waitFor(() => expect(saveComposerDraft).toHaveBeenCalledWith("m:archived-resume", { text: "", images: [] }));
    vi.mocked(saveComposerDraft).mockClear();
    vi.advanceTimersByTime(250);
    expect(saveComposerDraft).not.toHaveBeenCalled();
    view.unmount();
    expect(saveComposerDraft).not.toHaveBeenCalledWith("m:archived-resume", expect.objectContaining({ text: "quel est le statut de l’EV bench ?" }));
  } finally {
    vi.useRealTimers();
  }
});

it("collapses an expanded multiline textarea when switching to a scope without a stored draft", async () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const [scope, setScope] = createSignal("m:expanded");
  render(() => <Composer scope={scope()} placeholder="Reply" busy={false} onSend={() => {}} />);
  await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("m:expanded"));
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  const composer = input.closest(".composer") as HTMLElement;
  input.value = "line 1\nline 2\nline 3\nline 4";
  fireEvent.input(input, { target: { value: input.value } });
  expect(composer.classList.contains("tall")).toBe(true);

  setScope("m:clean");
  await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("m:clean"));
  expect(input.value).toBe("");
  expect(input.style.height).toBe("");
  expect(composer.classList.contains("tall")).toBe(false);
});

it("performs zero saveComposerDraft writes when switching across untouched scopes", async () => {
  vi.mocked(readComposerDraft).mockImplementation(async scope =>
    scope === "m:with-draft" ? { text: "Existing draft", images: [] } : undefined,
  );
  const [scope, setScope] = createSignal("m:empty-1");
  const view = render(() => <Composer scope={scope()} placeholder="Reply" busy={false} onSend={() => {}} />);
  await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("m:empty-1"));

  setScope("m:with-draft");
  await vi.waitFor(() => expect((screen.getByPlaceholderText("Reply") as HTMLTextAreaElement).value).toBe("Existing draft"));

  setScope("m:empty-2");
  await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("m:empty-2"));

  view.unmount();
  expect(saveComposerDraft).not.toHaveBeenCalled();
});

it("preserves caret position on mid-string edits and toggles has-value without clearing placeholder", () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  render(() => <Composer scope="m:caret" placeholder="Send follow-up" busy={false} onSend={() => {}} />);
  const input = screen.getByPlaceholderText("Send follow-up") as HTMLTextAreaElement;
  expect(input.classList.contains("has-value")).toBe(false);

  // Typing in the middle of an existing draft must not reassign ta.value and jump the caret.
  input.value = "the quick";
  input.setSelectionRange(3, 3);
  fireEvent.input(input);
  expect(input.classList.contains("has-value")).toBe(true);
  expect(input.selectionStart).toBe(3);
  expect(input.selectionEnd).toBe(3);
  expect(input.getAttribute("placeholder")).toContain("Send follow-up");

  input.value = "";
  fireEvent.input(input);
  expect(input.classList.contains("has-value")).toBe(false);
});



it.each([true, false])("persists new typing before and after a delayed send resolves %s", async accepted => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  let finish!: (ok: boolean) => void;
  const send = vi.fn(() => new Promise<boolean>(resolve => { finish = resolve; }));
  const pending = vi.fn();
  const view = render(() => <Composer scope="m:slow" missionId="slow" placeholder="Reply" busy={false}
    allowConcurrentSend onPending={pending} onSend={send} />);
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  fireEvent.input(input, { target: { value: "outgoing" } });
  fireEvent.keyDown(input, { key: "Enter" });
  await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(1));
  fireEvent.input(input, { target: { value: "new draft" } });
  await vi.waitFor(() => expect(saveComposerDraft).toHaveBeenLastCalledWith("m:slow", expect.objectContaining({ text: "new draft" })));
  finish(accepted);
  await new Promise(resolve => setTimeout(resolve, 0));
  pending.mock.calls[0][0].retry();
  expect(input.value).toBe("new draft");
  expect(send).toHaveBeenCalledTimes(1);
  view.unmount();
  expect(saveComposerDraft).toHaveBeenLastCalledWith("m:slow", expect.objectContaining({ text: "new draft" }));
});

it("keeps the second identical send pending when the first reply arrives", async () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const replies: ((ok: boolean) => void)[] = [];
  const send = vi.fn((..._args: unknown[]) => new Promise<boolean>(resolve => replies.push(resolve)));
  const pending = vi.fn(), busy = vi.fn();
  render(() => <Composer scope="m:two" missionId="two" placeholder="Reply" busy={false}
    allowConcurrentSend onSendBusy={busy} onPending={pending} onSend={send} />);
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  for (let i = 0; i < 2; i++) {
    fireEvent.input(input, { target: { value: "same" } });
    fireEvent.keyDown(input, { key: "Enter" });
  }
  await vi.waitFor(() => expect(replies).toHaveLength(2));
  expect(send.mock.calls[0][3]).toBe(pending.mock.calls[0][1]);
  expect(send.mock.calls[1][3]).toBe(pending.mock.calls[1][1]);
  expect(send.mock.calls[0][3]).not.toBe(send.mock.calls[1][3]);
  replies[0](true);
  await vi.waitFor(() => expect(saveComposerDraft).toHaveBeenLastCalledWith("m:two", expect.objectContaining({ text: "same" })));
  expect(busy).toHaveBeenLastCalledWith(true);
  replies[1](false);
  await vi.waitFor(() => expect(input.value).toBe("same"));
  expect(busy).toHaveBeenLastCalledWith(false);
});

it.each([false, true])("routes a late failure only to its own attempt (scope changed: %s)", async changed => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const [scope, setScope] = createSignal("first");
  const pending = vi.fn(), error = vi.fn(), detached = vi.fn(() => "retained" as const);
  let reject!: (error: Error) => void;
  const send = vi.fn(() => new Promise<boolean>((_, fail) => { reject = fail; }));
  render(() => <Composer scope={scope()} missionId={scope()} placeholder="Reply" busy={false}
    allowConcurrentSend onPending={pending} onSendError={error} onDetachedFailure={detached} onSend={send} />);
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  fireEvent.input(input, { target: { value: "first draft" } });
  fireEvent.keyDown(input, { key: "Enter" });
  await vi.waitFor(() => expect(send).toHaveBeenCalledOnce());
  if (changed) setScope("second");
  fireEvent.input(input, { target: { value: "new draft" } });
  reject(new Error("first failed"));
  await vi.waitFor(() => expect(pending).toHaveBeenLastCalledWith(null, pending.mock.calls[0][1]));
  if (changed) expect(detached).not.toHaveBeenCalled();
  else expect(detached).toHaveBeenCalledWith(pending.mock.calls[0][1], "first draft", [], expect.any(Function), "first failed");
  expect(error).not.toHaveBeenCalled();
  expect(input.value).toBe("new draft");
});

it("restores the draft when the consumer throws before taking retry ownership", async () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const error = vi.fn();
  render(() => <Composer scope="m:throw" missionId="throw" placeholder="Reply" busy={false}
    onPending={() => {}} onSendError={error} onSend={() => { throw new Error("stage failed"); }} />);
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  fireEvent.input(input, { target: { value: "keep me" } });
  fireEvent.keyDown(input, { key: "Enter" });
  await vi.waitFor(() => expect(error).toHaveBeenCalledWith("stage failed"));
  expect(input.value).toBe("keep me");
});

it("does not retarget a prepared edit when another row becomes active before dispatch", async () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const [key, setKey] = createSignal("first-hold");
  const send = vi.fn();
  const pending = vi.fn();
  render(() => <Composer scope="m:edit" missionId="edit" placeholder="Reply" busy
    editingQueued={{key:key(),onCancel:()=>{}}} onPending={pending} onSend={send} />);
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  fireEvent.input(input, { target: { value: "first edit" } });
  fireEvent.keyDown(input, { key: "Enter" });
  expect(input.value).toBe("");
  setKey("second-hold");
  fireEvent.input(input, { target: { value: "second edit" } });
  await new Promise(resolve => setTimeout(resolve, 0));
  expect(send).not.toHaveBeenCalled();
  expect(pending).toHaveBeenLastCalledWith(null, expect.any(String));
  expect(input.value).toBe("second edit");
});

it("cannot submit a new message or drain the queue while waiting for an edit hold", async () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const send = vi.fn(), drain = vi.fn();
  const [pending,setPending] = createSignal(true);
  render(() => <Composer scope="m:hold" missionId="hold" placeholder="Reply" busy allowConcurrentSend
    editingQueued={{key:"hold",pending:pending(),onCancel:()=>{}}} onEmptySubmit={drain} onSend={send} />);
  const input = screen.getByPlaceholderText("Reply") as HTMLTextAreaElement;
  expect(input.readOnly).toBe(true);
  fireEvent.keyDown(input, { key: "Enter" });
  expect(drain).not.toHaveBeenCalled();
  fireEvent.input(input, { target: { value: "draft" } });
  fireEvent.keyDown(input, { key: "Enter" });
  await new Promise(resolve => setTimeout(resolve, 0));
  expect(send).not.toHaveBeenCalled();
  setPending(false);
  expect(input.readOnly).toBe(false);
});

it.each(['/btw','/btw edited text'])('keeps %s in the queued edit instead of routing a side question',async text=>{
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const send=vi.fn().mockResolvedValue(true),ask=vi.fn(),open=vi.fn();
  render(()=><Composer scope="m:btw-edit" missionId="btw-edit" placeholder="Reply" busy
    editingQueued={{key:"hold",onCancel:()=>{}}} onSend={send} onBtw={ask} onOpenBtw={open}/>);
  const input=screen.getByPlaceholderText('Reply') as HTMLTextAreaElement;
  fireEvent.input(input,{target:{value:text}});
  fireEvent.keyDown(input,{key:'Enter'});
  await new Promise(resolve=>setTimeout(resolve,0));
  expect(open).not.toHaveBeenCalled();
  expect(ask).not.toHaveBeenCalled();
  expect(send).toHaveBeenCalledOnce();
  expect(send.mock.calls[0][0]).toBe(text);
});

it("reports a rejected goal draft atomically so validation survives restoration", async () => {
  vi.mocked(readComposerDraft).mockResolvedValue(undefined);
  const restored: string[] = [];
  let rejected = false;
  render(() => <Composer scope="new-agent" placeholder="Launch" busy={false}
    onPending={() => {}} onDraft={value => { if (rejected) restored.push(value); }}
    onSend={async value => { rejected = value === "/goal"; return false; }} />);
  const input = screen.getByPlaceholderText("Launch") as HTMLTextAreaElement;
  fireEvent.input(input, { target: { value: "/goal " } });
  expect(input.value).toBe("");
  fireEvent.keyDown(input, { key: "Enter" });
  await vi.waitFor(() => expect(restored).toContain("/goal"));
  expect(restored).toEqual(["/goal"]);
  expect(document.activeElement).toBe(input);
});

it.each([true, false])(
  "clears New Agent draft when onSend unmounts the composer on success (autosaved before Enter: %s)",
  async (autosavedBeforeSend) => {
    const store = new Map<string, ComposerDraft>();
    vi.mocked(readComposerDraft).mockImplementation(async (scope) => store.get(scope));
    vi.mocked(saveComposerDraft).mockImplementation(async (scope, draft) => {
      if (!draft.text && !draft.images.length && !draft.mode && !draft.uploads?.length) store.delete(scope);
      else store.set(scope, structuredClone(draft));
    });
    const [mounted, setMounted] = createSignal(true);
    render(() => (
      <Show when={mounted()}>
        <Composer
          scope="new-agent"
          placeholder="Launch"
          busy={false}
          onPending={() => {}}
          onSend={async () => {
            // Mirrors App.tsx create(): open("m:new") + finally { setCreating(false) }
            // unmounts <Composer scope="new-agent" /> synchronously before returning true.
            setMounted(false);
            return true;
          }}
        />
      </Show>
    ));
    await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("new-agent"));
    const input = screen.getByPlaceholderText("Launch") as HTMLTextAreaElement;
    fireEvent.input(input, { target: { value: "Investigate theorem prover latency" } });
    if (autosavedBeforeSend) {
      await new Promise((r) => setTimeout(r, 220));
      expect(store.get("new-agent")?.text).toBe("Investigate theorem prover latency");
    }
    fireEvent.keyDown(input, { key: "Enter" });
    await vi.waitFor(() => expect(mounted()).toBe(false));
    await vi.waitFor(() => expect(store.has("new-agent")).toBe(false));

    // Reopening New Agent must NOT prefill the already-sent message.
    setMounted(true);
    const reopened = (await screen.findByPlaceholderText("Launch")) as HTMLTextAreaElement;
    await new Promise((r) => setTimeout(r, 20));
    expect(reopened.value).toBe("");
  },
);

it("prefills New Agent draft on reopen when launch failed after navigating away, and preserves newer typing", async () => {
  const store = new Map<string, ComposerDraft>();
  vi.mocked(readComposerDraft).mockImplementation(async (scope) => store.get(scope));
  vi.mocked(saveComposerDraft).mockImplementation(async (scope, draft) => {
    if (!draft.text && !draft.images.length && !draft.mode && !draft.uploads?.length) store.delete(scope);
    else store.set(scope, structuredClone(draft));
  });

  // 1) Launch fails after unmounting -> draft MUST remain stored and prefill on reopen.
  const [mounted, setMounted] = createSignal(true);
  render(() => (
    <Show when={mounted()}>
      <Composer
        scope="new-agent"
        placeholder="Launch"
        busy={false}
        onPending={() => {}}
        onSend={async () => {
          setMounted(false);
          return false;
        }}
      />
    </Show>
  ));
  await vi.waitFor(() => expect(readComposerDraft).toHaveBeenCalledWith("new-agent"));
  const input = screen.getByPlaceholderText("Launch") as HTMLTextAreaElement;
  fireEvent.input(input, { target: { value: "Keep this failed launch prompt" } });
  fireEvent.keyDown(input, { key: "Enter" });
  await vi.waitFor(() => expect(mounted()).toBe(false));
  await new Promise((r) => setTimeout(r, 20));
  expect(store.get("new-agent")?.text).toBe("Keep this failed launch prompt");

  setMounted(true);
  await vi.waitFor(() =>
    expect((screen.getByPlaceholderText("Launch") as HTMLTextAreaElement).value).toBe("Keep this failed launch prompt"),
  );
  cleanup();

  // 2) If a remounted New Agent composer has a newer draft typed before an earlier in-flight send resolves,
  //    the earlier send completing must NOT wipe out the newer draft.
  store.clear();
  let resolveFirst!: (ok: boolean) => void;
  let callCount = 0;
  const [showFirst, setShowFirst] = createSignal(true);
  render(() => (
    <Show
      when={showFirst()}
      fallback={<Composer scope="new-agent" placeholder="Launch 2" busy={false} onPending={() => {}} onSend={async () => true} />}
    >
      <Composer
        scope="new-agent"
        placeholder="Launch 1"
        busy={false}
        onPending={() => {}}
        onSend={() => {
          callCount++;
          return new Promise<boolean>((r) => {
            resolveFirst = r;
          });
        }}
      />
    </Show>
  ));
  const firstInput = screen.getByPlaceholderText("Launch 1") as HTMLTextAreaElement;
  fireEvent.input(firstInput, { target: { value: "First sent prompt" } });
  fireEvent.keyDown(firstInput, { key: "Enter" });
  await vi.waitFor(() => expect(callCount).toBe(1));
  setShowFirst(false);
  const secondInput = (await screen.findByPlaceholderText("Launch 2")) as HTMLTextAreaElement;
  // Even before the 180ms autosave debounce fires, typing a newer draft must protect it from the earlier send settling.
  fireEvent.input(secondInput, { target: { value: "Second unsent draft" } });
  resolveFirst(true);
  await new Promise((r) => setTimeout(r, 220));
  expect(store.get("new-agent")?.text).toBe("Second unsent draft");
  expect(secondInput.value).toBe("Second unsent draft");
  cleanup();

  // 3) Conversely, if a remounted New Agent composer hydrated the still-in-flight prompt untouched
  //    and the earlier launch then succeeds, both storage and the untouched editor clear automatically.
  store.clear();
  let resolveInFlight!: (ok: boolean) => void;
  const [showInitial, setShowInitial] = createSignal(true);
  render(() => (
    <Show
      when={showInitial()}
      fallback={<Composer scope="new-agent" placeholder="Launch Reopened" busy={false} onPending={() => {}} onSend={async () => true} />}
    >
      <Composer
        scope="new-agent"
        placeholder="Launch Initial"
        busy={false}
        onPending={() => {}}
        onSend={() =>
          new Promise<boolean>((r) => {
            resolveInFlight = r;
          })
        }
      />
    </Show>
  ));
  const initialInput = screen.getByPlaceholderText("Launch Initial") as HTMLTextAreaElement;
  fireEvent.input(initialInput, { target: { value: "In-flight launch prompt" } });
  fireEvent.keyDown(initialInput, { key: "Enter" });
  await vi.waitFor(() => expect(typeof resolveInFlight).toBe("function"));
  setShowInitial(false);
  const reopenedInput = (await screen.findByPlaceholderText("Launch Reopened")) as HTMLTextAreaElement;
  await vi.waitFor(() => expect(reopenedInput.value).toBe("In-flight launch prompt"));

  resolveInFlight(true);
  await vi.waitFor(() => expect(reopenedInput.value).toBe(""));
  expect(store.has("new-agent")).toBe(false);
});
