"""Loopback-only deterministic Core contract server for Orb Android device tests."""
import json, threading, time, uuid, argparse, base64
from pathlib import Path
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs, unquote
REQUIRE_AUTH = False
ACCESS_LOG = False
EXPIRE_SESSION = False
LIST_DELAY = 0
HEALTH_DELAY = 0
COUNTS = {}
VALID_TOKEN = "orb-fixture-" + str(uuid.uuid4())
LOCK = threading.Lock()
MISSIONS = {}
RECEIPTS = {}
PROVIDERS = {}
CORDONED = False
# /__fail_missions: the mission list returns 500 until the next /__reset (Inbox error state).
FAIL_MISSIONS = False
INBOX_STATE = {}
QUEUE = []
RECEIVED = []
QUEUE_EVENTS = {}
SCHEDULE = []
PROJECTS = [{"slug": "orb-test", "title": "Orb test", "status": "active"}]
DOC = {"content": "# Project context\n\nA **shared** document.\n", "revision": 1}
PROMPT = "Please test the new interface"
ACCESS=[]
ACCESS_AUDIT=[]

def fixture_pdf():
    """A one-page PDF with real text (PDFKit renders it)."""
    objs=[b'<< /Type /Catalog /Pages 2 0 R >>', b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
          None, b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
    text=b'BT /F1 28 Tf 72 700 Td (Orb fixture report) Tj 0 -40 Td /F1 16 Tf (PDF_FIXTURE_OK page 1) Tj ET'
    objs[3]=b'<< /Length %d >>\nstream\n' % len(text) + text + b'\nendstream'
    out=b'%PDF-1.4\n'; offsets=[]
    for i,o in enumerate(objs,1): offsets.append(len(out)); out+=b'%d 0 obj\n' % i + o + b'\nendobj\n'
    xref=len(out); out+=b'xref\n0 %d\n0000000000 65535 f \n' % (len(objs)+1)
    for off in offsets: out+=b'%010d 00000 n \n' % off
    return out+b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (len(objs)+1, xref)

# shared-files: an agent shared an image, a PDF (also published in metadata.shared_files),
# a Python file, an unknown 3 MB binary (chunked, with progress) and a file since deleted.
SHARED_ROOT='/workspaces/mission-shared'
def shared_workspace():
    return {
        'chart.png': Path(__file__).with_name('fixtures').joinpath('chart.png').read_bytes(),
        'report.pdf': fixture_pdf(),
        'src/analyse.py': b'import csv\n\n# Sum the values column\ndef total(path: str) -> int:\n    with open(path) as f:\n        return sum(int(r["value"]) for r in csv.DictReader(f))\n\nprint("TEXT_FIXTURE_OK", total("data.csv"))\n',
        'data.csv': b'year,value,note\n1999,243,"first, release"\n2026,3767,current\n',
        'dataset.bin': bytes((i*7+3) % 256 for i in range(3*1024*1024+512)),
        'notes/todo.md': b'# Todo\n\n- [x] Share files\n- [ ] Ship\n',
    }
SHARED_FILES = shared_workspace()
SHARED_MESSAGE=('Here are the results.\n\n<image path="./chart.png" alt="Growth chart" />\n\n'
    '<file path="./report.pdf" type="application/pdf">Quarterly report</file>\n\n'
    '<file path="./src/analyse.py" name="analyse.py" />\n\n'
    '<file path="./dataset.bin" name="Raw dataset" />\n\nAll four files are in the workspace.')
SHARED_OLD='Earlier draft:\n\n<file path="./old/gone.csv" name="gone.csv" />'

REPLAY = {}
REPLAY_MISSION = {}
def load_replay(mid, path):
    """Serve a stored-events export (a JSON list of Core `mission_events` rows) as an
    opencode mission that is still running: the long-transcript shape behind crash reports.
    An object {"mission": {...}, "events": [...]} also overrides mission fields (status,
    backend, model_override, title...), e.g. a completed antigravity mission."""
    events=json.loads(Path(path).read_text())
    if isinstance(events, dict):
        REPLAY_MISSION[mid]={k:v for k,v in events.get('mission',{}).items() if v is not None}
        events=events['events']
    for e in events:
        if isinstance(e.get('metadata'), str): e['metadata']=json.loads(e['metadata'] or '{}')
        e['metadata']=e.get('metadata') or {}; e['mission_id']=mid
    history=[dict(role='user' if e['event_type']=='user_message' else 'assistant',content=e['content']) for e in events if e['event_type'] in ('user_message','assistant_message') and e['content']]
    REPLAY[mid]=(events, history)

def synthetic_long_running():
    """The shape of a long opencode mission (042fdafa: ~5k events, 25 MB of tool results):
    13 turns, 2,400 bash/read calls with large results, todowrite task lists, Mermaid,
    a table, and an orchestration call. Synthetic text only."""
    rows=[]; t=time.time()-6*3600
    def add(kind, content, tool=None, call=None):
        rows.append(dict(id=len(rows)+1,mission_id='long-running',sequence=len(rows)+1,event_type=kind,timestamp=iso(t+len(rows)),event_id=f'lr-{len(rows)+1}',tool_call_id=call,tool_name=tool,content=content,metadata={}))
    for turn in range(13):
        add('user_message', f'Turn {turn}: continue the optimisation campaign and re-measure.')
        add('tool_call', json.dumps({'todos':[{'content':f'Pass {i}','status':'completed' if i<2 else 'pending'} for i in range(5)]}), 'todowrite', f'todo-{turn}')
        for i in range(185):
            call=f'c{turn}-{i}'; tool='bash' if i%3 else 'read'
            add('tool_call', json.dumps({'command':f'lake build Fractal.Pass{i}'} if tool=='bash' else {'filePath':f'/w/src/Pass{i}.lean'}), tool, call)
            add('tool_result', ('[%d/%d] Building Fractal.Pass%d\n' % (i, 185, i))*(120 if i%10 else 900), tool, call)
        if turn==12: add('tool_call', json.dumps({'title':'Subagent','backend':'opencode'}), 'sandboxed_start_mission', 'orch-1')
        if turn==12: break  # the last turn is still running: no answer yet
        add('assistant_message', f'Turn {turn} done.\n\n| Pass | Lean | Rust |\n| --- | --- | --- |\n| clang | 1.0 | 1.0 |\n\n```mermaid\ngraph TD; A-->B;\n```')
    history=[dict(role='user' if e['event_type']=='user_message' else 'assistant',content=e['content']) for e in rows if e['event_type'] in ('user_message','assistant_message')]
    REPLAY['long-running']=(rows, history)

def synthetic_finished_antigravity():
    """The shape of mission 1c33522d (finished antigravity mission, gemini model override):
    11 turns, ~420 read/edit/command calls, thinking between them, narration, and long
    Markdown answers up to 25 KB ("Show full response"). Sending there hung the app
    (scroll-position feedback loop). Synthetic text only."""
    mid='finished-antigravity'; rows=[]; t=time.time()-5*3600
    def add(kind, content, tool=None, call=None):
        rows.append(dict(id=len(rows)+1,mission_id=mid,sequence=len(rows)+1,event_type=kind,timestamp=iso(t+len(rows)*10),event_id=f'fa-{len(rows)+1}',tool_call_id=call,tool_name=tool,content=content,metadata={}))
    def answer(turn, size):
        part=(f'\n\n## Step {turn} section\n\n- `src/Module{turn}.lean` updated with **ground truth** checks\n- verification passed (0 sorry, 0 axiom)\n\n'
              'A paragraph explaining the change in detail, with `inline code` and a [link](https://example.com/spec). ' * 6)
        body=f'All steps of turn {turn} are complete.'
        while len(body) < size: body+=part
        return body+'\n\n```sh\nmake check\n```'
    for turn in range(11):
        add('user_message', f'Turn {turn}: continue the plan and implement the next step.')
        for i in range(38):
            call=f'fa{turn}-{i}'; tool=['read_file','edit_file','run_command'][i%3]
            add('thinking', f'**Checking step {i}**\n\nLooking at module {i} before editing.')
            add('tool_call', json.dumps({'Path':f'/w/src/Module{i}.lean'} if tool!='run_command' else {'CommandLine':f'make check STEP={i}'}), tool, call)
            add('tool_result', json.dumps({'name':tool,'output':'ok\n'*(40 if tool=='run_command' else 5),'status':'completed','toolCallId':call}), tool, call)
            if i in (12, 25): add('assistant_message_canonical', f'Step {i} passes; moving to the next file.')
        text=answer(turn, 25000 if turn==10 else (15000 if turn>=8 else 1500))
        add('assistant_message_canonical', text); add('assistant_message', text)
        add('mission_status_changed', 'completed')
    history=[dict(role='user' if e['event_type']=='user_message' else 'assistant',content=e['content']) for e in rows if e['event_type'] in ('user_message','assistant_message')]
    REPLAY[mid]=(rows, history)
    REPLAY_MISSION[mid]=dict(title='Finished antigravity mission',status='completed',backend='antigravity',model_override='gemini-4-argon-medium',track='mission-finished',updated_at='2026-10-08T10:00:00Z')

STREAM_LONG_HEAD='STREAM_LONG_OK: '
def stream_long_answer():
    """An 8 KB Markdown answer (headings, lists, code, a table) streamed as 4-character
    deltas: the cost of re-rendering a growing reply (OrbPerformanceUITests). Synthetic."""
    body=STREAM_LONG_HEAD+'here is the full report.'
    k=0
    while len(body) < 8000:
        body+=(f'\n\n## Section {k}\n\nThe pass rewrote `Module{k}.lean`, kept every **invariant**, and re-ran the suite.\n\n'
               f'- step {k}.1 checked\n- step {k}.2 proved\n\n| Case | Before | After |\n| --- | ---: | ---: |\n| {k} | {k*3} ms | {k} ms |\n\n'
               f'```lean\ntheorem pass{k} : {k} + 0 = {k} := by simp\n```')
        k+=1
    return body+'\n\nSTREAM_LONG_END'

PRESET = 'default'
PROVIDER_USAGE = {}
ROUTING_HEALTH = []
INBOX_DIGESTS = {}
DEMO_NOW_MS = 1797849000000  # 2026-12-21T10:30:00Z
RESET_AT = 0
def _demo_iso(offset_ms=0):
    return iso((DEMO_NOW_MS + offset_ms) / 1000.0)

SHOWCASE_VERITY_ANSWER = """Verified the ERC-20 `transfer` invariant and patched the TypeScript harness to enforce strict post-condition checks.

### Lean 4 Proof (`Verity/Contracts/ERC20.lean`)

```lean
theorem transfer_preserves_total_supply
    (s : LedgerState) (sender recipient : Address) (amount : Nat)
    (h_bal : amount ≤ s.balanceOf sender) :
    (s.transfer sender recipient amount).totalSupply = s.totalSupply := by
  by_cases h_eq : sender = recipient
  · subst h_eq
    simp [LedgerState.transfer, LedgerState.totalSupply]
  · simp [LedgerState.transfer, LedgerState.totalSupply, h_eq,
      Nat.sub_add_cancel h_bal]
```

### TypeScript Harness Diff (`packages/verity-ts/src/erc20.ts`)

```diff
@@ -42,8 +42,11 @@ export function applyTransfer(
   if (amount < 0n) throw new Error("negative_amount");
-  const nextSender = state.balances.get(from) ?? 0n - amount;
+  const prevSender = state.balances.get(from) ?? 0n;
+  if (prevSender < amount) throw new Error("insufficient_balance");
+  const nextSender = prevSender - amount;
   const nextRecipient = (state.balances.get(to) ?? 0n) + amount;
   state.balances.set(from, nextSender);
   state.balances.set(to, nextRecipient);
+  assertTotalSupplyConserved(state);
 }
```

All 4 checks passed, including the nested subagent overflow lemma audit on `ashur`."""

def reset_showcase(include_stress=False):
    global PROJECTS
    PROJECTS = [
        dict(slug='verity', id='verity', title='Verity', name='Verity', objective='Formal verification of EVM & kernel contracts in Lean 4', status='active', color='purple', updated_at=_demo_iso(-60_000), controller_mission_id='demo-verity-001'),
        dict(slug='leanui', id='leanui', title='LeanUI', name='LeanUI', objective='Native Wayland & macOS shell for Orb', status='active', color='blue', updated_at=_demo_iso(-180_000)),
        dict(slug='core', id='core', title='Core', name='Core', objective='Multi-agent control plane, durable job ledger & inference router', status='active', color='green', updated_at=_demo_iso(-300_000)),
        dict(slug='paloma', id='paloma', title='Paloma', name='Paloma', objective='Autonomous research & personal chief-of-staff workflows', status='active', color='amber', updated_at=_demo_iso(-420_000)),
    ]
    PROVIDERS.update({
        'prov-anthropic-opus': dict(id='prov-anthropic-opus', provider_type='anthropic', provider_type_name='Anthropic', name='Claude Opus 5.5', label='Claude Max · Opus 5.5', enabled=True, globally_enabled=True, user_enabled=True, effective_enabled=True, uses_oauth=True, has_oauth=True, account_email='thomas@orb.demo', priority=1, status={'type':'connected'}),
        'prov-openai-astra': dict(id='prov-openai-astra', provider_type='openai', provider_type_name='OpenAI', name='OpenAI GPT-6.3 Astra', label='ChatGPT Pro · GPT-6.3 Astra', enabled=True, globally_enabled=True, user_enabled=True, effective_enabled=True, uses_oauth=True, has_oauth=True, account_email='thomas+codex@orb.demo', priority=2, status={'type':'connected'}),
        'prov-google-neon': dict(id='prov-google-neon', provider_type='google', provider_type_name='Google', name='Gemini 4 Neon', label='Google AI Ultra · Gemini 4 Neon', enabled=True, globally_enabled=True, user_enabled=True, effective_enabled=True, uses_oauth=True, has_oauth=True, account_email='thomas@google.demo', priority=3, status={'type':'connected'}),
        'prov-xai-grok': dict(id='prov-xai-grok', provider_type='xai', provider_type_name='xAI', name='xAI Grok 4.7', label='SuperGrok · Grok 4.7', enabled=True, globally_enabled=True, user_enabled=True, effective_enabled=True, uses_oauth=True, has_oauth=True, account_email='thomas@xai.demo', priority=4, status={'type':'connected'}),
        'prov-spark-gpu': dict(id='prov-spark-gpu', provider_type='custom', provider_type_name='Custom', name='Spark local GPU', label='Spark RTX PRO 6000 · Local vLLM', base_url='https://spark.internal:8000/v1', enabled=True, globally_enabled=True, user_enabled=True, effective_enabled=True, uses_oauth=False, has_api_key=True, priority=5, status={'type':'connected'}),
    })
    PROVIDER_USAGE.clear()
    PROVIDER_USAGE.update({
        'prov-anthropic-opus': dict(provider_type='anthropic', status='connected', account_email='thomas@orb.demo', unified_status='allowed', unified_5h_utilization=34, unified_5h_reset=_demo_iso(3*3_600_000), unified_7d_utilization=19, unified_7d_reset=_demo_iso(4*86_400_000), anthropic_model_windows=[dict(label='Claude Opus 5.5 (5h)', used_percent=34, reset_at=(DEMO_NOW_MS+3*3_600_000)//1000), dict(label='Claude Opus 5.5 (7d)', used_percent=19, reset_at=(DEMO_NOW_MS+4*86_400_000)//1000)]),
        'prov-openai-astra': dict(provider_type='openai', status='connected', account_email='thomas+codex@orb.demo', codex_plan_type='pro', codex_primary_used_percent=42, codex_primary_reset_at=(DEMO_NOW_MS+9_000_000)//1000, codex_primary_window_minutes=300, codex_primary_window_label='5h window', codex_secondary_used_percent=28, codex_secondary_reset_at=(DEMO_NOW_MS+5*86_400_000)//1000, codex_secondary_window_minutes=10080, codex_secondary_window_label='7d window'),
        'prov-google-neon': dict(provider_type='google', status='connected', account_email='thomas@google.demo', antigravity_plan='Google AI Ultra', antigravity_windows=[dict(label='Gemini 4 Neon', used_percent=16, reset_at=(DEMO_NOW_MS+5*3_600_000)//1000), dict(label='Gemini 4 Carbon', used_percent=9, reset_at=(DEMO_NOW_MS+5*3_600_000)//1000)]),
        'prov-xai-grok': dict(provider_type='xai', status='connected', account_email='thomas@xai.demo', xai_plan='SuperGrok', xai_credit_label='SuperGrok quota', xai_credit_used_percent=23, xai_credit_remaining_percent=77, xai_credit_reset=(DEMO_NOW_MS+18*3_600_000)//1000, xai_credit_window_seconds=86400),
        'prov-spark-gpu': dict(provider_type='custom', status='connected', usage_note='Spark local GPU · 96 GB VRAM · 41% KV cache', requests_limit=120, requests_remaining=104, requests_reset=_demo_iso(60_000), tokens_limit=2_000_000, tokens_remaining=1_780_000, tokens_reset=_demo_iso(60_000)),
    })
    ROUTING_HEALTH.clear()
    ROUTING_HEALTH.extend([
        dict(account_id='prov-anthropic-opus', provider_id='anthropic', is_healthy=True, total_requests=412, total_successes=410, total_rate_limits=1, total_errors=1, avg_latency_ms=820, account_state='available'),
        dict(account_id='prov-openai-astra', provider_id='openai', is_healthy=True, total_requests=295, total_successes=294, total_rate_limits=0, total_errors=1, avg_latency_ms=690, account_state='available'),
        dict(account_id='prov-google-neon', provider_id='google', is_healthy=True, total_requests=518, total_successes=518, total_rate_limits=0, total_errors=0, avg_latency_ms=510, account_state='available'),
        dict(account_id='prov-xai-grok', provider_id='xai', is_healthy=True, total_requests=134, total_successes=134, total_rate_limits=0, total_errors=0, avg_latency_ms=610, account_state='available'),
        dict(account_id='prov-spark-gpu', provider_id='custom', provider_type='custom', is_healthy=True, total_requests=890, total_successes=890, total_rate_limits=0, total_errors=0, avg_latency_ms=190, account_state='available'),
    ])
    MISSIONS['demo-verity-001'] = dict(id='demo-verity-001', title='Verify ERC-20 transfer invariants', status='awaiting_user', project='verity', backend='claudecode', model_override='claude-opus-5-5', remote_node_id='ashur', working_directory='/workspace/verity', tags=[], folder='', placement_revision=0, state_revision=12, created_at=_demo_iso(-600_000), updated_at=_demo_iso(-20_000), last_output_at=_demo_iso(-20_000), history=[dict(role='user', content='Prove that ERC-20 transfer preserves totalSupply in Lean 4 and fix the TypeScript reference check.'), dict(role='assistant', content=SHOWCASE_VERITY_ANSWER)])
    MISSIONS['demo-verity-001-sub'] = dict(id='demo-verity-001-sub', parent_mission_id='demo-verity-001', title='Audit overflow guard lemma', status='completed', project='verity', backend='codex', model_override='gpt-6.3-astra', remote_node_id='ashur', working_directory='/workspace/verity', tags=[], folder='', placement_revision=0, state_revision=4, created_at=_demo_iso(-540_000), updated_at=_demo_iso(-510_000), last_output_at=_demo_iso(-510_000), history=[dict(role='user', content='Check whether sender == recipient causes double-credit in LedgerState.transfer.'), dict(role='assistant', content='Confirmed: self-transfer short-circuits cleanly and preserves totalSupply without overflow.')])
    MISSIONS['demo-leanui-001'] = dict(id='demo-leanui-001', title='HiDPI fractional zoom scroll sync', status='awaiting_user', project='leanui', backend='claudecode', model_override='claude-opus-5-5', remote_node_id='spark', working_directory='/workspace/leanui', tags=[], folder='', placement_revision=0, state_revision=6, created_at=_demo_iso(-1_200_000), updated_at=_demo_iso(-180_000), last_output_at=_demo_iso(-180_000), history=[dict(role='user', content='Verify scrollTop alignment under 1.6x Wayland scale factor.'), dict(role='assistant', content='Subpixel remainder accumulator keeps paint layer and hit-testing aligned across 1.25x, 1.5x, and 1.6x.')])
    MISSIONS['demo-core-approval'] = dict(id='demo-core-approval', title='Deploy inference router canary to babylon', status='waiting_for_input', project='core', backend='opencode', model_override='google-ai-ultra/gemini-4-neon', remote_node_id='babylon', working_directory='/workspace/core', tags=[], folder='', placement_revision=0, state_revision=5, created_at=_demo_iso(-900_000), updated_at=_demo_iso(-45_000), last_output_at=_demo_iso(-45_000), history=[dict(role='user', content='Prepare canary rollout of model-routing v2 on babylon and ask before promoting.')])
    MISSIONS['demo-paloma-001'] = dict(id='demo-paloma-001', title='Weekly fleet & quota digest', status='completed', project='paloma', backend='pi', model_override='google-ai-ultra/gemini-4-neon', working_directory='/workspace/paloma', tags=[], folder='', placement_revision=0, state_revision=3, created_at=_demo_iso(-1_800_000), updated_at=_demo_iso(-360_000), last_output_at=_demo_iso(-360_000), history=[dict(role='user', content='Summarize quota utilization across Claude, Codex, Gemini, Grok, and Spark.'), dict(role='assistant', content='All 5 providers are healthy. Spark local GPU handled 39% of total tokens with 190ms median latency.')])
    QUEUE_EVENTS['demo-verity-001'] = [
        dict(id=1001, mission_id='demo-verity-001', sequence=1, event_type='user_message', timestamp=_demo_iso(-60_000), event_id='ev-verity-u1', content='Prove that ERC-20 transfer preserves totalSupply in Lean 4 and fix the TypeScript reference check.', metadata={}),
        dict(id=1002, mission_id='demo-verity-001', sequence=2, event_type='tool_call', timestamp=_demo_iso(-58_200), tool_call_id='tc-verity-1', tool_name='read_file', content=json.dumps({'path':'Verity/Contracts/ERC20.lean','start_line':1,'end_line':120}), metadata={}),
        dict(id=1003, mission_id='demo-verity-001', sequence=3, event_type='tool_result', timestamp=_demo_iso(-56_400), tool_call_id='tc-verity-1', tool_name='read_file', content=json.dumps({'lines':118,'status':'ok'}), metadata={}),
        dict(id=1004, mission_id='demo-verity-001', sequence=4, event_type='tool_call', timestamp=_demo_iso(-56_200), tool_call_id='tc-verity-2', tool_name='grep_search', content=json.dumps({'query':'applyTransfer','path':'packages/verity-ts/src'}), metadata={}),
        dict(id=1005, mission_id='demo-verity-001', sequence=5, event_type='tool_result', timestamp=_demo_iso(-54_800), tool_call_id='tc-verity-2', tool_name='grep_search', content=json.dumps({'matches':['packages/verity-ts/src/erc20.ts:42']}), metadata={}),
        dict(id=1006, mission_id='demo-verity-001', sequence=6, event_type='tool_call', timestamp=_demo_iso(-54_500), tool_call_id='tc-verity-3', tool_name='invoke_subagent', content=json.dumps({'role':'Overflow Auditor','child_mission_id':'demo-verity-001-sub','prompt':'Audit self-transfer overflow guard lemma in LedgerState.transfer'}), metadata={}),
        dict(id=1007, mission_id='demo-verity-001', sequence=7, event_type='tool_result', timestamp=_demo_iso(-52_100), tool_call_id='tc-verity-3', tool_name='invoke_subagent', content=json.dumps({'mission_id':'demo-verity-001-sub','status':'completed','summary':'Self-transfer short-circuit verified; no double-credit possible.'}), metadata={}),
        dict(id=1008, mission_id='demo-verity-001', sequence=8, event_type='tool_call', timestamp=_demo_iso(-52_000), tool_call_id='tc-verity-4', tool_name='run_command', content=json.dumps({'command':'lake build Verity.Contracts.ERC20 && pnpm test'}), metadata={}),
        dict(id=1009, mission_id='demo-verity-001', sequence=9, event_type='tool_result', timestamp=_demo_iso(-50_000), tool_call_id='tc-verity-4', tool_name='run_command', content=json.dumps({'exit_code':0,'output':'Build completed successfully (0 warnings). 24 tests passed.'}), metadata={}),
        dict(id=1010, mission_id='demo-verity-001', sequence=10, event_type='assistant_message', timestamp=_demo_iso(-50_000), event_id='ev-verity-a1', content=SHOWCASE_VERITY_ANSWER, metadata={'success':True,'duration_ms':8200}),
    ]
    QUEUE_EVENTS['demo-core-approval'] = [
        dict(id=2001, mission_id='demo-core-approval', sequence=1, event_type='user_message', timestamp=_demo_iso(-120_000), event_id='ev-core-u1', content='Prepare canary rollout of model-routing v2 on babylon and ask before promoting.', metadata={}),
        dict(id=2002, mission_id='demo-core-approval', sequence=2, event_type='tool_call', timestamp=_demo_iso(-45_000), tool_call_id='tc-approval-babylon-1', tool_name='request_user_decision', content=json.dumps({'question':'Promote model-routing v2 canary on babylon to 100% traffic?','options':[{'label':'Approve rollout','action':'accept'},{'label':'Hold canary','action':'reject'}],'detail':'Canary error rate: 0.00% over 1,420 requests (p95 latency -18%).'}), metadata={}),
    ]
    QUEUE_EVENTS['demo-verity-001-sub'] = [
        dict(id=3001, mission_id='demo-verity-001-sub', sequence=1, event_type='user_message', timestamp=_demo_iso(-540_000), content='Check whether sender == recipient causes double-credit in LedgerState.transfer.', metadata={}),
        dict(id=3002, mission_id='demo-verity-001-sub', sequence=2, event_type='assistant_message', timestamp=_demo_iso(-510_000), content='Confirmed: self-transfer short-circuits cleanly and preserves totalSupply without overflow.', metadata={'success':True}),
    ]
    QUEUE_EVENTS['demo-leanui-001'] = [
        dict(id=4001, mission_id='demo-leanui-001', sequence=1, event_type='user_message', timestamp=_demo_iso(-240_000), content='Verify scrollTop alignment under 1.6x Wayland scale factor.', metadata={}),
        dict(id=4002, mission_id='demo-leanui-001', sequence=2, event_type='assistant_message', timestamp=_demo_iso(-180_000), content='Subpixel remainder accumulator keeps paint layer and hit-testing aligned across 1.25x, 1.5x, and 1.6x.', metadata={'success':True}),
    ]
    QUEUE_EVENTS['demo-paloma-001'] = [
        dict(id=5001, mission_id='demo-paloma-001', sequence=1, event_type='user_message', timestamp=_demo_iso(-420_000), content='Summarize quota utilization across Claude, Codex, Gemini, Grok, and Spark.', metadata={}),
        dict(id=5002, mission_id='demo-paloma-001', sequence=2, event_type='assistant_message', timestamp=_demo_iso(-360_000), content='All 5 providers are healthy. Spark local GPU handled 39% of total tokens with 190ms median latency.', metadata={'success':True}),
    ]
    QUEUE.append(dict(id='q-verity-followup-1', mission_id='demo-verity-001', content='Also check mint/burn totalSupply conservation and add a regression test.', inflight=False, revision=1, deliver_at=float('inf')))
    if include_stress:
        events = []
        seq = 1; eid = 10_000
        for turn in range(1, 41):
            off = -(45 - turn) * 30_000
            events.append(dict(id=eid, mission_id='demo-stress-scroll', sequence=seq, event_type='user_message', timestamp=_demo_iso(off), event_id=f'ev-stress-u-{turn}', content=f'Scroll-lock stress turn #{turn}: verify transcript viewport stays anchored when reading older output.', metadata={}))
            eid += 1; seq += 1
            events.append(dict(id=eid, mission_id='demo-stress-scroll', sequence=seq, event_type='assistant_message', timestamp=_demo_iso(off+4_000), event_id=f'ev-stress-a-{turn}', content=f'Turn #{turn} result: verified invariant batch {turn}/40.\n\n```ts\nexport const checkpoint_{turn} = {{ turn: {turn}, ok: true, latencyMs: {120+(turn%7)*11} }};\n```', metadata={'success':True}))
            eid += 1; seq += 1
        events.append(dict(id=eid, mission_id='demo-stress-scroll', sequence=seq, event_type='error', timestamp=_demo_iso(-15_000), event_id='ev-stress-err-1', content='Upstream rate limit exceeded (429) on provider prov-openai-astra — retrying with fallback chain.', metadata={}))
        eid += 1; seq += 1
        events.append(dict(id=eid, mission_id='demo-stress-scroll', sequence=seq, event_type='error', timestamp=_demo_iso(-14_500), event_id='ev-stress-err-2', content='Upstream rate limit exceeded (429) on provider prov-openai-astra — retrying with fallback chain.', metadata={}))
        MISSIONS['demo-stress-scroll'] = dict(id='demo-stress-scroll', title='Stress: Scroll-lock, Error Dedup & Queued Image', status='running', project='verity', backend='claudecode', model_override='claude-opus-5-5', remote_node_id='spark', working_directory='/workspace/verity', tags=[], folder='', placement_revision=0, state_revision=48, created_at=_demo_iso(-1_800_000), updated_at=_demo_iso(-2_000), last_output_at=_demo_iso(-2_000), history=[dict(role='user', content='Run 40-turn scroll-lock & error-dedup stress harness.'), dict(role='assistant', content='Streaming rapid deltas while verifying queued image attachment edit.')])
        QUEUE_EVENTS['demo-stress-scroll'] = events
        QUEUE.append(dict(id='q-stress-img-1', mission_id='demo-stress-scroll', content='Inspect the attached screenshot diff and verify pixel bounds.\n\n![stress-capture.png](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==)', inflight=False, revision=1, deliver_at=float('inf')))
    INBOX_STATE['preferences'] = dict(inboxEnabled=True, aiSummary=True, includeAutonomous=True, model='builtin/smart')
    INBOX_STATE['_versions'] = dict(preferences=1)
    INBOX_DIGESTS.clear()
    INBOX_DIGESTS['demo-core-approval'] = dict(schemaVersion=7, context='Canary ready for promotion on babylon', contextDetails='model-routing v2 ran 1,420 requests with 0% errors and -18% p95 latency.', outcome='Awaiting approval to promote model-routing v2 canary to 100% traffic on babylon.', unresolved='Canary promotion approval required.', decision='Approve rollout or hold canary.', suggestions=['Approve rollout', 'Hold canary'], sources=[dict(quote='Promote model-routing v2 canary on babylon to 100% traffic?', eventSequence=2)], model='builtin/smart', sourceRevision='demo-showcase-v7', sourceUpdatedAt=_demo_iso(-45_000), generatedAt=_demo_iso(-40_000))
    INBOX_DIGESTS['demo-verity-001'] = dict(schemaVersion=7, context='ERC-20 transfer proof & TS diff ready', contextDetails='Lean 4 invariant proved and TypeScript harness patched; 1 queued follow-up waiting.', outcome='All 4 checks passed including the self-transfer overflow lemma audit.', unresolved='1 queued follow-up waiting for mint/burn conservation check.', decision='Review proof & diff or run the queued follow-up.', suggestions=['Also check mint/burn totalSupply conservation and add a regression test.'], sources=[dict(quote='All 4 checks passed, including the nested subagent overflow lemma audit on ashur.', eventSequence=10)], model='builtin/smart', sourceRevision='demo-showcase-v7', sourceUpdatedAt=_demo_iso(-20_000), generatedAt=_demo_iso(-18_000))
    ACCESS.append(dict(id='demo-acc-1', requester_mission_id='demo-paloma-001', requester_title='Weekly fleet & quota digest', target_mission_id='demo-verity-001', target_title='Verify ERC-20 transfer invariants', scope='read', reason='Include ERC-20 verification status in the weekly digest.', ttl_hours=24, state='pending', created_at=_demo_iso(-120_000)))

def reset():
    global CORDONED, HEALTH_DELAY, FAIL_MISSIONS, RESET_AT
    RESET_AT = time.time()
    FAIL_MISSIONS = False
    CORDONED = False; HEALTH_DELAY = 0
    QUEUE.clear(); RECEIVED.clear(); QUEUE_EVENTS.clear(); SCHEDULE.clear(); MISSIONS.clear(); RECEIPTS.clear(); COUNTS.clear(); PROVIDERS.clear(); INBOX_STATE.clear()
    ACCESS.clear()
    if PRESET in ('showcase', 'stress'):
        reset_showcase(include_stress=(PRESET == 'stress'))
        return
    ACCESS.append(dict(id='acc-1', requester_mission_id='7c1d2e3f-0000-4000-8000-000000000001', requester_title='Benchmark report', target_mission_id='9a8b7c6d-0000-4000-8000-000000000002', target_title='Lean eval run #42', scope='read', reason='Compare its pass rate with mine before writing the report.', ttl_hours=24, state='pending', created_at=iso(time.time()-60)))
    ACCESS.append(dict(id='acc-2', requester_mission_id='7c1d2e3f-0000-4000-8000-000000000005', requester_title='Supervisor', target_mission_id='9a8b7c6d-0000-4000-8000-000000000006', target_title='DGX Spark setup', scope='read', reason='Check progress', ttl_hours=24, state='approved', created_at=iso(time.time()-7200), decided_at=iso(time.time()-3600), expires_at=iso(time.time()+23*3600)))
    PROVIDERS['fixture-provider'] = dict(id='fixture-provider', name='Fixture provider', provider_type='openai', uses_oauth=False, enabled=True, status={'type':'connected'})
    for mid, title, folder, tags, pkind in [('existing', 'Improve image previews', 'Design/Images', [], None), ('local-only','Local Mac session', '', ['placement:client'], 'client')]:
        MISSIONS[mid] = dict(id=mid,title=title,status='awaiting_user',project='orb-test',folder=folder,placement_revision=1 if folder else 0,backend='claudecode',tags=tags,**({'placement_kind': pkind} if pkind else {}),model_override='test-model',history=[dict(role='user',content=PROMPT),dict(role='assistant',content='# Ready\n\n- [x] Review complete\n\n| Feature | Status |\n| --- | --- |\n| Images | Ready |\n\n```swift\nlet orb = true\n```')])
    MISSIONS['long-chat']=dict(id='long-chat',title='Long conversation',status='awaiting_user',project='orb-test',backend='codex',tags=[],model_override='test-model',history=[dict(role='user',content=f'Message {i:03d} — conversation history') for i in range(1,81)])
    # Long, rich transcript for scroll/keyboard tests: wide code, wide tables, long URLs.
    long_rich=[]
    for i in range(1,31):
        long_rich.append(dict(role='user',content=f'Question {i:02d}: explain step {i}'))
        long_rich.append(dict(role='assistant',content=f'## Step {i}\n\nAnswer {i:02d} with a very long URL https://example.com/{"a"*120} and inline `code_{i}`.\n\n```swift\nlet veryLongLineNumber{i} = "{"x"*160}"\n```\n\n| Column A | Column B | Column C | Column D | Column E | Column F |\n| --- | --- | --- | --- | --- | --- |\n| a{i} | b{i} | c{i} | d{i} | e{i} | f{i} |'))
    long_rich.append(dict(role='assistant',content='LONG_RICH_LAST answer at the bottom.'))
    MISSIONS['long-rich']=dict(id='long-rich',title='Long rich conversation',status='awaiting_user',project='orb-test',backend='opencode',tags=[],model_override='test-model',history=long_rich)
    rich=Path(__file__).with_name('fixtures').joinpath('cloud-rich.md').read_text()
    MISSIONS['rich-cloud']=dict(id='rich-cloud',title='Cloud rich response',status='awaiting_user',project='orb-test',backend='cloud_grok_bot',tags=[],cloud_execution={'selection':{'provider':'grok_bot','account':'grok_bot-test','model':'test-cloud-model'},'turns':[{'key':'rich-turn','prompt':'Montre le calcul, un tableau et les fichiers.','phase':'response_complete','result':rich,'artifacts':[{'path':'/mnt/data/chart.png'},{'path':'/mnt/data/result.csv'}]}]})
    MISSIONS['rich-growth']=dict(id='rich-growth',title='Growing rich response',status='active',project='orb-test',backend='cloud_grok_bot',tags=[],cloud_execution={'selection':{'provider':'grok_bot','account':'grok_bot-test'},'turns':[{'key':'growth-turn','prompt':'Write a long response.','phase':'running','result':'Starting the response…','artifacts':[]}]})
    MISSIONS['reconnect']=dict(id='reconnect',title='Reconnect Grok',status='blocked',project='orb-test',backend='cloud_grok_bot',tags=[],cloud_execution={'selection':{'provider':'grok_bot','account':'grok_bot-test'},'turns':[{'key':'blocked-turn','prompt':'Continue the analysis.','phase':'reconnect_required','detail':'Reconnect your Grok account in Orb on your Mac.','result':'','artifacts':[]}]})
    for mission in MISSIONS.values():
        mission.setdefault('folder', '')
        mission.setdefault('placement_revision', 0)
        mission.update(created_at='2026-10-09T10:00:00Z', updated_at='2026-10-09T10:01:00Z')
    # A coding agent mid-turn: an earlier finished turn, then the current one with a
    # task list in harness vocabulary, edits, a running command and a linked PR.
    for mid, title, status in [('agent-work', 'Fix the Android build', 'active'), ('agent-done', 'Ship the Android fix', 'completed')]:
        MISSIONS[mid]=dict(id=mid,title=title,status=status,project='orb-test',backend='claudecode',tags=[],model_override='test-model',github_pr='Th0rgal/orb#1132',history=[dict(role='user',content='Set up CI for the app'),dict(role='assistant',content='CI is set up.'),dict(role='user',content='Now fix the build')]+([dict(role='assistant',content='The build is fixed and the PR is open.')] if status=='completed' else []),created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:01:00Z')
    # A running turn: a follow-up sent now is queued, then Core delivers it.
    MISSIONS['queue-run']=dict(id='queue-run',title='Queue while running',status='running',project='orb-test',backend='claudecode',tags=[],model_override='test-model',history=[dict(role='user',content='first message')],created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:05:00Z')
    QUEUE_EVENTS['queue-run']=[]
    # Real events of mission 3a510e9b: an OpenCode mission spawned a boat machine and ran a subagent on it.
    MISSIONS['boat-parent']=dict(id='boat-parent',title='Boat check: matrix on a managed machine',status='completed',project='orb-test',backend='opencode',tags=[],model_override='builtin/smart',history=[dict(role='user',content='Spawn a VM with enough RAM, run the matrix job in a subagent on it, then destroy the VM.'),dict(role='assistant',content='Diagonal sum 24953.1478, peak RSS 9.35 GiB on xlarge mm4b8tgs9y; the machine is destroyed ($0.0106).')],created_at='2026-10-22T01:01:56Z',updated_at='2026-10-22T04:47:20Z')
    qadd('queue-run','user_message','first message','first-id')
    # Idle, its last turn started ~36 min ago; a send takes 2.5 s to be acknowledged.
    MISSIONS['idle-send']=dict(id='idle-send',title='Idle send',status='awaiting_user',project='orb-test',backend='claudecode',tags=[],model_override='test-model',history=[dict(role='user',content='old turn'),dict(role='assistant',content='old reply')],created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:06:00Z')
    QUEUE_EVENTS['idle-send']=[]
    qadd('idle-send','user_message','old turn','old-id',at=time.time()-2150); qadd('idle-send','assistant_message','old reply',at=time.time()-2140)
    # A permission request already answered, then one still waiting: exactly one card shows.
    MISSIONS['ask-question']=dict(id='ask-question',title='Needs approval',status='awaiting_user',project='orb-test',backend='claudecode',tags=[],model_override='test-model',history=[dict(role='user',content='Run the tests')],created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:02:00Z')
    QUEUE_EVENTS['ask-question']=[]
    qadd('ask-question','user_message','Run the tests','ask-u1',at=time.time()-120)
    qadd('ask-question','tool_call','{"method":"permission","params":{"input":{"description":"OLD_REQUEST lint","command":"swift lint"}}}',at=time.time()-110,tool_call_id='q-old',tool_name='ui_native_request')
    qadd('ask-question','tool_result','{"action":"accept"}',at=time.time()-100,tool_call_id='q-old',tool_name='ui_native_request')
    qadd('ask-question','tool_call','{"method":"permission","params":{"input":{"description":"OPEN_REQUEST run the suite","command":"swift test"}}}',at=time.time()-90,tool_call_id='q-open',tool_name='ui_native_request')
    # /btw: a conversation with two side threads, one answered (narration, an
    # opencode compaction block, Markdown answer) and one live that answers ~8 s
    # after a reset. Side questions sent to a thread stream, then complete.
    MISSIONS['btw-chat']=dict(id='btw-chat',title='Side questions',status='awaiting_user',project='orb-test',backend='claudecode',tags=[],model_override='test-model',history=[dict(role='user',content='Build the app'),dict(role='assistant',content='The app is built.')],created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:01:00Z')

    # Files shared by an agent (chips, Files tab, previews, download progress, missing file).
    MISSIONS['shared-files']=dict(id='shared-files',title='Shared files',status='awaiting_user',project='orb-test',backend='claudecode',tags=[],model_override='test-model',workspace_id='ws-fixture',history=[dict(role='user',content='Make the report'),dict(role='assistant',content=SHARED_OLD),dict(role='user',content='Now the final files'),dict(role='assistant',content=SHARED_MESSAGE)],created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:03:00Z')
    QUEUE_EVENTS['shared-files']=[]
    qadd('shared-files','user_message','Make the report',at=time.time()-600); qadd('shared-files','assistant_message',SHARED_OLD,at=time.time()-590)
    qadd('shared-files','user_message','Now the final files',at=time.time()-120); qadd('shared-files','assistant_message',SHARED_MESSAGE,at=time.time()-110)
    QUEUE_EVENTS['shared-files'][-1]['metadata']={'shared_files':[{'name':'report.pdf','content_type':'application/pdf','kind':'other','size_bytes':len(SHARED_FILES['report.pdf']),'url':'/api/fs/download?path=%2Fworkspaces%2Fmission-shared%2Freport.pdf&mission_id=shared-files'}]}
    now=time.time()
    side('btw-done','completed',now-3600)
    qadd('btw-done','user_message','<main_conversation_update>ctx</main_conversation_update>\n\nCurrent request:\nSummarise the build',at=now-3600)
    qadd('btw-done','assistant_message_canonical','Reading the logs…',at=now-3590)
    qadd('btw-done','assistant_message_canonical','Checking the tests.',at=now-3580)
    qadd('btw-done','assistant_message',BTW_COMPACTION+'\n\n**BTW_DONE_OK** the build is green.\n\n- `swift build` passed\n- 12 tests ran\n\n```sh\nswift test\n```',at=now-3570)
    side('btw-live','running',now-60)
    qadd('btw-live','user_message','Current request:\nWhat is running now?',at=now-60)
    later('btw-live',4,'assistant_message_canonical','Looking at the running job…')
    later('btw-live',45,'assistant_message','LIVE_ANSWER_OK: the **build** is running.',status='completed')
    # Long running opencode transcripts (synthetic, plus any --replay export), listed last.
    for mid,(events,history) in REPLAY.items():
        MISSIONS[mid]=dict(id=mid,title='Long running transcript' if mid=='long-running' else 'Replayed long transcript',status='active',project='orb-test',backend='opencode',tags=[],model_override='test-model',history=list(history),created_at='2026-10-09T10:00:00Z',updated_at='2026-10-09T10:01:00Z')
        MISSIONS[mid].update(REPLAY_MISSION.get(mid,{}), project='orb-test')
        QUEUE_EVENTS[mid]=[dict(e) for e in events]

BTW_COMPACTION='## Objective\nAnswer the side question.\n\n## Progress\n- read the logs\n\nContinue if you have next steps, or stop and ask for clarification if you are unsure how to proceed.'

def side(mid, status, created):
    MISSIONS[mid]=dict(id=mid,title='Side question',status=status,project='orb-test',backend='opencode',tags=['btw-parent:btw-chat'],history=[],created_at=iso(created),updated_at=iso(created),last_activity_at=iso(time.time() if status=='running' else created+30))
    QUEUE_EVENTS[mid]=[]

def later(mid, delay, kind, content, status=None):
    SCHEDULE.append(dict(at=time.time()+delay,mid=mid,kind=kind,content=content,status=status))

def run_schedule():
    for item in sorted(list(SCHEDULE), key=lambda i: i['at']):
        if time.time() < item['at']: continue
        SCHEDULE.remove(item); m=MISSIONS.get(item['mid'])
        if not m: continue
        qadd(item['mid'],item['kind'],item['content'])
        if item['kind']=='assistant_message': m['history'].append({'role':'assistant','content':item['content']})
        if item['status']: m['status']=item['status']
        m['updated_at']=m['last_activity_at']=iso(time.time())

def qadd(mid, kind, content, event_id=None, at=None, tool_call_id=None, tool_name=None):
    rows=QUEUE_EVENTS[mid]; n=len(rows)+1
    rows.append(dict(id=n,mission_id=mid,sequence=n,event_type=kind,timestamp=iso(at or time.time()),event_id=event_id or f'{mid}-{n}',tool_call_id=tool_call_id,tool_name=tool_name,content=content,metadata={}))

def deliver_queue():
    """queue-run: the current turn ends; Core delivers the queued message, the agent answers, the mission completes."""
    for item in list(QUEUE):
        if time.time() < item['deliver_at']: continue
        QUEUE.remove(item); m=MISSIONS[item['mission_id']]
        if m['id'] in REPLAY:
            m['history'].append({'role':'user','content':item['content']}); qadd(m['id'],'user_message',item['content'],item['id'])
            later(m['id'],3,'assistant_message','REPLAY_REPLY_OK: still building.'); continue
        m['history'] += [{'role':'assistant','content':'first reply'},{'role':'user','content':item['content']},{'role':'assistant','content':'QUEUED_REPLY_OK'}]
        qadd(m['id'],'assistant_message','first reply'); qadd(m['id'],'user_message',item['content'],item['id']); qadd(m['id'],'assistant_message','QUEUED_REPLY_OK')
        m['status']='completed'

def idle_turn(content, key):
    m=MISSIONS['idle-send']
    def step(delay, fn): time.sleep(delay); fn()
    def start():
        with LOCK: m['status']='running'; m['history'].append({'role':'user','content':content}); qadd('idle-send','user_message',content,key)
    def finish():
        with LOCK:
            m['history'].append({'role':'assistant','content':'ok'}); qadd('idle-send','assistant_message','ok')
            queued=[q for q in QUEUE if q['mission_id']=='idle-send']
            if not queued: m['status']='completed'; m['turn']=False; return
            for q in queued:
                QUEUE.remove(q); m['history'] += [{'role':'user','content':q['content']},{'role':'assistant','content':'QUEUED_REPLY_OK'}]
                qadd('idle-send','user_message',q['content'],q['id']); qadd('idle-send','assistant_message','QUEUED_REPLY_OK')
            m['status']='completed'; m['turn']=False
    step(3, start); step(2, finish)

def iso(t): return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(t))
def boat_events():
    return json.loads(Path(__file__).with_name('fixtures').joinpath('boat-subagent-3a510e9b-events.json').read_text())
def agent_events(mid):
    """Events of the agent-work/agent-done fixtures; the current turn started 95 s ago."""
    started=time.time()-95; rows=[]
    def add(kind, content, tool=None, call=None, at=None):
        rows.append(dict(id=len(rows)+1, mission_id=mid, sequence=len(rows)+1, event_type=kind, timestamp=iso(at or started), event_id=f'{mid}-{len(rows)+1}', tool_call_id=call, tool_name=tool, content=content, metadata={}))
    old=started-3600
    add('user_message','Set up CI for the app',at=old)
    add('tool_call',json.dumps({'todos':[{'content':'Write the workflow','status':'pending'},{'content':'Run it','status':'pending'}]}),'TodoWrite','t0',old)
    add('tool_call',json.dumps({'file_path':'/repo/.github/workflows/ci.yml','old_string':'','new_string':'name: CI\non: push'}),'Edit','e0',old)
    add('tool_result','ok','Edit','e0',old)
    add('assistant_message','CI is set up.',at=old)
    add('user_message','Now fix the build')
    add('tool_call',json.dumps({'file_path':'/repo/app/App.kt'}),'Read','r1')
    add('tool_result','struct App {}','Read','r1')
    add('tool_call',json.dumps({'plan':[{'step':'Reproduce the failure','status':'done'},{'step':'Fix the type-check timeout','status':'in-progress'},{'step':'Wait for CI','status':'blocked'},{'step':'Old approach','status':'canceled'}]}),'update_plan','p1')
    add('tool_call',json.dumps({'file_path':'/repo/app/App.kt','old_string':'let a = 1','new_string':'let a = 1\nlet b = 2\nlet c = 3'}),'Edit','e1')
    add('tool_result','ok','Edit','e1')
    add('tool_call',json.dumps({'file_path':'/repo/app/View.kt','content':'import android.view.View\n'}),'Write','w1')
    add('tool_result','ok','Write','w1')
    add('tool_call',json.dumps({'command':'./gradlew assembleDebug'}),'Bash','b1')
    if mid=='agent-work':
        rows.append(dict(id=len(rows)+1, mission_id=mid, sequence=len(rows)+1, event_type='text_delta', timestamp=iso(started), event_id='text_delta_latest', tool_call_id=None, tool_name=None, content='Checking App.kt first, then running Gradle to verify the fix.', metadata={}))
    if mid=='agent-done':
        add('tool_result','BUILD SUCCEEDED','Bash','b1'); add('assistant_message','The build is fixed and the PR is open.')
    return rows

def resources_overview_fixture(rng='6h'):
    now_ms = int(time.time() * 1000)
    buckets = 24
    bucket_s = 900
    ts = [now_ms - (buckets - 1 - i) * bucket_s * 1000 for i in range(buckets)]
    inf_s1 = [0.62 + 0.28 * ((i * 5 % 11) / 10.0) for i in range(buckets)]
    inf_s2 = [0.44 + 0.21 * (((i + 3) * 7 % 9) / 8.0) for i in range(buckets)]
    inf_s3 = [0.25 + 0.14 * (((i + 6) * 3 % 7) / 6.0) for i in range(buckets)]
    cpu_s1 = [12.0 + 4.0 * ((i % 6) / 5.0) for i in range(buckets)]
    cpu_s2 = [16.0 + 8.0 * (((i + 2) % 5) / 4.0) for i in range(buckets)]
    cpu_s3 = [8.0 + 4.0 * (((i + 4) % 4) / 3.0) for i in range(buckets)]
    return {
        'as_of': iso(time.time()),
        'bucket_seconds': bucket_s,
        'timestamps_ms': ts,
        'compute': {
            'active_vcpu': 42.0,
            'total_vcpu': 64.0,
            'hourly_burn_usd': 4.85,
            'sources': [
                {'id': 'src-spark', 'label': 'DGX Spark', 'sublabel': '20/20 vCPU', 'total_vcpu': 20.0, 'est_usd_per_h': 1.20, 'series_vcpu': cpu_s1, 'series_usd_per_h': [v * 0.06 for v in cpu_s1]},
                {'id': 'src-boat', 'label': 'Boat xlarge', 'sublabel': '16/32 vCPU', 'total_vcpu': 16.0, 'est_usd_per_h': 2.85, 'series_vcpu': cpu_s2, 'series_usd_per_h': [v * 0.14 for v in cpu_s2]},
                {'id': 'src-core', 'label': 'Core host', 'sublabel': '6/12 vCPU', 'total_vcpu': 6.0, 'est_usd_per_h': 0.80, 'series_vcpu': cpu_s3, 'series_usd_per_h': [v * 0.05 for v in cpu_s3]},
            ],
        },
        'inference': {
            'current_b_tok_per_h': 1.84,
            'est_usd_per_h': 14.60,
            'window_est_usd': 72.40,
            'pools': [
                {'id': 'pool-claude', 'label': 'Claude Max', 'sublabel': '5h window', 'remaining_pct': 68.0, 'current_b_tok_per_h': 0.92, 'est_usd_per_h': 7.40, 'series_b_tok_per_h': inf_s1, 'series_usd_per_h': [v * 8.0 for v in inf_s1]},
                {'id': 'pool-codex', 'label': 'Codex Pro', 'sublabel': 'primary', 'remaining_pct': 75.0, 'current_b_tok_per_h': 0.58, 'est_usd_per_h': 4.80, 'series_b_tok_per_h': inf_s2, 'series_usd_per_h': [v * 8.2 for v in inf_s2]},
                {'id': 'pool-agy', 'label': 'Antigravity', 'sublabel': 'argon-high', 'remaining_pct': 84.0, 'current_b_tok_per_h': 0.34, 'est_usd_per_h': 2.40, 'series_b_tok_per_h': inf_s3, 'series_usd_per_h': [v * 7.0 for v in inf_s3]},
            ],
        },
        'missions': [
            {'id': 'agent-work', 'title': 'Fix the Android build', 'status': 'active', 'subagent_total': 14, 'subagent_running': 4, 'vcpu': 22.0, 'compute_usd_per_h': 2.60, 'b_tok_per_h': 0.86, 'inference_usd_per_h': 6.90},
            {'id': 'boat-parent', 'title': 'Boat matrix kernel', 'status': 'active', 'subagent_total': 9, 'subagent_running': 2, 'vcpu': 14.0, 'compute_usd_per_h': 1.75, 'b_tok_per_h': 0.50, 'inference_usd_per_h': 4.00},
            {'id': 'long-rich', 'title': 'Lean kernel spec audit', 'status': 'waiting_background', 'subagent_total': 6, 'subagent_running': 1, 'vcpu': 4.0, 'compute_usd_per_h': 0.35, 'b_tok_per_h': 0.40, 'inference_usd_per_h': 3.10},
            {'id': 'shared-files', 'title': 'Verify container /tmp quota sweep', 'status': 'active', 'subagent_total': 2, 'subagent_running': 1, 'vcpu': 2.0, 'compute_usd_per_h': 0.15, 'b_tok_per_h': 0.08, 'inference_usd_per_h': 0.60},
        ],
        'links': [
            {'kind': 'inference', 'source_id': 'pool-claude', 'mission_id': 'agent-work', 'value': 0.62, 'est_usd_per_h': 5.00, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-claude', 'mission_id': 'long-rich', 'value': 0.30, 'est_usd_per_h': 2.40, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-codex', 'mission_id': 'boat-parent', 'value': 0.36, 'est_usd_per_h': 3.00, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-codex', 'mission_id': 'agent-work', 'value': 0.18, 'est_usd_per_h': 1.50, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-codex', 'mission_id': 'shared-files', 'value': 0.04, 'est_usd_per_h': 0.30, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-agy', 'mission_id': 'boat-parent', 'value': 0.14, 'est_usd_per_h': 1.00, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-agy', 'mission_id': 'long-rich', 'value': 0.10, 'est_usd_per_h': 0.70, 'degraded': True},
            {'kind': 'inference', 'source_id': 'pool-agy', 'mission_id': 'agent-work', 'value': 0.06, 'est_usd_per_h': 0.40, 'degraded': False},
            {'kind': 'inference', 'source_id': 'pool-agy', 'mission_id': 'shared-files', 'value': 0.04, 'est_usd_per_h': 0.30, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-spark', 'mission_id': 'agent-work', 'value': 12.0, 'est_usd_per_h': 0.72, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-spark', 'mission_id': 'long-rich', 'value': 4.0, 'est_usd_per_h': 0.35, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-spark', 'mission_id': 'shared-files', 'value': 2.0, 'est_usd_per_h': 0.15, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-boat', 'mission_id': 'boat-parent', 'value': 12.0, 'est_usd_per_h': 2.10, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-boat', 'mission_id': 'agent-work', 'value': 6.0, 'est_usd_per_h': 0.75, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-core', 'mission_id': 'agent-work', 'value': 4.0, 'est_usd_per_h': 0.55, 'degraded': False},
            {'kind': 'compute', 'source_id': 'src-core', 'mission_id': 'boat-parent', 'value': 2.0, 'est_usd_per_h': 0.25, 'degraded': False},
        ],
    }

def resources_mission_fixture(mid, horizon='6h'):
    title = MISSIONS.get(mid, {}).get('title', 'Fix the Android build')
    pts = 20
    obs_tok = [0.35 + 0.45 * ((i * 3 % 8) / 7.0) for i in range(pts)]
    obs_cpu = [8.0 + 14.0 * (((i + 2) * 5 % 9) / 8.0) for i in range(pts)]
    return {
        'mission': {
            'id': mid,
            'title': title,
            'status': 'active',
            'elapsed_secs': 4820,
            'eta_remaining_secs': 1380,
        },
        'available_horizons': [
            {'id': '1h', 'label': 'Fast-DAG (1h)'},
            {'id': '6h', 'label': 'Fast-DAG (6h)'},
            {'id': '24h', 'label': 'Fast-DAG (24h)'},
        ],
        'flow': {
            'inputs': [
                {'id': 'in-claude', 'kind': 'inference', 'label': 'Claude Max', 'sub': '68% left', 'weight': 0.62, 'est_usd_per_h': 5.0},
                {'id': 'in-codex', 'kind': 'inference', 'label': 'Codex Pro', 'sub': '75% left', 'weight': 0.24, 'est_usd_per_h': 1.9},
                {'id': 'in-spark', 'kind': 'compute', 'label': 'DGX Spark', 'sub': '12 vCPU', 'weight': 12.0, 'est_usd_per_h': 0.72},
                {'id': 'in-boat', 'kind': 'compute', 'label': 'Boat xlarge', 'sub': '10 vCPU', 'weight': 10.0, 'est_usd_per_h': 1.88},
            ],
            'tracks': [
                {'id': 'trk-orch', 'label': 'Orchestrator', 'sub': 'main'},
                {'id': 'trk-ios', 'label': 'iOS Verify', 'sub': '2 spans'},
                {'id': 'trk-lean', 'label': 'Kernel Proof', 'sub': '3 spans'},
            ],
            'subagents': [
                {'id': 'sub-1', 'label': 'Planner', 'role': 'coordinator', 'mission_id': mid, 'vcpu': 4.0, 'compute_usd_per_h': 0.40, 'b_tok_per_h': 0.28, 'inference_usd_per_h': 2.30},
                {'id': 'sub-2', 'label': 'Simulator UI', 'role': 'worker', 'mission_id': mid, 'vcpu': 8.0, 'compute_usd_per_h': 1.10, 'b_tok_per_h': 0.34, 'inference_usd_per_h': 2.70},
                {'id': 'sub-3', 'label': 'AuditSpec', 'role': 'worker', 'mission_id': mid, 'vcpu': 10.0, 'compute_usd_per_h': 1.10, 'b_tok_per_h': 0.24, 'inference_usd_per_h': 1.90},
            ],
            'input_to_track': [
                {'kind': 'inference', 'source_id': 'in-claude', 'target_id': 'trk-orch', 'weight': 0.28, 'est_usd_per_h': 2.30, 'degraded': False},
                {'kind': 'inference', 'source_id': 'in-claude', 'target_id': 'trk-ios', 'weight': 0.34, 'est_usd_per_h': 2.70, 'degraded': False},
                {'kind': 'inference', 'source_id': 'in-codex', 'target_id': 'trk-lean', 'weight': 0.24, 'est_usd_per_h': 1.90, 'degraded': False},
                {'kind': 'compute', 'source_id': 'in-spark', 'target_id': 'trk-orch', 'weight': 4.0, 'est_usd_per_h': 0.24, 'degraded': False},
                {'kind': 'compute', 'source_id': 'in-spark', 'target_id': 'trk-lean', 'weight': 8.0, 'est_usd_per_h': 0.48, 'degraded': False},
                {'kind': 'compute', 'source_id': 'in-boat', 'target_id': 'trk-ios', 'weight': 8.0, 'est_usd_per_h': 1.50, 'degraded': False},
                {'kind': 'compute', 'source_id': 'in-boat', 'target_id': 'trk-lean', 'weight': 2.0, 'est_usd_per_h': 0.38, 'degraded': False},
            ],
            'track_to_subagent': [
                {'kind': 'inference', 'source_id': 'trk-orch', 'target_id': 'sub-1', 'weight': 0.28, 'est_usd_per_h': 2.30, 'degraded': False},
                {'kind': 'inference', 'source_id': 'trk-ios', 'target_id': 'sub-2', 'weight': 0.34, 'est_usd_per_h': 2.70, 'degraded': False},
                {'kind': 'inference', 'source_id': 'trk-lean', 'target_id': 'sub-3', 'weight': 0.24, 'est_usd_per_h': 1.90, 'degraded': False},
                {'kind': 'compute', 'source_id': 'trk-orch', 'target_id': 'sub-1', 'weight': 4.0, 'est_usd_per_h': 0.40, 'degraded': False},
                {'kind': 'compute', 'source_id': 'trk-ios', 'target_id': 'sub-2', 'weight': 8.0, 'est_usd_per_h': 1.50, 'degraded': False},
                {'kind': 'compute', 'source_id': 'trk-lean', 'target_id': 'sub-3', 'weight': 10.0, 'est_usd_per_h': 0.86, 'degraded': False},
            ],
        },
        'dag': {
            'horizon_secs': 7200,
            'bars': [
                {'id': 'b-orch', 'mission_id': mid, 'label': 'Lead Orchestrator', 'section': 'Orchestrator', 'role': 'coordinator', 'node_id': 'core', 'start_offset_secs': 120, 'duration_secs': 4700, 'eta_remaining_secs': 1380, 'state': 'active', 'after_ids': []},
                {'id': 'b-w1', 'mission_id': mid, 'label': 'Schema & Layout Pass', 'section': 'DGX Spark', 'role': 'worker', 'node_id': 'spark-1', 'start_offset_secs': 300, 'duration_secs': 1600, 'state': 'done', 'after_ids': ['b-orch']},
                {'id': 'b-w2', 'mission_id': mid, 'label': 'AuditSpec Proof Check', 'section': 'DGX Spark', 'role': 'worker', 'node_id': 'spark-1', 'start_offset_secs': 2050, 'duration_secs': 2770, 'eta_remaining_secs': 900, 'state': 'active', 'after_ids': ['b-w1']},
                {'id': 'b-w3', 'mission_id': mid, 'label': 'Simulator UI Suite', 'section': 'Boat · xlarge VMs', 'role': 'worker', 'node_id': 'managed-boat-1', 'start_offset_secs': 900, 'duration_secs': 3920, 'eta_remaining_secs': 1200, 'state': 'active', 'after_ids': ['b-orch']},
            ],
        },
        'timeline': {
            'observed_b_tok_per_h': obs_tok,
            'observed_inference_usd_per_h': [v * 8.0 for v in obs_tok],
            'observed_vcpu': obs_cpu,
            'observed_compute_usd_per_h': [v * 0.11 for v in obs_cpu],
        },
    }

synthetic_long_running()
synthetic_finished_antigravity()
reset()

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):
        if ACCESS_LOG: super().log_message(*args)
    def send(self, value, status=200):
        data=json.dumps(value).encode(); self.send_response(status); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        global REQUIRE_AUTH
        u=urlparse(self.path); p=unquote(u.path)
        COUNTS[p] = COUNTS.get(p, 0) + 1
        if p=='/__counts': return self.send(COUNTS)
        if p=='/__received': return self.send(RECEIVED)
        if p=='/api/health':
            time.sleep(HEALTH_DELAY); return self.send({'status':'ok','auth_required':REQUIRE_AUTH})
        if (REQUIRE_AUTH or EXPIRE_SESSION) and self.headers.get('Authorization') != 'Bearer '+VALID_TOKEN:
            REQUIRE_AUTH = True
            return self.send({'error':'invalid or expired token'},401)
        deliver_queue(); run_schedule()
        if p=='/api/control/queue': return self.send([{k:v for k,v in q.items() if k!='deliver_at'} for q in QUEUE])
        if p.endswith('/events') and p.split('/')[4] in QUEUE_EVENTS:
            q=parse_qs(u.query); rows=QUEUE_EVENTS[p.split('/')[4]]
            if 'types' in q: kinds=set(q['types'][0].split(',')); rows=[e for e in rows if e['event_type'] in kinds]
            limit=int(q.get('limit',['0'])[0] or 0)
            if 'before_seq' in q or ('since_seq' not in q and limit):
                before=int(q.get('before_seq',[str(1<<62)])[0]); rows=[e for e in rows if e['sequence']<before]
                rows=rows[-limit:] if limit else rows
            else:
                since=int(q.get('since_seq',['0'])[0] or 0); rows=[e for e in rows if e['sequence']>since]
                rows=rows[:limit] if limit else rows
            return self.send(rows)
        if p=='/api/fs/download':
            path=parse_qs(u.query).get('path',[''])[0]
            rel=path[len(SHARED_ROOT)+1:] if path.startswith(SHARED_ROOT+'/') else None
            if rel not in SHARED_FILES: return self.send({'error':'File not found'},404)
            data=SHARED_FILES[rel]; self.send_response(200); self.send_header('Content-Type','application/octet-stream'); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
        if p=='/api/control/stream' and parse_qs(u.query).get('mission',[''])[0] in REPLAY: return self.stream_replay(u)
        if p=='/api/control/inbox-state': return self.send(INBOX_STATE)
        if p=='/api/mission-access': return self.send({'requests':list(reversed(ACCESS)),'audit':list(reversed(ACCESS_AUDIT))})
        if p=='/api/approvals/queue':
            # The shared approval queue over the fixture's mission access requests.
            return self.send({'items':[dict(kind='mission_access',id=r['id'],requester_mission_id=r['requester_mission_id'],requester_title=r['requester_title'],tier='read_mission',target=r['target_mission_id'],risk='elevated',reason=r['reason'],created_at=r['created_at'],digest='d-'+r['id'],request=r) for r in reversed(ACCESS) if r['state']=='pending']})
        if p=='/api/ai/providers': return self.send(list(PROVIDERS.values()))
        if p=='/api/ai/providers/usage':
            if PRESET in ('showcase', 'stress'): return self.send({'entries': PROVIDER_USAGE})
            return self.send({'entries': {'fixture-provider': {'provider_type':'openai', 'codex_primary_used_percent':25}}})
        if p=='/api/model-routing/health': return self.send(ROUTING_HEALTH)
        if p=='/api/cloud/usage': return self.send({'accounts':{}})
        if p=='/api/projects': return self.send({'projects':PROJECTS})
        if p=='/api/resources/overview':
            q=parse_qs(u.query)
            return self.send(resources_overview_fixture(q.get('range',['6h'])[0]))
        if p.startswith('/api/resources/missions/'):
            q=parse_qs(u.query)
            return self.send(resources_mission_fixture(p.split('/')[4], q.get('horizon',['6h'])[0]))
        if p=='/api/control/missions' and FAIL_MISSIONS: return self.send({'error':'fixture: missions unavailable'},500)
        if p=='/api/control/missions':
            time.sleep(LIST_DELAY)
            return self.send(list(MISSIONS.values()))
        if p.endswith('/events') and p.split('/')[4]=='boat-parent': return self.send(boat_events())
        if p.endswith('/events') and p.split('/')[4] in ('agent-work','agent-done'): return self.send(agent_events(p.split('/')[4]))
        if p=='/api/control/queue' or p.endswith('/events'): return self.send([])
        if p=='/api/backends': return self.send([{'id':'claudecode','name':'Claude Code'},{'id':'codex','name':'Codex'},{'id':'antigravity','name':'Antigravity'}])
        if p=='/api/providers/backend-models': return self.send({'backends':{b:[{'value':'test-model','label':'Test model'}] for b in ['claudecode','codex']}|{'antigravity':[{'value':'gemini-4-argon-medium','label':'Gemini 4 Argon (medium)'},{'value':'gemini-4-argon-high','label':'Gemini 4 Argon (high)'}]}})
        if p=='/api/remote-nodes': return self.send({'nodes':[{'id':'test-node','name':'Test node','status':'online','cordoned':CORDONED,'active_jobs':2,'mem_total_bytes':8589934592,'mem_available_bytes':4294967296}]})
        if p=='/api/cloud/accounts': return self.send([{'id':p+'-test','provider':p,'label':p+' account','available':True,'capabilities':{'cancel':True,'follow_up':True,'models':p!='grok_bot','attachments':False}} for p in ['cursor_cloud','grok_bot']])
        if p.endswith('/options'): return self.send({'models':{'items':[{'id':'test-cloud-model','displayName':'Test cloud model'}]},'repositories':{'items':[{'url':'https://github.com/example/orb-test'}]}})
        if p.endswith('/context/manifest'): return self.send({'revision':1,'entries':{'Design':{'directory':True},'Design/Images':{'directory':True}}})
        if p.endswith('/files'): return self.send({'entries':[{'name':'README.md','kind':'file'}]})
        if p.endswith('/file'): return self.send(DOC)
        if p.startswith('/api/control/missions/'):
            mid=p.split('/')[4]; m=MISSIONS.get(mid)
            if not m: return self.send({'error':'Not found'},404)
            if p.endswith('/open'):
                return self.send({'protocol':1,'mission':m,'events':QUEUE_EVENTS.get(mid,[]),'spine':[],'has_more':False,'spine_has_more':False})
            if p.endswith('/cloud/artifact'):
                name=parse_qs(u.query).get('path',[''])[0].split('/')[-1]
                if name=='chart.png': data=Path(__file__).with_name('fixtures').joinpath('chart.png').read_bytes()
                else: data=b'year,value\n1999,243\n2026,3767\n'
                return self.send({'name':name,'content_base64':base64.b64encode(data).decode()})
            if p.endswith('/cloud'):
                if not m['backend'].startswith('cloud_'): return self.send({},404)
                if mid=='rich-growth' and COUNTS[p]>=2:
                    result=json.loads(json.dumps(m['cloud_execution']))
                    result['turns'][0].update(phase='response_complete',result=('## Rich layout section\n\nA paragraph with **bold text**, a list, and inline math $x^2+y^2=z^2$.\n\n' * 40)+'\nFINAL RESPONSE END',artifacts=[{'path':'/mnt/data/result.csv'}])
                    return self.send(result)
                return self.send(m['cloud_execution'])
            return self.send(m)
        return self.send({'error':'Not found'},404)
    def stream_replay(self, u):
        """SSE like Core: events after since_seq, then new ones as they land, with
        text deltas before each assistant message and heartbeats while idle."""
        q=parse_qs(u.query); mid=q['mission'][0]; seen=int(q.get('since_seq',['0'])[0] or 0)
        self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.end_headers()
        def emit(kind, data):
            self.wfile.write(f"event: {kind}\ndata: {json.dumps(data)}\n\n".encode()); self.wfile.flush()
        try:
            emit('connected', {'type':'connected'})
            while True:
                with LOCK: deliver_queue(); run_schedule(); rows=[e for e in QUEUE_EVENTS[mid] if e['sequence']>seen]
                for e in rows:
                    seen=e['sequence']; kind=e['event_type']
                    if kind=='assistant_message':
                        # ~100 tokens/s for the long streamed answer (performance tests), slower otherwise.
                        pause=0.01 if e['content'].startswith(STREAM_LONG_HEAD) else 0.03
                        cur=''
                        for i in range(0,len(e['content']),4):
                            chunk=e['content'][i:i+4]
                            emit('text_op', {'type':'text_op','bubble_id':'text_delta_latest','ops':[{'type':'insert','at':len(cur),'text':chunk}],'mission_id':mid})
                            cur+=chunk
                            time.sleep(pause)
                    emit(kind, {'mission_id':mid,'sequence':e['sequence'],'content':e['content'],'tool_call_id':e['tool_call_id'],'name':e['tool_name'],'result':e['content']})
                if not rows: self.wfile.write(b': ping\n\n'); self.wfile.flush()
                time.sleep(0.5)
        except (BrokenPipeError, ConnectionResetError): return
    def file_resources(self, body):
        """Core's POST /api/file-resources for the shared-files mission workspace."""
        if body.get('mission_id')!='shared-files': return self.send({'error':'File source unavailable'},404)
        action=body.get('action')
        if action=='roots': return self.send({'sources':[{'id':'workspace','label':'Workspace','path':SHARED_ROOT,'available':True}]})
        if body.get('source')!='workspace': return self.send({'error':'File source unavailable'},404)
        def rel(path):
            path=path[len(SHARED_ROOT)+1:] if path.startswith(SHARED_ROOT+'/') else path
            while path.startswith('./'): path=path[2:]
            return path
        def entry(path): return {'name':path.split('/')[-1],'path':path,'kind':'file','size':len(SHARED_FILES[path]),'modified':1760000000}
        if action=='resolve':
            return self.send({'results':[{'reference':ref,'matches':[entry(rel(ref))] if rel(ref) in SHARED_FILES else []} for ref in body.get('paths',[])]})
        if action=='list':
            base=rel(body.get('path','')).strip('/'); prefix=base+'/' if base else ''
            names={}
            for path in SHARED_FILES:
                if not path.startswith(prefix): continue
                head=path[len(prefix):].split('/')[0]
                names[head]={'name':head,'path':prefix+head,'kind':'dir'} if '/' in path[len(prefix):] else entry(prefix+head)
            return self.send({'entries':sorted(names.values(),key=lambda e:(e['kind']!='dir',e['name'].lower())),'truncated':False})
        if action in ('download','read'):
            path=rel(body.get('path',''))
            if path not in SHARED_FILES: return self.send({'error':'File is unavailable'},400)
            data=SHARED_FILES[path]; offset=int(body.get('offset',0)); part=data[offset:offset+1024*1024]
            if len(data)>1024*1024: time.sleep(0.7)  # large files: progress is visible
            return self.send({'bytes':list(part),'next':offset+len(part),'size':len(data)})
        return self.send({'error':'Unknown file operation'},400)
    def do_PUT(self): self.do_POST()
    def do_DELETE(self): self.do_POST()
    def do_POST(self):
        with LOCK: self.mutate()
    def mutate(self):
        global VALID_TOKEN, CORDONED, HEALTH_DELAY, FAIL_MISSIONS
        p=unquote(urlparse(self.path).path); size=int(self.headers.get('Content-Length',0))
        if p == '/api/voice/transcribe':
            audio = self.rfile.read(size)
            if not audio.startswith(b'RIFF'): return self.send({'error': 'Expected WAV'},400)
            time.sleep(5)
            return self.send({'text': 'Bonjour, ajoute un microphone dans la conversation.'})
        body=json.loads(self.rfile.read(size)) if size else {}
        if p=='/__expire':
            VALID_TOKEN = 'orb-fixture-' + str(uuid.uuid4())
            return self.send({})
        if p=='/api/auth/login':
            COUNTS[p] = COUNTS.get(p, 0) + 1
            if body.get('password') != 'orb-test-password': return self.send({'error':'Invalid password'},401)
            return self.send({'token':VALID_TOKEN,'exp':int(time.time())+3600})
        if p=='/__reset': reset(); return self.send({})
        if p=='/api/approvals/approve-all':
            # All or nothing, like Core: every item pending with the digest the client saw.
            items=body.get('items',[]); found=[next((x for x in ACCESS if x['id']==i.get('id') and x['state']=='pending' and 'd-'+x['id']==i.get('digest')),None) for i in items]
            if not items or None in found: return self.send({'error':'Request is no longer pending; nothing was approved'},409)
            for r in found:
                r['state']='approved'; r['decided_at']=iso(time.time()); r['expires_at']=iso(time.time()+3600*r['ttl_hours'])
                ACCESS_AUDIT.append(dict(at=iso(time.time()),request_id=r['id'],requester_mission_id=r['requester_mission_id'],target_mission_id=r['target_mission_id'],action='approved',detail=None,signed=bool(self.headers.get('X-Paloma-Approval'))))
            RECEIVED.append(f"{self.command} {p}")
            return self.send({'mission_access':found,'privilege':[],'secret':[]})
        if p.startswith('/api/mission-access/'):
            # Mission access: approve (Core requires a device signature; the simulator
            # cannot sign, so the fixture records whether one was sent), deny, revoke.
            parts=p.split('/'); r=next((x for x in ACCESS if x['id']==parts[3]),None)
            if not r: return self.send({'error':'Request not found'},404)
            action=parts[4] if len(parts)>4 else ('revoke' if self.command=='DELETE' else '')
            ok={'approve':'pending','deny':'pending','revoke':'approved'}.get(action)
            if ok is None or r['state']!=ok: return self.send({'error':'Request is no longer pending'},409)
            r['state']={'approve':'approved','deny':'denied','revoke':'revoked'}[action]
            if action=='approve':
                r['ttl_hours']=int(body.get('ttl_hours',24)); r['decided_at']=iso(time.time()); r['expires_at']=iso(time.time()+3600*r['ttl_hours'])
            ACCESS_AUDIT.append(dict(at=iso(time.time()),request_id=r['id'],requester_mission_id=r['requester_mission_id'],target_mission_id=r['target_mission_id'],action=r['state'],detail=None,signed=bool(self.headers.get('X-Paloma-Approval'))))
            RECEIVED.append(f"{self.command} {p}")
            return self.send(r)
        if p=='/api/file-resources': return self.file_resources(body)
        if p=='/__fail_missions': FAIL_MISSIONS = True; return self.send({})
        if p=='/__health_delay': HEALTH_DELAY=float(body.get('seconds',0)); return self.send({})
        if p=='/api/control/inbox-state/preferences':
            INBOX_STATE['preferences'] = body; return self.send({})
        if p.startswith('/api/control/inbox-state/seen/'):
            INBOX_STATE['seen:' + p.split('/')[-1]] = body['stamp']; return self.send({})
        if p.endswith('/inbox-digest'):
            mid=p.split('/')[4]; mission=MISSIONS[mid]
            if mid in INBOX_DIGESTS: return self.send(INBOX_DIGESTS[mid])
            return self.send(dict(schemaVersion=7, context='Restore the interrupted conversation safely.', contextDetails='Keep the original conversation and unsent drafts.', outcome='The account must be reconnected before continuing.', unresolved='Account reconnection is still required.', decision='Reconnect the account, then resume.', suggestions=['The account is reconnected; continue checking.'], sources=[dict(quote='Reconnect your Grok account in Orb on your Mac.',eventSequence=None)], model=body.get('model','builtin/smart'), sourceRevision='fixture-shared-v7', sourceUpdatedAt=mission['updated_at'], generatedAt='2026-10-09T10:02:00Z'))
        if p.startswith('/api/nodes/test-node/'):
            CORDONED = p.endswith('/cordon'); return self.send({'cordoned':CORDONED})
        if p.startswith('/api/ai/providers/'):
            key=p.split('/')[-1]
            if key in PROVIDERS:
                PROVIDERS[key].update({k:v for k,v in body.items() if k != 'api_key'}); return self.send(PROVIDERS[key])
        if p=='/api/ai/providers':
            key=str(uuid.uuid4()); PROVIDERS[key]=dict(id=key,name=body['name'],provider_type=body['provider_type'],uses_oauth=False,enabled=True,status={'type':'connected'}); return self.send(PROVIDERS[key])
        if p=='/api/projects': PROJECTS.append(body); return self.send(body)
        if p.endswith('/file/mkdir'): return self.send({})
        if p.endswith('/file/transfer'):
            src=(body.get('path') or '').strip('/'); dst=(body.get('destination') or '').strip('/')
            moved=[]
            if not body.get('copy',False) and src and dst:
                slug=p.split('/')[3]
                for mid,m in MISSIONS.items():
                    if m.get('project')==slug and (m.get('folder')==src or m.get('folder','').startswith(src+'/')):
                        suffix=m['folder'][len(src):]
                        next_rev=int(m.get('placement_revision',0))+1
                        m['folder']=dst+suffix; m['placement_revision']=next_rev
                        moved.append({'mission_id':mid,'project':slug,'folder':m['folder'],'placement_revision':next_rev})
            return self.send({'path':dst,'moved_missions':moved})
        if p.endswith('/file'):
            if body.get('expected_revision')!=DOC['revision']: return self.send({'error':'Version conflict'},409)
            DOC.update(content=body['content'],revision=DOC['revision']+1); return self.send({'revision':DOC['revision']})
        key=body.get('idempotency_key') or body.get('client_message_id')
        if key in RECEIPTS: return self.send(RECEIPTS[key])
        if p.endswith('/btw/agent'):
            time.sleep(3); parent=p.split('/')[4]; mid=str(uuid.uuid4())
            MISSIONS[mid]=dict(id=mid,title='Side question',status='running',project='orb-test',backend=body.get('backend','opencode'),tags=['btw-parent:'+parent],history=[{'role':'user','content':'Current request:\n'+body.get('side_question','')}],created_at=iso(time.time()),updated_at=iso(time.time()),last_activity_at=iso(time.time()))
            QUEUE_EVENTS[mid]=[]; qadd(mid,'user_message','Current request:\n'+body.get('side_question',''))
            later(mid,6,'assistant_message','SIDE_ANSWER_OK: the agent is fixing the build.',status='completed')
            RECEIPTS[key]=MISSIONS[mid]; return self.send(MISSIONS[mid])
        if p=='/api/control/message' and any(t.startswith('btw-parent:') for t in MISSIONS.get(body.get('mission_id'),{}).get('tags',[])):
            mid=body['mission_id']; m=MISSIONS[mid]; RECEIVED.append(body['content'])
            m['status']='running'; m['updated_at']=m['last_activity_at']=iso(time.time())
            m['history'].append({'role':'user','content':body['content']}); qadd(mid,'user_message',body['content'],key)
            later(mid,2,'assistant_message_canonical','Looking into it…')
            later(mid,16,'assistant_message','SEND_ANSWER_OK: a **side** reply.',status='completed')
            RECEIPTS[key]={'id':key,'queued':False}; return self.send(RECEIPTS[key])
        if p=='/api/control/missions':
            mid=str(uuid.uuid4()); cloud=body.get('cloud'); m=dict(body,id=mid,folder=(body.get('folder') or '').strip('/'),placement_revision=0,status='awaiting_user',backend=('cloud_'+cloud['provider']) if cloud else body['backend'],history=[{'role':'user','content':body['prompt']},{'role':'assistant','content':'**ORB_TEST_OK**\n\nA response from the test agent.'}])
            if cloud: m['cloud_execution']={'mission_id':mid,'selection':cloud,'turns':[{'key':key,'prompt':body['prompt'],'result':'**ORB_TEST_OK**','phase':'response_complete','artifacts':[],'branches':[]}]}
            MISSIONS[mid]=m; RECEIPTS[key]=m; return self.send(m)
        if p=='/api/control/missions/move':
            moved=[]
            target_proj=body.get('project')
            target_folder=(body.get('folder') or '').strip('/')
            for mid in body.get('mission_ids',[]):
                m=MISSIONS.get(mid)
                if not m: continue
                next_rev=int(m.get('placement_revision',0))+1
                m['project']=target_proj
                m['folder']=target_folder
                m['placement_revision']=next_rev
                moved.append({'mission_id':mid,'project':target_proj,'folder':target_folder,'placement_revision':next_rev})
                for cid,cm in MISSIONS.items():
                    if cid!=mid and (cm.get('parent_mission_id')==mid or cm.get('callback_parent_mission_id')==mid or ('btw-parent:'+mid) in cm.get('tags',[])):
                        crev=int(cm.get('placement_revision',0))+1
                        cm['project']=target_proj; cm['folder']=''; cm['placement_revision']=crev
                        moved.append({'mission_id':cid,'project':target_proj,'folder':'','placement_revision':crev})
            return self.send({'moved':moved,'client_op_id':body.get('client_op_id')})
        if p=='/api/control/message' and body['mission_id']=='idle-send':
            # Prod timing: remote dispatch acks before the turn starts; user_message ~3 s
            # later, the agent answers and the job finishes quickly. A message posted
            # during the turn is queued and delivered when it ends.
            m=MISSIONS['idle-send']; RECEIVED.append(body['content'])
            if m.get('turn'):
                QUEUE.append(dict(id=key,mission_id='idle-send',content=body['content'],source='remote-queue',deliver_at=float('inf')))
                RECEIPTS[key]={'id':key,'queued':True}; return self.send(RECEIPTS[key])
            time.sleep(2.5); m['turn']=True
            threading.Thread(target=idle_turn, args=(body['content'], key), daemon=True).start()
            RECEIPTS[key]={'id':key,'queued':False}; return self.send(RECEIPTS[key])
        if p=='/api/control/message' and body.get('queue_followup') and MISSIONS[body['mission_id']]['status']=='running':
            QUEUE.append(dict(id=key,mission_id=body['mission_id'],content=body['content'],source='remote-queue',deliver_at=time.time()+4))
            RECEIPTS[key]={'id':key,'queued':True}; return self.send(RECEIPTS[key])
        if p=='/api/control/message' and body.get('mission_id') in REPLAY:
            # A long running opencode turn: the message lands, then more tool work streams in.
            mid=body['mission_id']; m=MISSIONS[mid]; RECEIVED.append(body['content'])
            m['updated_at']=m['last_activity_at']=iso(time.time())  # Core bumps activity on a message
            if body.get('queue_followup'):
                # Core queues a follow-up while the turn runs; it lands as a user message 4 s later.
                QUEUE.append(dict(id=key,mission_id=mid,content=body['content'],source='remote-queue',deliver_at=time.time()+4))
                RECEIPTS[key]={'id':key,'queued':True}; return self.send(RECEIPTS[key])
            m['history'].append({'role':'user','content':body['content']}); qadd(mid,'user_message',body['content'],key)
            if m['status']!='active':  # Core resumes a finished mission, which completes again
                m['status']='running'; later(mid,6,'mission_status_changed','completed',status='completed')
            for i in range(3):
                later(mid,1+i,'tool_call',json.dumps({'command':f'lake build Step{i}'}))
            later(mid,5,'assistant_message',stream_long_answer() if 'STREAM_LONG' in body['content'] else 'REPLAY_REPLY_OK: still building.')
            RECEIPTS[key]={'id':key,'queued':False}; return self.send(RECEIPTS[key])
        if p=='/api/control/message':
            m=MISSIONS[body['mission_id']]; m['history'] += [{'role':'user','content':body['content']},{'role':'assistant','content':'FOLLOWUP_OK'}]
            if 'cloud_execution' in m: m['cloud_execution']['turns'].append({'key':key,'prompt':body['content'],'result':'FOLLOWUP_OK','phase':'response_complete','artifacts':[],'branches':[]})
            RECEIPTS[key]={'id':key,'queued':False}; return self.send(RECEIPTS[key])
        if p.startswith('/api/control/missions/'):
            m=MISSIONS[p.split('/')[4]]
            if p.endswith('/title') or p.endswith('/status'): m.update(body)
            if p.endswith('/cancel'): m['status']='interrupted'
            if p.endswith('/project'): m.update(project=body['project'], tags=body['tags'])
            return self.send(m)
        return self.send({'error':'Unknown route'},404)
if __name__=='__main__':
    parser=argparse.ArgumentParser(); parser.add_argument('--port',type=int,default=18766); parser.add_argument('--require-auth',action='store_true'); parser.add_argument('--expire-session',action='store_true'); parser.add_argument('--list-delay',type=float,default=0); parser.add_argument('--access-log',action='store_true'); parser.add_argument('--preset',choices=['default','showcase','stress'],default='default'); parser.add_argument('--replay',action='append',default=[],metavar='MISSION_ID=EVENTS.json'); args=parser.parse_args()
    PRESET = args.preset
    ACCESS_LOG = args.access_log
    for spec in args.replay: load_replay(*spec.split('=',1))
    def replay_ticker():
        # The replayed mission keeps working: a bash call and its (large) result every second.
        n=0
        while True:
            time.sleep(1); n+=1
            # A minute of activity after each reset: enough to test streaming, without
            # pushing the turn start thousands of events back during a long test run.
            if time.time()-RESET_AT > 60: continue
            with LOCK:
                for mid in REPLAY:
                    if mid not in QUEUE_EVENTS or MISSIONS.get(mid,{}).get('status')!='active': continue
                    qadd(mid,'tool_call',json.dumps({'command':f'lake build Fractal.Step{n}'}),tool_call_id=f'tick-{n}',tool_name='bash')
                    qadd(mid,'tool_result','build output line\n'*1200,tool_call_id=f'tick-{n}',tool_name='bash')
    threading.Thread(target=replay_ticker,daemon=True).start()
    reset(); LIST_DELAY=args.list_delay; REQUIRE_AUTH=args.require_auth; EXPIRE_SESSION=args.expire_session
    ThreadingHTTPServer(('127.0.0.1',args.port),Handler).serve_forever()
