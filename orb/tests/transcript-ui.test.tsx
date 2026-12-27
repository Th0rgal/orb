import { describe, it, expect } from "vitest";
import { render } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { Transcript, buildTranscript } from "../src/Transcript";
import type { StreamEvent } from "../src/stream";
import { resumePrompt } from "../src/messagePresentation";

const ev = (type: string, data: Record<string, unknown>): StreamEvent => ({ type, data });

describe("thinking fold", () => {
  it("shows one Thinking header and the thought text, not a nested work fold", () => {
    const items = buildTranscript([
      ev("thinking", { content: "Need to inspect the kernel.", done: false }),
    ]);
    const { container } = render(() => <Transcript items={items} />);
    const heads = container.querySelectorAll(".st-think-head");
    expect(heads).toHaveLength(1);
    expect(heads[0].textContent).toMatch(/^Thinking/);
    expect(container.querySelectorAll(".st-work")).toHaveLength(0);
    expect(container.querySelector(".st-think-body")?.textContent).toBe("Need to inspect the kernel.");
  });

  it("keeps tools in a work fold and inlines thought text without a second Thinking header", () => {
    const items = buildTranscript([
      ev("thinking", { content: "I'll read the file.", done: true }),
      ev("tool_call", { tool_call_id: "a", name: "read", args: { path: "guard.ts" } }),
    ]);
    const { container } = render(() => <Transcript items={items} />);
    expect(container.querySelectorAll(".st-work-head")).toHaveLength(1);
    expect(container.querySelectorAll(".st-think-head")).toHaveLength(0);
    container.querySelector<HTMLButtonElement>(".st-work-head")!.click();
    expect(container.querySelector(".st-think-body")?.textContent).toBe("I'll read the file.");
    expect(container.querySelector(".st-tool-name")?.textContent).toBe("read");
  });

  it("auto-collapses completed standalone thoughts and formats inline code and bold when expanded", () => {
    const items = buildTranscript([
      ev("thinking", { content: "Checking `src/styles.css` and **MissionDock**.", done: true }),
    ]);
    const { container } = render(() => <Transcript items={items} />);
    expect(container.querySelector(".st-think-body")).toBeNull();
    container.querySelector<HTMLButtonElement>(".st-think-head")!.click();
    const body = container.querySelector(".st-think-body");
    expect(body).not.toBeNull();
    expect(body?.querySelector("code")?.textContent).toBe("src/styles.css");
    expect(body?.querySelector("strong")?.textContent).toBe("MissionDock");
  });

  it("groups every consecutive thought, including the live one, into one fold with the header above", () => {
    const items = buildTranscript([
      ev("thinking", { content: "First thought", done: true }),
      ev("thinking", { content: "Second thought", done: true }),
      ev("thinking", { content: "Current thought in progress", done: false }),
    ]);
    const { container } = render(() => <Transcript items={items} />);
    const folds = container.querySelectorAll(".st-think-fold");
    expect(folds).toHaveLength(1);
    const fold = folds[0] as HTMLElement;
    const head = fold.querySelector<HTMLButtonElement>(".st-think-fold-head")!;
    expect(head.textContent).toBe("3 thoughts");
    expect(fold.firstElementChild).toBe(head);
    // The live thought opens the fold so its streaming text is visible, inside the group.
    expect(head.getAttribute("aria-expanded")).toBe("true");
    const heads = container.querySelectorAll(".st-think-head");
    expect(heads).toHaveLength(3);
    heads.forEach(h => expect(fold.querySelector(".st-think-fold-body")!.contains(h)).toBe(true));
    expect(container.querySelector(".st-think-fold-body .st-think-body")?.textContent).toBe("Current thought in progress");
    expect(container.querySelectorAll(".st-think:not(.st-think-fold-body .st-think)")).toHaveLength(0);

    head.click();
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(container.querySelectorAll(".st-think-head")).toHaveLength(0);
  });

  it("closes an open thinking block when tool_call or text_delta follows, and never shimmers Thinking when working is false", () => {
    const items = buildTranscript([
      ev("thinking", { content: "Checking CI status.", done: false }),
      ev("tool_call", { tool_call_id: "c1", name: "Bash", args: { command: "gh pr checks" } }),
      ev("tool_result", { tool_call_id: "c1", name: "Bash", result: "ok" }),
      ev("text_delta", { content: "All checks passed." }),
    ]);
    const think = items.find((it) => it.kind === "think");
    expect(think && think.kind === "think" ? think.done : undefined).toBe(true);
    const { container } = render(() => <Transcript items={items} working={false} />);
    const workHead = container.querySelector(".st-work-head");
    expect(workHead?.textContent).not.toContain("Thinking");
    expect(workHead?.querySelector(".shimmer")).toBeNull();
  });

  it("never renders a live Thinking work fold or shimmering thought when working is false even if a cached item has done:false", () => {
    const { container } = render(() => (
      <Transcript
        working={false}
        items={[
          { kind: "think", key: "t-stale", text: "Stale thought", done: false },
          { kind: "tool", key: "tool-1", callId: "1", name: "Bash", args: { command: "ls" }, result: "ok", done: true },
        ]}
      />
    ));
    const workHead = container.querySelector(".st-work-head");
    expect(workHead?.textContent).not.toContain("Thinking");
    expect(workHead?.querySelector(".shimmer")).toBeNull();
  });

  it("loads finished thought groups collapsed", () => {
    const items = buildTranscript([
      ev("thinking", { content: "A", done: true }),
      ev("thinking", { content: "B", done: true }),
      ev("assistant_message", { id: "m", content: "Done." }),
    ]);
    const { container } = render(() => <Transcript items={items} />);
    const head = container.querySelector<HTMLButtonElement>(".st-think-fold-head")!;
    expect(head.textContent).toBe("2 thoughts");
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(container.querySelectorAll(".st-think-head")).toHaveLength(0);
  });

  it("keeps a live thought open when it finalizes, so the layout does not jump", () => {
    const [items, setItems] = createSignal(buildTranscript([
      ev("thinking", { content: "Streaming", done: false }),
    ]));
    const { container } = render(() => <Transcript items={items()} />);
    expect(container.querySelector(".st-think-body")?.textContent).toBe("Streaming");
    setItems(buildTranscript([ev("thinking", { content: "Streaming", done: true })]));
    expect(container.querySelector(".st-think-head")?.getAttribute("aria-expanded")).toBe("true");
    expect(container.querySelector(".st-think-body")?.textContent).toBe("Streaming");
  });
});

