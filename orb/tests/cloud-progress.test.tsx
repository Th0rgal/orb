import { render, screen, cleanup } from '@solidjs/testing-library';
import { afterEach, expect, it, vi } from 'vitest';
import { CloudConversation } from '../src/CloudAgents';
const fakes = vi.hoisted(() => ({ execution: vi.fn() }));
vi.mock('../src/cloudAgentApi', async original => ({...await original<object>(), cloudAccounts: vi.fn(async () => []), cloudExecution: fakes.execution}));
const composerHook = vi.hoisted(() => ({ send: undefined as undefined | ((text: string) => Promise<boolean> | boolean) }));
vi.mock('../src/composer/Composer', () => ({
  Composer: (props: { onSend?: (text: string) => Promise<boolean> | boolean }) => {
    composerHook.send = props.onSend;
    return null;
  },
  floatingDock: () => {},
}));
vi.mock('../src/api', () => ({api: vi.fn(), getMission: vi.fn(async () => null), openExternalUrl: vi.fn(), connectionVersion: () => 1}));
afterEach(() => { cleanup(); vi.clearAllMocks(); });
const turn = (phase: string, extra = {}) => ({key: 't1', prompt: 'Refais-moi un résumé', phase, artifacts: [], branches: [], model_params: [], ...extra});
const execution = (t: object) => ({mission_id: 'm', revision: 1, selection: {provider: 'cursor_cloud', account: 'cursor-default'}, turns: [t]});

it('shows that a Cursor Cloud turn is starting, then thinking, with elapsed time', async () => {
  fakes.execution.mockResolvedValue(execution(turn('submitting')));
  render(() => <CloudConversation id="m" />);
  // The mission Working row: the step in a status, the elapsed time beside it.
  const status = await screen.findByText('Opening Cursor Cloud…');
  expect(status.getAttribute('role')).toBe('status');
  expect(status.closest('.st-working')?.querySelector('.st-working-time')).toBeTruthy();
});

it('says Writing once a partial answer streams, and stops when the answer is complete', async () => {
  fakes.execution.mockResolvedValue(execution(turn('running', {result: 'Question 1…'})));
  const view = render(() => <CloudConversation id="m" />);
  await screen.findByText('Writing…');
  expect(screen.getByText('Question 1…')).toBeTruthy();
  view.unmount();
  fakes.execution.mockResolvedValue(execution(turn('response_complete', {result: 'Question 1 ?'})));
  render(() => <CloudConversation id="m" />);
  await screen.findByText('Question 1 ?');
  expect(screen.queryByText(/Writing…|Thinking…/)).toBeNull();
});

it('requires an explicit choice for the exact Hermes approval and displays child attempts', async () => {
  const {api}=await import('../src/api');
  vi.mocked(api).mockResolvedValue({missions:[{id:'child',title:'Delegated check',status:'completed'}]});
  fakes.execution.mockResolvedValue({mission_id:'m',revision:1,selection:{provider:'hermes',account:'paloma'},turns:[turn('waiting_user',{
    external_id:'run_one',artifacts:[{kind:'hermes_approval',run_id:'run_one',request:{request_id:'approval_one',command:'Perform requested action',choices:['once','deny']}}]
  })]});
  render(()=><CloudConversation id="m"/>);
  await screen.findByText('Delegated check');
  const approve=await screen.findByRole('button',{name:'Approve once'});
  expect(screen.queryByRole('button',{name:'always'})).toBeNull();
  expect(vi.mocked(api).mock.calls.filter(([,opts])=>opts?.method==='POST')).toHaveLength(0);
  approve.click();
  await vi.waitFor(()=>expect(vi.mocked(api).mock.calls.some(([url,opts])=>url.endsWith('/cloud/approval')&&opts?.body===JSON.stringify({run_id:'run_one',request_id:'approval_one',choice:'once'}))).toBe(true));
});

