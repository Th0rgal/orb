# Google AI Ultra plan in OpenCode and Pi

Google's pilot (9 December 2026 to 9 January 2027) lets a personal Google AI Ultra plan on a
Gmail account power a few third-party coding apps, OpenCode and Pi among them, from a monthly
allowance separate from the Gemini app, AI Studio and Antigravity limits. Source:
<https://aistudio.google.com/docs/google-ai-plan-in-other-apps>.

| Harness | Version | Provider | Sign-in command |
| --- | --- | --- | --- |
| OpenCode | >= 2.5.1 | `google-ai-plan/…` | `opencode auth login google-ai-plan --method google --standalone` |
| Pi | >= 1.9.0 | `google-ai-ultra/…` | `pi auth login google-ai-ultra --no-browser` |

Models: `gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon`, `gemini-3.5-flash-lite`.

## Per account

The plan belongs to a Gmail account, and Orb already knows those accounts: the Google
Antigravity accounts in Inference, each with its own plan, quota and VPN route. Each of them can
hold up to two plan sign-ins, one for OpenCode and one for Pi: each harness has its own Google
client, so a sign-in made with one cannot be used by the other.

- **Inference** shows a third quota chip on an Antigravity account, "AI Ultra plan", next to
  "Gemini" and "Claude & GPT": which harnesses are connected and their state (available, monthly
  allowance used and when it resets, sign in again, not eligible, ended). The expanded account
  has Connect / Reconnect, Clear and Disconnect per harness. Android shows the same chip and
  actions.
- **Signing in** runs the harness's own login on Core (`GoogleAiPlanAccounts.startSignIn`), never
  Orb's own OAuth code: Core starts `opencode auth login …` or `pi auth login …` under a pty
  (`script` from util-linux) in a private directory, through the account's VPN exit, and answers
  Google's link. The user signs in with that account's Google account in their browser and pastes
  the address the browser ends on (`http://127.0.0.1:…?code=…&state=…`, which cannot load there).
  Core checks it belongs to this sign-in (same `state`), types it into the harness, and keeps what
  the harness wrote: Pi's `auth.json` entry or OpenCode's `auth export`, sealed in Core's
  encrypted store (`Managed.sealPlanLogin`, AES-256-GCM under Core's master key). The sign-in
  includes the harness's DPoP key. Google ends a sign-in after 7 days; the chip then says
  "sign in again".
- **State** (statuses and leases, no secret) lives in `google-ai-plan-accounts.json` in Core's
  data directory, owned by `OrbCore.GoogleAiPlanAccounts`. No API answer, state file or log line
  holds a sign-in or a lease token.

## Turns

When a turn uses a plan model in OpenCode or Pi, Core chooses the account
(`GoogleAiPlanAccounts.choose`, the `Orb.LaunchAdmission.chooseAccountDetailed` rule every
Antigravity turn follows): among the mission owner's Antigravity accounts in priority order, the
first whose sign-in for that harness is not waiting for a reconnect, not refused, not parked for
its monthly allowance, and whose VPN route can be had now. Pi requires an idle sign-in.
OpenCode missions may use the same sign-in concurrently. Each turn has its own lease.
When one turn refreshes the login, older copies cannot overwrite it. A sibling's monthly
refusal still counts, and its success cannot clear a refusal. A second queued dispatch
for the same mission waits for its grant without emitting a mission failure.
Core lends the sign-in for the turn on whatever machine runs
it, with the account's VPN exit (Core's account relay, which speaks HTTP `CONNECT` for OpenCode
and Pi besides SOCKS5 for `agy`). The harness talks to Google
(`generativelanguage.googleapis.com`) itself: plan models never go through Core's router.