it("latest checklist is visible outside folded raw work, with real progress and no Plan/Build control",()=>{
  const items=buildTranscript([
    ev("tool_call",{tool_call_id:"old",name:"TodoWrite",args:{todos:[{content:"Old task",status:"pending",activeForm:"Working"}]}}),
    ev("tool_call",{tool_call_id:"new",name:"update_plan",args:{plan:[{step:"Plan a build",status:"completed"},{step:"Check result",status:"in_progress"}]}}),
    ev("tool_call",{tool_call_id:"bad",name:"todowrite",args:{todos:[{content:"Invented",status:"maybe"}]}}),
  ]);
  const {container}=render(()=><Transcript items={items}/>);
  expect(container.querySelectorAll('.st-work-body')).toHaveLength(0);
  expect(container.querySelector('.mission-tasks')?.textContent).toContain('1/2 completed');
  expect(container.querySelector('.mission-tasks')?.textContent).not.toContain('Old task');
  expect(container.querySelector('.mission-tasks')?.textContent).not.toContain('Invented');
  expect(container.querySelector('progress')?.value).toBe(1);
  container.querySelector<HTMLButtonElement>('.st-work-head')!.click();
  expect(container.querySelectorAll('.st-tool')).toHaveLength(3);
  expect([...container.querySelectorAll('button')].some(button=>['Plan','Build'].includes(button.textContent??''))).toBe(false);

  const afterFollowUp=buildTranscript([
    ev("tool_call",{tool_call_id:"new",name:"update_plan",args:{plan:[{step:"Plan a build",status:"completed"}]}}),
    ev("assistant_message",{content:"Merged PR #486."}),
    ev("user_message",{id:"u2",content:"Can we ask them to contact us before starting?"}),
    ev("assistant_message",{content:"Yes, you can add a pre-registration clause."}),
  ]);
  const {container:followUpContainer}=render(()=><Transcript items={afterFollowUp}/>);
  expect(followUpContainer.querySelector('.mission-tasks')).toBeNull();
});