it('keeps an optimistic "yes" follow-up across historical "yes" turns and unrelated turns until its own turn lands (SM-24)', async () => {
  const { api } = await import('../src/api');
  const { cloudAccounts } = await import('../src/cloudAgentApi');
  vi.mocked(cloudAccounts).mockResolvedValue([
    {
      id: 'paloma',
      provider: 'hermes',
      label: 'Paloma',
      status: 'connected',
      capabilities: { follow_up: true, cancel: true, attachments: false, models: false },
    } as never,
  ]);
  let state = {
    mission_id: 'm',
    revision: 1,
    selection: { provider: 'hermes' as const, account: 'paloma' },
    turns: [turn('response_complete', { key: 'hist-1', prompt: 'yes', result: 'First done' })],
  };
  fakes.execution.mockImplementation(async () => state);
  let sentBody: { client_message_id?: string; content?: string } | undefined;
  let releasePost!: () => void;
  vi.mocked(api).mockImplementation(async (url: string, opts?: RequestInit) => {
    if (url === '/api/control/message') {
      sentBody = JSON.parse(String(opts?.body ?? '{}'));
      await new Promise<void>(resolve => { releasePost = resolve; });
      return { id: sentBody?.client_message_id, mission_id: "m", queued: true, message_accepted: true };
    }
    return { missions: [] };
  });

  render(() => <CloudConversation id="m" />);
  await screen.findByText('First done');
  expect(composerHook.send).toBeTypeOf('function');

  const sendPromise = composerHook.send!('yes');
  await vi.waitFor(() => expect(sentBody?.client_message_id).toBeTruthy());
  // Both the historical 'yes' turn and the optimistic 'yes' bubble are rendered while in-flight.
  expect(screen.getAllByText('yes')).toHaveLength(2);

  // Neither a different prompt nor identical text sent by another client
  // can retire the optimistic bubble.
  state = { ...state, revision: 2, turns: [...state.turns,
    turn('response_complete', { key: 'other-client', prompt: 'unrelated note', result: 'Other done' }),
    turn('response_complete', { key: 'other-yes', prompt: 'yes', result: 'Another yes' })] };
  releasePost();
  await sendPromise;
  await screen.findByText('Other done');
  await screen.findByText('Another yes');
  expect(screen.getAllByText('yes')).toHaveLength(3);

  // The actual echo replaces exactly one optimistic bubble.
  state = { ...state, revision: 4, turns: [...state.turns,
    turn('running', { key: sentBody!.client_message_id, prompt: 'yes', result: 'Working on yes…' })] };
  document.dispatchEvent(new Event('visibilitychange'));
  await screen.findByText('Working on yes…');
  expect(screen.getAllByText('yes')).toHaveLength(3);
});

it('suspends CloudConversation background polling while its keep-alive slot is hidden and reconciles on return', async () => {
  const { createSignal } = await import('solid-js');
  vi.useFakeTimers();
  try {
    let state = execution(turn('running', { result: 'Initial cloud stream' }));
    fakes.execution.mockImplementation(async () => state);
    const [slotActive, setSlotActive] = createSignal(true);

    render(() => <CloudConversation id="m" active={slotActive()} />);
    await vi.waitFor(() => expect(fakes.execution).toHaveBeenCalledTimes(1));

    // Hide the slot -> both the 750ms fast poll and 2.5s poll are torn down immediately.
    setSlotActive(false);
    fakes.execution.mockClear();
    await vi.advanceTimersByTimeAsync(6000);
    expect(fakes.execution).not.toHaveBeenCalled();

    // Reactivate the slot -> immediately refreshes and resumes polling.
    state = execution(turn('response_complete', { result: 'Updated cloud answer' }));
    setSlotActive(true);
    await vi.waitFor(() => expect(fakes.execution).toHaveBeenCalledTimes(1));
  } finally {
    vi.useRealTimers();
  }
});

it("keeps independent retry payloads when two cloud sends fail", async () => {
  const { api } = await import('../src/api');
  const { cloudAccounts } = await import('../src/cloudAgentApi');
  vi.mocked(cloudAccounts).mockResolvedValue([{ id: "cursor-default", provider: "cursor_cloud", label: "Cursor",
    status: "connected", capabilities: { follow_up: true } } as never]);
  fakes.execution.mockResolvedValue(execution(turn("response_complete", { result: "First done" })));
  const bodies: string[] = [];
  vi.mocked(api).mockImplementation(async (url, opts) => {
    if (url !== "/api/control/message") return {};
    bodies.push(String(opts?.body));
    if (bodies.length === 1) return {
      id: JSON.parse(String(opts?.body)).client_message_id, queued: false, message_accepted: "false",
    };
    if (bodies.length === 2) throw new Error("offline");
    return { id: JSON.parse(String(opts?.body)).client_message_id, queued: true };
  });
  render(() => <CloudConversation id="m" />);
  await screen.findByText("First done");
  await Promise.all([composerHook.send!("first"), composerHook.send!("second")]);
  expect(screen.getByText("first")).toBeTruthy();
  expect(screen.getByText("second")).toBeTruthy();
  for (const index of [0, 1]) {
    (await screen.findByText("Retry")).click();
    await vi.waitFor(() => expect(bodies[index + 2]).toBe(bodies[index]));
  }
  expect(bodies).toHaveLength(4);
  expect(screen.getByText("first").compareDocumentPosition(screen.getByText("second")) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
});