| Where | Pi | OpenCode |
| --- | --- | --- |
| Core host | `PI_CODING_AGENT_DIR` per mission with an `auth.json` holding only the sign-in (`0600`) | private `XDG_*` directories per turn, sign-in imported (`auth import --standalone`) |
| Fleet node, managed VM | same, in the mission's Pi directory; `--provider google-ai-ultra` | `opencode-v2` (OpenCode 2.5.1, beside the default 1.x) put first on `PATH` as `opencode`, private directories, sign-in imported |
| This computer on Core accounts | `orb-locald` asks `/google-ai-plan-grant`, same files under its state directory | same, with this computer's OpenCode (>= 2.5.1) |

After the turn the harness's refreshed sign-in goes back to Core (`PUT
/api/google-ai-plan/turn-login`, authorised by the turn's lease token, sent in the body, never
in `argv`) and is removed from the machine. An OpenCode plan turn starts a fresh session each time
(the conversation so far arrives in the prompt), because OpenCode keeps sessions and sign-ins in
one database.

The turn's end decides the sign-in's state (`OrbBin.GoogleAiPlan.classify?`): monthly allowance
used parks both harnesses on the account until the reset Google names; sign in again and not eligible stop it until
a reconnect or Clear; success clears it. The next turn then picks another account. The plan is a
separate pool: nothing here touches Antigravity's Gemini or Claude & GPT quotas.

Plan models appear in the OpenCode and Pi pickers on Core, nodes, and this computer on Core
accounts, once an account the user may use has a sign-in for that harness (`GET
/api/google-ai-plan`, `models`), with Google's Unpaid Services notice: Google may log, review and
use those prompts and code to improve its products. After 9 January 2027 the models disappear and
any turn that names one is refused (`GoogleAiPlan.refusal?`).

## Risk

Google warns that using the plan through unlisted apps, unofficial plugins or proxies can cost an
account the feature. Orb uses only the official harnesses with their own sign-in and their own
requests to Google; it is not a proxy. Lending one sign-in to the harness on other machines (Core,
nodes, this computer) is still further from the intended single-machine use than signing in on
each machine. Thomas accepted that risk on 10 December 2026.

## What ops installs on Core

- `pi` >= 1.9.0 and OpenCode >= 2.5.1 on Core's `PATH`, as `opencode-v2` (preferred, so Core's
  default `opencode` can stay 1.x) or `opencode`. Core uses them for sign-ins and Core-host plan
  turns (`GoogleAiPlanAccounts.harnessBinary?`); without them the sign-in says what is missing.
- `script` (util-linux) for the sign-in's pty, and `curl` and `base64` on nodes for the write-back.
- Nodes get Pi 1.9.0 and `opencode-v2` from the declarative harness bundle
  (`NodeRelease.defaultCliBundleManifestJVal`) and the provisioning scripts.

## Known limits

- An OpenCode plan turn on a node or this computer has no Orb MCP tools (`sandboxed`): it runs
  with no Orb configuration, which is OpenCode 1.x's format.
- A sign-in made with another Google account than the Antigravity account's is not detected.
- The Gmail account's own VPN route also carries the sign-in on Core; an account on Direct signs
  in and runs from the machine's own address.

## Grant recovery and route identity

Core reads the clock again under the lending lock after the route probe.
A turn selected before the pilot cutoff cannot borrow a sign-in at or after
the cutoff. Remote completions must match the persisted job ID. A Core
host callback must match its local run generation before it can touch the
harness directory. A second grant for the same mission waits for that
directory to be released or the host lease to expire. Pi retains its session
directory between turns.

A busy or stale remote submission cannot replace a live job grant.
A definite rejection releases only that submission's grant. An ambiguous
POST retains it because the node may already be running. Reconciliation
releases a pending grant only after its exact job commits terminal evidence.
A missing job needs a node-specific 404 after the admission lease and 30 s
grace, or permanent loss under T8. An empty cancellation acknowledgement,
an unrelated job, or a request still in progress leaves the grant pending.
A probe that lost the race to attachment cannot retire the poller’s grant.
A retry requires
a matching live completion, and the continuation insert rechecks the
generation, active or pending status and remote job in the same statement.
Failed host imports and rejected starts remove temporary sign-in files.
Stopping a Core-host plan turn releases that generation’s grant after its
child is reaped, even if a stop fence suppressed the completion callback.
An older Stop cannot remove the replacement’s grant. This cleanup records
no provider outcome. A stop during setup leaves cleanup to the launcher.
The next successful grant also sweeps expired host grants, keeping Pi
sessions and retaining failed cleanups for another attempt.

On upgrade, drain active plan turns before switching Core. Leases from an
older Core without a job ID remain readable but a poller or host callback
cannot infer ownership by mission alone. An unmatched lease can block reuse
until expiry. Roll back only after draining active turns as well.

Reconnecting retires the prior leases for this account and harness,
including a reconnect in the same second. Host cleanup can still finish.
A retired turn cannot disable the replacement sign-in, and stale setup
cleanup cannot release the replacement lease. These guarantees assume
successful writes to the state and sealed stores.

If removing files fails at completion or cancellation, Core releases the
slot and keeps a cleanup obligation. Completion still records the eligible
outcome once. Cancellation records no outcome. Only reuse of the affected
directory is blocked, including under a different mission ID mapping to
that directory. A later grant retries cleanup.

A host import or export in progress keeps its directory across expiry.
The account lock is released while the external command runs. On return,
an expired or retired import is discarded before launch. This fence covers
the file operation, not a harness continuing past its turn deadline.

An explicit model must be in the plan catalog under the correct harness
namespace. The local daemon checks the returned mission, harness, model
and account before staging a grant. A transient failure such as a
disconnected socket, proxy challenge, burst limit or failed quota query
leaves the sign-in eligible. A confirmed monthly refusal or an explicit zero remaining percentage parks it. A refused quota query or partial usage report does not. A provider sign-in refusal marks it for reconnection.

`GoogleAiPlanAccountsTests.replacement_usable` proves recovery for any
previous state before the pilot deadline. `local_grant_identity` proves
one accepted response cannot identify two distinct normalized requests.
The Core and local daemon tests cover placement, receipt handling,
reconnection and delayed outcomes using synthetic data.

## Recovery after a rejected sign-in

Core owns the eligibility of each account and harness pair. The overview's
`available` field uses the same sign-in predicate as account selection.
A login in use, parked, expired or awaiting reconnection does not count.
The operator's account settings and route availability still apply. Gemini
and Claude quota counters cannot establish that an OpenCode or Pi login works.

Settle the lease before asking for another account. Never replay a stopped
turn or one with assistant output or possible side effects. On a remote OpenCode
monthly refusal, completed foreground built-in skill lookups and reads alone
allow a switch. A call without a result, unknown tool, write or partial text
blocks replay. The live accumulator and durable log must both agree.

The monthly allowance is shared across eligible third-party apps on the same
Google account. OpenCode and Pi have independent authentication. A monthly
refusal from either blocks selection and lending for both. Inference shows
this as the third quota row. Without a provider reset hint, 24 hours is the
next probe time only. Never infer a usage percentage from native Gemini usage.
A transfer after two skill results and a read should choose the next eligible
account while leaving an already exhausted account parked.
A successful switch hides the
intermediate failure. If Core refuses the next grant, preserve its reason in
the terminal event and receipt. Account names belong in the authorized
provider view, never in the mission error.

Regression trace from 18 December 2026: of seven accounts, three have no
OpenCode login and two already require reconnection. OpenCode rejects the
second account and then the reserve. The next grant reports that all four
configured accounts need to sign in again. Pi stays usable. Reconnecting
one OpenCode login makes exactly that login eligible again. The failed
mission remains stopped until the user retries it.


Core checks Google's read-only usage endpoint during provider upkeep with an
unexpired plan sign-in on the account’s route. It tries the sibling app if
the first has no usable reading. Missing data, including an omitted balance,
is unknown. Hide readings after ten minutes or at reset. Discard in-flight
readings if either login changes. The meter never refreshes credentials.