it("allows collapsing and dismissing a completed checklist to reclaim conversation space", () => {
  const items = buildTranscript([
    ev("tool_call", {
      tool_call_id: "done-list",
      name: "todowrite",
      args: {
        todos: [
          { content: "First step", status: "completed", priority: "high" },
          { content: "Second step", status: "completed", priority: "medium" },
        ],
      },
    }),
  ]);
  const { container } = render(() => <Transcript items={items} />);
  expect(container.querySelector(".mission-tasks")).not.toBeNull();
  const toggle = container.querySelector<HTMLButtonElement>(".tasks-heading-toggle")!;
  toggle.click();
  expect(container.querySelector(".mission-tasks.collapsed")).not.toBeNull();
  expect(container.querySelector(".mission-tasks ol")).toBeNull();
  toggle.click();
  expect(container.querySelector(".mission-tasks ol")).not.toBeNull();
  const dismiss = container.querySelector<HTMLButtonElement>(".tasks-dismiss")!;
  expect(dismiss).not.toBeNull();
  dismiss.click();
  expect(container.querySelector(".mission-tasks")).toBeNull();
});

it("renders diff badges, argument badges, and bash output formatting inside tool rows", () => {
  const items = buildTranscript([
    ev("tool_call", {
      tool_call_id: "edit-1",
      name: "edit",
      args: { filePath: "src/App.tsx", oldString: "a\nb", newString: "a\nc\nd" },
    }),
    ev("tool_result", { tool_call_id: "edit-1", name: "edit", result: "Edit applied" }),
    ev("tool_call", {
      tool_call_id: "read-1",
      name: "read",
      args: { filePath: "src/Transcript.tsx", offset: 10, limit: 50 },
    }),
    ev("tool_result", { tool_call_id: "read-1", name: "read", result: "10: line" }),
    ev("tool_call", {
      tool_call_id: "bash-1",
      name: "bash",
      args: { command: "pnpm test" },
    }),
    ev("tool_result", { tool_call_id: "bash-1", name: "bash", result: "All tests passed" }),
  ]);
  const { container } = render(() => <Transcript items={items} />);
  expect(container.querySelector(".st-work-head .st-diff-add")?.textContent).toBe("+2");
  expect(container.querySelector(".st-work-head .st-diff-del")?.textContent).toBe("-1");
  container.querySelector<HTMLButtonElement>(".st-work-head")!.click();
  expect([...container.querySelectorAll(".st-tool-badge")].map(el => el.textContent)).toEqual(["offset=10", "limit=50"]);
  const bashHead = [...container.querySelectorAll<HTMLButtonElement>(".st-tool-head")].find(b => b.textContent?.includes("bash"))!;
  bashHead.click();
  expect(container.querySelector(".st-bash-cmd")?.textContent).toBe("$ pnpm test");
  expect(container.querySelector(".st-tool-bash")?.textContent).toContain("All tests passed");
});

describe('automatic provider recovery',()=>{
 it.each(['[Automatic recovery]','[Automatic resume after a usage limit]'])('collapses %s and keeps the exact prompt available',marker=>{
  const prompt=`${marker} Antigravity transient upstream error stopped your previous turn. Check existing work.`;
  const {container}=render(()=><Transcript items={buildTranscript([ev('user_message',{id:'recovery',content:prompt})])}/>);
  expect(container.querySelector('.user')).toBeNull();
  const disclosure=container.querySelector('details')!;
  expect(disclosure.open).toBe(false);
  expect(disclosure.textContent).toContain('Agent resumed automatically');
  expect(disclosure.textContent).toContain(prompt);
 });
 it('collapses the Resume button prompt instead of repeating it as a user turn',()=>{
  const {container}=render(()=><Transcript items={buildTranscript([ev('user_message',{id:'resume',content:resumePrompt})])}/>);
  expect(container.querySelector('.user')).toBeNull();
  expect(container.querySelector('details')!.textContent).toContain('Resumed after interruption');
 });
 it('keeps a deliberate user Resume request as an ordinary message',()=>{
  const {container}=render(()=><Transcript items={buildTranscript([ev('user_message',{id:'user',content:'Your previous turn was interrupted. Please resume.'})])}/>);
  expect(container.querySelector('.user')).not.toBeNull();
 });
});

it('does not turn uploads quoted in a fork history into thumbnails',()=>{
 const prompt='Continue the work from this conversation in a fresh native session.\n<fork_context>\n'+JSON.stringify({source_mission_id:'m1',source_title:'Yukon',messages:[{role:'user',content:'see [Uploaded: /tmp/old.png]'}]})+'\n</fork_context>';
 const {container}=render(()=><Transcript items={[{kind:'user',key:'u',text:prompt}]}/>);
 expect(container.querySelector('.message-images')).toBeNull();
});

it('mounts only the tail window on initial open when initialBottom is set in a bounded viewport',()=>{
 const origClientHeight=Object.getOwnPropertyDescriptor(document.documentElement,'clientHeight');
 Object.defineProperty(document.documentElement,'clientHeight',{configurable:true,get:()=>600});
 try {
  const events: StreamEvent[]=[];
  for(let i=0;i<60;i++){
   events.push(ev('user_message',{id:`u-${i}`,content:`Question ${i}\n\n`+'detail line\n'.repeat(6)}));
   events.push(ev('text_delta',{content:`Answer ${i}\n\n`+'explanation line\n'.repeat(8)}));
  }
  const items=buildTranscript(events);
  let scrollerEl!:HTMLDivElement;
  const {container}=render(()=>(
   <div
    ref={el=>{
     scrollerEl=el;
     Object.defineProperty(el,'clientHeight',{configurable:true,get:()=>600});
     Object.defineProperty(el,'scrollHeight',{configurable:true,get:()=>18000});
    }}
    class="scroll"
    style="height:600px;overflow:auto"
   >
    <Transcript items={items} initialBottom />
   </div>
  ));
  expect(scrollerEl.scrollTop).toBeGreaterThan(0);
  const mountedTurns=container.querySelectorAll('[data-turn-key]');
  expect(mountedTurns.length).toBeGreaterThan(0);
  expect(mountedTurns.length).toBeLessThan(40);
  expect(container.textContent).toContain('Answer 59');
  expect(container.textContent).not.toContain('Question 0');
 } finally {
  if(origClientHeight) Object.defineProperty(document.documentElement,'clientHeight',origClientHeight);
  else Reflect.deleteProperty(document.documentElement,'clientHeight');
 }
});

it('sets data-turn-gap on the previous last turn immediately when a follow-up appends', () => {
 const initial: StreamItem[] = [
  { kind: 'user', key: 'u1', text: 'First prompt' },
  { kind: 'text', key: 'a1', text: 'First answer', live: false },
  { kind: 'user', key: 'u2', text: 'Second prompt' },
  { kind: 'text', key: 'a2', text: 'Second answer', live: false },
 ];
 const [items, setItems] = createSignal<StreamItem[]>(initial);
 const { container } = render(() => <Transcript items={items()} />);
 const turn = (key: string) => container.querySelector(`[data-turn-key="${key}"]`) as HTMLElement | null;
 const prevLast = turn('u2');
 expect(turn('u1')?.hasAttribute('data-turn-gap')).toBe(true);
 expect(prevLast?.hasAttribute('data-turn-gap')).toBe(false);

 // Appending a freshly sent follow-up must mutate data-turn-gap directly on the
 // existing previous-last turn node (so WebKit invalidates its bottom padding
 // even under `contain: layout style`).
 setItems([...initial, { kind: 'user', key: 'user:opt-1', messageId: 'opt-1', text: 'Tu peux y aller' }]);
 expect(turn('u2')).toBe(prevLast);
 expect(prevLast?.hasAttribute('data-turn-gap')).toBe(true);
 expect(turn('user:opt-1')?.hasAttribute('data-turn-gap')).toBe(false);

 // Removing the trailing turn clears data-turn-gap on the new last turn.
 setItems(initial);
 expect(prevLast?.hasAttribute('data-turn-gap')).toBe(false);
});

it("promotes a streaming answer to its receipt key without replacing the mounted bubble", () => {
  const events = [
    { type: "user_message", sequence: 10, data: { id: "q", content: "Question" } },
    { type: "text_delta", sequence: 11, data: { content: "Saving" } },
  ];
  const initial = buildTranscript(events);
  const [items, setItems] = createSignal(initial);
  const { container } = render(() => <Transcript items={items()} />);
  const mounted = container.querySelector(".st-text");
  expect(mounted).toBeTruthy();
  const receipt = { type: "assistant_message", sequence: 12, storedId: 31, data: { content: "Saved" } };
  setItems(buildTranscript([...events, receipt]));
  expect(container.querySelector(".st-text")).toBe(mounted);
  expect(mounted!.textContent).toContain("Saved");
  expect(initial[1]).toMatchObject({ text: "Saving", live: true });
  setItems(buildTranscript([events[0], receipt]));
  expect(container.querySelector(".st-text")).toBe(mounted);
});
