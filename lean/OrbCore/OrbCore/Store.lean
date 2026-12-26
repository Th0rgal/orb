/-
  OrbCore.Store: Parameterized SQLite Mission, Transfer, Project, Privilege Lease, Ask &
  Idempotency Store (`0 import Lean`, `0 sorryAx`) for Wave 4 Core Gateway (`sandboxed-sh`).
  Opens existing `missions.db` / `projects.db` / `ask.db` / `idempotency_keys.db`
  in-place with WAL journaling and positional `?1..?N` bindings.
-/
import Std.Sync.Mutex
import Std.Data.HashMap
import LeanSys
import Orb.Kernel
import Orb.Lineage
import Orb.Lifecycle
import Orb.LifecycleEffectFence
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.Sqlite
import OrbNetLeaf.Crypto
import OrbCore.Spec
import OrbCore.MissionBoard

namespace OrbCore.Store

open LeanSys.Posix
open LeanSys.Auth
open Orb.Kernel
open Orb.Lifecycle
open OrbBin.Json
open OrbBin.PosixExt
open OrbBin.Sqlite
open OrbCore.Spec

export OrbBin.Sqlite (SqliteDb sqliteOpenRaw sqliteCloseRaw closeSqliteDb sqliteExecRaw sqliteQueryRowsRaw applyAdditiveAlters openSqliteDb)

@[extern "orb_core_epoch_sec"]
opaque coreEpochSec : IO UInt64

@[extern "orb_pbkdf2_sha256"]
opaque pbkdf2Sha256HexRaw (password : @& String) (salt : @& ByteArray) (iterations : UInt32) : IO String

@[extern "orb_sd_notify"]
opaque sdNotifyRaw (socketPath : @& String) (payload : @& String) : IO UInt32

/-- Conversation turn history entry (`pub history: Vec<MissionHistoryEntry>,` capability parity). -/
structure MissionHistoryEntry where
  role        : String
  content     : String
  thinking    : String := ""
  costCents   : UInt64 := 0
  createdAt   : String := ""
  deriving Repr, DecidableEq

/-- Persisted mission summary record (`history: Array MissionHistoryEntry` & `total_cost_cents`). -/
structure MissionRecord where
  id                : String
  title             : String
  status            : String
  backend           : String
  modelOverride     : String
  modelEffort       : String := ""
  workingDirectory  : String
  project           : String := ""
  folder            : String := ""
  placementRevision : UInt64 := 0
  parentMissionId   : String := ""
  createdAt         : String := ""
  metadataUpdatedAt : String := ""
  workspaceId       : String := "00000000-0000-0000-0000-000000000000"
  shortDescription  : String := ""
  updatedAt         : String
  totalCostCents    : UInt64 := 0
  authorityMode     : String := "writer"
  placementKind     : String := "managed"
  supersededById    : String := ""
  orphanedAt        : String := ""
  reservedDiskGib   : UInt64 := 0
  stateRevision     : UInt32 := 1
  ownerEpoch        : UInt64 := 1
  runGeneration     : UInt64 := 1
  nodeBootEpoch     : UInt64 := 1
  tagsJson          : String := "[]"
  track             : String := ""
  repo              : String := ""
  ownerUserId       : String := ""
  goalMode          : Bool := false
  goalObjective     : String := ""
  history           : Array MissionHistoryEntry := #[]
  deriving Repr, DecidableEq

/-- Authoritative terminal outcome receipt stored in `mission_terminal_evidence` (`SM-01`). -/
structure TerminalEvidenceRecord where
  missionId      : String
  terminalReason : String
  summary        : String := ""
  artifactRef    : String := ""
  verified       : Bool   := true
  recordedAt     : String
  deriving Repr, DecidableEq

/-- Durable effect outbox row (`effect_outbox`) gated by `Orb.Kernel.effectOutboxStep` (`R2-C`). -/
structure OutboxIntent where
  effectId      : String
  intentKind    : String
  payloadJson   : String
  attemptEpoch  : UInt64 := 1
  deriving Repr, DecidableEq

/-- Cross-DB two-phase track/repository lease reservation (`SM-08`). -/
structure DispatchLeaseRequest where
  reservationId     : String
  missionId         : String
  projectSlug       : String
  track             : String
  repo              : String := ""
  authorityMode     : String := "writer"
  reservedDiskGib   : UInt64 := 0
  freeDiskBytes     : UInt64 := 1099511627776
  bootEpoch         : UInt64 := 1
  nowAt             : String
  deriving Repr, DecidableEq

/-- Machine transfer state machine record (`machine_transfers`). -/
structure TransferRecord where
  id               : String
  missionId        : String
  requestKey       : String
  revision         : UInt64
  phase            : String
  destination      : String
  sourceRevision   : String
  sourceGeneration : UInt64
  generation       : UInt64
  createdAt        : String
  deriving Repr, DecidableEq

/-- Hardware-approved JIT privilege lease record (`privilege_leases`). -/
structure PrivilegeLeaseRecord where
  grantId          : String
  leaseToken       : String
  missionId        : String
  targetHost       : String
  scope            : String
  allowedUnitsJson : String := "[]"
  requireForceCmd  : Bool   := false
  biometricSigned  : Bool   := true
  revoked          : Bool   := false
  expiresAtEpoch   : UInt64
  leaseEpoch       : UInt64 := 0
  sessionScoped    : Bool   := true
  sessionId        : String := ""
  sessionExpiresAtEpoch : UInt64 := 0
  deriving Repr, DecidableEq

/-- Committed `mission_events` row queued in transaction order for ordered live dispatch. -/
structure PendingMissionEventNotice where
  missionId   : String
  seq         : UInt64
  eventType   : String
  payloadJson : String
  createdAt   : String

/-- Lock-protected FIFO queue and single-drainer state for committed `mission_events` notices. -/
structure MissionEventDispatchState where
  queue    : Array PendingMissionEventNotice := #[]
  draining : Bool := false

/-- Process-local diagnostics only. No prompts, keys, raw errors or routing decisions. -/
structure InferenceSample where
  mission : String
  generation : Nat
  request : String
  started : Nat
  output : Bool := false
  finished : Bool := false
  http : Nat := 0
  deriving Inhabited

/-- Core SQLite database bundle across `missions.db`, `projects.db`, `ask.db`, and `idempotency_keys.db`. -/
structure CoreStore where
  rootDir             : String
  bootEpoch           : UInt64 := 1
  missionsDb          : SqliteDb
  projectsDb          : SqliteDb
  askDb               : SqliteDb
  idempotencyDb       : SqliteDb
  closedRef           : IO.Ref Bool
  inference? : Option (Std.Mutex (Array InferenceSample)) := none
  eventListenersRef?  : Option (IO.Ref (Array (UInt64 × (String → UInt64 → String → String → String → IO Unit)))) := none
  eventDispatchState? : Option (Std.Mutex MissionEventDispatchState) := none

def transferSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS machine_transfers (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, request_key TEXT NOT NULL, revision INTEGER NOT NULL, phase TEXT NOT NULL, data TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(mission_id,request_key)); CREATE UNIQUE INDEX IF NOT EXISTS one_machine_transfer ON machine_transfers(mission_id) WHERE phase NOT IN ('activated','cancelled');"

def transferCleanupSql : String :=
  "BEGIN IMMEDIATE;\n" ++
  "CREATE TRIGGER IF NOT EXISTS cancel_machine_transfers_after_mission_delete\n" ++
  "AFTER DELETE ON missions\n" ++
  "BEGIN\n" ++
  "    UPDATE machine_transfers\n" ++
  "    SET phase = 'cancelled',\n" ++
  "        data = json_set(data, '$.phase', 'cancelled', '$.revision', revision + 1),\n" ++
  "        revision = revision + 1\n" ++
  "    WHERE mission_id = OLD.id AND phase NOT IN ('activated', 'cancelled');\n" ++
  "END;\n" ++
  "UPDATE machine_transfers\n" ++
  "SET phase = 'cancelled',\n" ++
  "    data = json_set(data, '$.phase', 'cancelled', '$.revision', revision + 1),\n" ++
  "    revision = revision + 1\n" ++
  "WHERE phase NOT IN ('activated', 'cancelled')\n" ++
  "  AND NOT EXISTS (SELECT 1 FROM missions WHERE missions.id = machine_transfers.mission_id);\n" ++
  "COMMIT;"

private def revokeMissionTethersSql : String :=
  "UPDATE mac_tether_requests SET state='revoked',lease_token='',revoked_at=unixepoch(),updated_at=unixepoch() " ++
  "WHERE mission_id=OLD.id AND session_scoped=1 AND state IN ('pending','approved'); " ++
  "UPDATE tether_lifecycle_epoch SET epoch=epoch+1 WHERE changes()>0;"

private def revokeMissionTethersOnStatusSql : String :=
  "UPDATE mac_tether_requests SET state='revoked',lease_token='',revoked_at=unixepoch(),updated_at=unixepoch() " ++
  "WHERE mission_id=OLD.id AND session_scoped=1 AND state IN ('pending','approved') " ++
  "AND NOT (state='pending' AND NEW.superseded_by_mission_id='' " ++
  "AND NEW.status IN ('completed','interrupted','paused','blocked') " ++
  "AND EXISTS(SELECT 1 FROM mission_continuations c WHERE c.mission_id=OLD.id " ++
  "AND c.job_id=mac_tether_requests.id AND c.trigger_kind='mac_tether_approval' AND c.phase=1)); " ++
  "UPDATE tether_lifecycle_epoch SET epoch=epoch+1 WHERE changes()>0;"

def remoteNodeJobsSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS remote_node_jobs (job_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL DEFAULT '', node_id TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'queued', payload_json TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');"

def missionsSchemaSql : String :=
  remoteNodeJobsSchemaSql ++
  "CREATE TABLE IF NOT EXISTS node_api_hangs(node_id TEXT PRIMARY KEY COLLATE NOCASE,incident_id TEXT NOT NULL,strikes INTEGER NOT NULL DEFAULT 1);" ++
  "CREATE TABLE IF NOT EXISTS missions (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'awaiting_user', backend TEXT NOT NULL DEFAULT 'codex', model_override TEXT, model_effort TEXT, working_directory TEXT NOT NULL DEFAULT '', project TEXT NOT NULL DEFAULT '', folder TEXT NOT NULL DEFAULT '', placement_revision INTEGER NOT NULL DEFAULT 0, parent_mission_id TEXT, created_at TEXT NOT NULL DEFAULT '', metadata_updated_at TEXT, short_description TEXT, github_pr TEXT, origin TEXT, origin_session_id TEXT, workspace_name TEXT, resumable INTEGER NOT NULL DEFAULT 0, requires_local_disk INTEGER NOT NULL DEFAULT 0, tags TEXT NOT NULL DEFAULT '[]', session_id TEXT, deferred_goal TEXT, goal_mode INTEGER NOT NULL DEFAULT 0, goal_objective TEXT NOT NULL DEFAULT '', workspace_id TEXT NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000', terminal_reason TEXT, updated_at TEXT NOT NULL DEFAULT '', opened_at TEXT, agent TEXT, config_profile TEXT, total_cost_cents INTEGER NOT NULL DEFAULT 0, history_json TEXT NOT NULL DEFAULT '[]', authority_mode TEXT NOT NULL DEFAULT 'writer' CHECK(authority_mode IN ('readonly','writer')), placement_kind TEXT NOT NULL DEFAULT 'managed', superseded_by_mission_id TEXT NOT NULL DEFAULT '', orphaned_at TEXT NOT NULL DEFAULT '', reserved_disk_gib INTEGER NOT NULL DEFAULT 0, state_revision INTEGER NOT NULL DEFAULT 1, owner_epoch INTEGER NOT NULL DEFAULT 1, run_generation INTEGER NOT NULL DEFAULT 1, node_boot_epoch INTEGER NOT NULL DEFAULT 1, track TEXT NOT NULL DEFAULT '', repo TEXT NOT NULL DEFAULT '', owner_user_id TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_handoff_jobs (" ++
  "source_id TEXT NOT NULL REFERENCES missions(id) ON DELETE CASCADE,id TEXT PRIMARY KEY," ++
  "successor_id TEXT NOT NULL REFERENCES missions(id) ON DELETE CASCADE,owner_id TEXT NOT NULL," ++
  "session_epoch INTEGER NOT NULL,revision INTEGER NOT NULL,generation INTEGER NOT NULL," ++
  "backend TEXT NOT NULL,model TEXT NOT NULL,effort TEXT NOT NULL,due INTEGER NOT NULL," ++
  "deadline INTEGER NOT NULL,attempts INTEGER NOT NULL DEFAULT 0," ++
  "from_fork INTEGER NOT NULL DEFAULT 0,failure_code INTEGER NOT NULL DEFAULT 0,failure_body TEXT NOT NULL DEFAULT '');" ++
  -- Preserve refused selections independently of the one live worker per source.
  "CREATE UNIQUE INDEX IF NOT EXISTS idx_handoff_selection ON mission_handoff_jobs(" ++
  "source_id,successor_id,owner_id,session_epoch,revision,generation,backend,model,effort);" ++
  "CREATE UNIQUE INDEX IF NOT EXISTS idx_handoff_active ON mission_handoff_jobs(source_id) WHERE failure_code=0;" ++
  "CREATE INDEX IF NOT EXISTS idx_handoff_pending ON mission_handoff_jobs(due) WHERE failure_code=0;" ++
  "CREATE TABLE IF NOT EXISTS mission_handoff_receipts (" ++
  "source_id TEXT PRIMARY KEY REFERENCES missions(id) ON DELETE CASCADE,successor_id TEXT NOT NULL," ++
  "request_revision INTEGER,request_generation INTEGER,committed_revision INTEGER NOT NULL,committed_generation INTEGER NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS users (id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE COLLATE NOCASE, password_hash TEXT NOT NULL, role TEXT NOT NULL CHECK(role IN ('admin','member')), unix_username TEXT UNIQUE, session_epoch INTEGER NOT NULL DEFAULT 1, disabled INTEGER NOT NULL DEFAULT 0, daily_spend_cap_cents INTEGER, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', password_seeded INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE TABLE IF NOT EXISTS auth_refresh_sessions (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, session_epoch INTEGER NOT NULL, token_sha256 TEXT NOT NULL, prev_token_sha256 TEXT NOT NULL DEFAULT '', rotated_at INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, last_used_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, client TEXT NOT NULL DEFAULT '', revoked_at INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE INDEX IF NOT EXISTS idx_auth_refresh_sessions_user ON auth_refresh_sessions(user_id);" ++
  "CREATE TABLE IF NOT EXISTS mission_shares (mission_id TEXT NOT NULL, user_id TEXT NOT NULL, role TEXT NOT NULL DEFAULT 'participant' CHECK(role IN ('participant')), granted_by TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '', PRIMARY KEY (mission_id, user_id));" ++
  "CREATE INDEX IF NOT EXISTS idx_mission_shares_user ON mission_shares(user_id);" ++
  "CREATE TABLE IF NOT EXISTS user_provider_prefs (user_id TEXT NOT NULL, provider_id TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, updated_at TEXT NOT NULL DEFAULT '', PRIMARY KEY (user_id, provider_id));" ++
  "CREATE TABLE IF NOT EXISTS user_daily_spend (user_id TEXT NOT NULL, utc_day TEXT NOT NULL, inference_cents INTEGER NOT NULL DEFAULT 0, compute_cents INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '', PRIMARY KEY (user_id, utc_day));" ++
  "CREATE TABLE IF NOT EXISTS mission_proxy_tokens (token_sha256 TEXT PRIMARY KEY, mission_id TEXT NOT NULL, owner_user_id TEXT NOT NULL, expires_at_epoch INTEGER NOT NULL, revoked INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE INDEX IF NOT EXISTS idx_mission_proxy_tokens_mission ON mission_proxy_tokens(mission_id);" ++
  "CREATE TABLE IF NOT EXISTS remote_proxy_leases (token_sha256 TEXT PRIMARY KEY REFERENCES mission_proxy_tokens(token_sha256) ON DELETE CASCADE, job_id TEXT NOT NULL, generation INTEGER NOT NULL, observed_epoch INTEGER NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS native_owner_enrollments (node_id TEXT PRIMARY KEY, owner_id TEXT NOT NULL, account_id TEXT NOT NULL, revision INTEGER NOT NULL CHECK(revision>0));" ++
  "CREATE TABLE IF NOT EXISTS native_antigravity_grants (token_sha256 TEXT PRIMARY KEY REFERENCES mission_proxy_tokens(token_sha256) ON DELETE CASCADE, job_id TEXT NOT NULL, account_id TEXT NOT NULL, model TEXT NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS native_shared_workspace_bindings (token_sha256 TEXT PRIMARY KEY REFERENCES native_antigravity_grants(token_sha256) ON DELETE CASCADE, node_id TEXT NOT NULL, route_generation INTEGER NOT NULL, route_kind TEXT NOT NULL DEFAULT 'vpn');" ++
  "CREATE TABLE IF NOT EXISTS native_goal_approvals (id TEXT PRIMARY KEY, mission TEXT NOT NULL REFERENCES missions(id) ON DELETE CASCADE, owner TEXT NOT NULL, job TEXT NOT NULL, input_digest TEXT NOT NULL, expires INTEGER NOT NULL, decision TEXT NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS native_shared_workspace_claims (job_id TEXT PRIMARY KEY, token_sha256 TEXT NOT NULL REFERENCES native_antigravity_grants(token_sha256) ON DELETE CASCADE);" ++
  "CREATE TABLE IF NOT EXISTS native_job_relay_bindings (token_sha256 TEXT PRIMARY KEY REFERENCES native_antigravity_grants(token_sha256) ON DELETE CASCADE, node_id TEXT NOT NULL, enrollment_revision INTEGER NOT NULL, route_generation INTEGER NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS workspaces (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', path TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'host', owner_user_id TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_terminal_evidence (mission_id TEXT PRIMARY KEY, terminal_reason TEXT NOT NULL DEFAULT '', summary TEXT NOT NULL DEFAULT '', artifact_ref TEXT NOT NULL DEFAULT '', verified INTEGER NOT NULL DEFAULT 1, evidence TEXT NOT NULL DEFAULT '{}', recorded_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS effect_outbox (effect_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, state_revision INTEGER NOT NULL, intent_kind TEXT NOT NULL, payload_json TEXT NOT NULL, phase INTEGER NOT NULL DEFAULT 0, delivered INTEGER NOT NULL DEFAULT 0, attempt_epoch INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS dispatch_lease_intents (reservation_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, project_slug TEXT NOT NULL, track TEXT NOT NULL, repo TEXT NOT NULL DEFAULT '', authority_mode TEXT NOT NULL DEFAULT 'writer', reserved_disk_gib INTEGER NOT NULL DEFAULT 0, phase TEXT NOT NULL DEFAULT 'preparing', boot_epoch INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS remote_log_offsets (job_id TEXT PRIMARY KEY, published_offset INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '', terminal_code TEXT NOT NULL DEFAULT '', answer_checkpoint TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_runs (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, generation INTEGER NOT NULL DEFAULT 1, execution_state TEXT NOT NULL DEFAULT 'terminal', owner_actor_id TEXT NOT NULL DEFAULT '', scope_unit TEXT, terminal_reason TEXT NOT NULL DEFAULT '', remote_job_id TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_remote_waits (mission_id TEXT PRIMARY KEY, node_id TEXT NOT NULL, failed_job_id TEXT NOT NULL, scheduled_origin_job_id TEXT NOT NULL DEFAULT '', retries INTEGER NOT NULL DEFAULT 0, max_retries INTEGER NOT NULL DEFAULT 10, replays INTEGER NOT NULL DEFAULT 0, deadline_epoch INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_events (id INTEGER PRIMARY KEY AUTOINCREMENT, mission_id TEXT NOT NULL, seq INTEGER NOT NULL DEFAULT 0, sequence INTEGER NOT NULL DEFAULT 0, event_type TEXT NOT NULL, payload TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL DEFAULT '', timestamp TEXT NOT NULL DEFAULT '', event_id TEXT, tool_call_id TEXT, tool_name TEXT, content TEXT, content_file TEXT, metadata TEXT);" ++
  "CREATE INDEX IF NOT EXISTS idx_missions_updated_at ON missions(updated_at DESC);" ++
  "CREATE TABLE IF NOT EXISTS cloud_executions (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, provider TEXT NOT NULL DEFAULT 'hermes', prompt TEXT NOT NULL DEFAULT '', response_text TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'pending', request_key TEXT, revision INTEGER NOT NULL DEFAULT 0, data TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS cloud_events (mission_id TEXT NOT NULL, run_id TEXT NOT NULL, event_id TEXT NOT NULL, kind TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(mission_id, run_id, event_id, kind));" ++
  "CREATE TABLE IF NOT EXISTS local_origins (mission_id TEXT PRIMARY KEY, origin TEXT NOT NULL, sequence INTEGER NOT NULL DEFAULT 0, terminal INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE TABLE IF NOT EXISTS remote_usage_receipts (mission_id TEXT NOT NULL, job_id TEXT NOT NULL, generation INTEGER NOT NULL, inp TEXT NOT NULL, outp TEXT NOT NULL, cached TEXT NOT NULL, conversation TEXT NOT NULL, PRIMARY KEY(mission_id,job_id,generation));" ++
  "CREATE TABLE IF NOT EXISTS agy_usage_cursor (owner TEXT NOT NULL, conversation TEXT NOT NULL, inp TEXT, outp TEXT, cached TEXT, PRIMARY KEY(owner,conversation));" ++
  "CREATE TABLE IF NOT EXISTS proxy_usage (id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp TEXT NOT NULL, model TEXT NOT NULL, input_tokens INTEGER NOT NULL DEFAULT 0, output_tokens INTEGER NOT NULL DEFAULT 0, cache_creation_tokens INTEGER NOT NULL DEFAULT 0, cache_read_tokens INTEGER NOT NULL DEFAULT 0, cost_cents INTEGER NOT NULL DEFAULT 0, provider TEXT, account_id TEXT, api_key_id TEXT, api_key_name TEXT, mission_id TEXT, caller_kind TEXT, purpose TEXT, reasoning_tokens INTEGER NOT NULL DEFAULT 0, account_bound INTEGER NOT NULL DEFAULT 0, owner_user_id TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS proxy_outcomes (id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp TEXT NOT NULL, chain_id TEXT NOT NULL, provider TEXT, account_id TEXT, model TEXT, status TEXT NOT NULL, http_status INTEGER, retries INTEGER NOT NULL DEFAULT 0, ttft_ms INTEGER, total_ms INTEGER, fallback_depth INTEGER NOT NULL DEFAULT 0, stream INTEGER NOT NULL DEFAULT 0, superseded INTEGER NOT NULL DEFAULT 0, mission_id TEXT NOT NULL DEFAULT '', owner_user_id TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS proxy_attempts (" ++
    "id INTEGER PRIMARY KEY, request_id TEXT NOT NULL, attempt_index INTEGER NOT NULL, timestamp TEXT NOT NULL, " ++
    "chain_id TEXT NOT NULL, mission_id TEXT NOT NULL, owner_user_id TEXT NOT NULL, provider TEXT NOT NULL, " ++
    "model TEXT NOT NULL, account_id TEXT NOT NULL, upstream_request_id TEXT NOT NULL, status TEXT NOT NULL, " ++
    "http_status INTEGER, head_ms INTEGER, first_output_ms INTEGER, total_ms INTEGER NOT NULL, stream INTEGER NOT NULL, keepalive_frames INTEGER NOT NULL);" ++
  "CREATE INDEX IF NOT EXISTS idx_proxy_attempts_owner ON proxy_attempts(owner_user_id,id);" ++
  -- Delete in batches to bound disk usage without a cleanup scan on each attempt.
  "CREATE TRIGGER IF NOT EXISTS prune_proxy_attempts AFTER INSERT ON proxy_attempts WHEN NEW.id % 256 = 0 " ++
    "BEGIN DELETE FROM proxy_attempts WHERE id <= NEW.id - 50000; END;" ++
  "CREATE TABLE IF NOT EXISTS usage_rollup_1m (bucket_unix_min INTEGER NOT NULL, pool_id TEXT NOT NULL, root_mission_id TEXT NOT NULL DEFAULT '', mission_id TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT '', total_tokens INTEGER NOT NULL DEFAULT 0, billable_tokens INTEGER NOT NULL DEFAULT 0, output_tokens INTEGER NOT NULL DEFAULT 0, request_count INTEGER NOT NULL DEFAULT 0, rate_limit_429_count INTEGER NOT NULL DEFAULT 0, est_cost_millicents INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(bucket_unix_min, pool_id, root_mission_id, mission_id, model));" ++
  "CREATE TABLE IF NOT EXISTS compute_rollup_1m (bucket_unix_min INTEGER NOT NULL, machine_class TEXT NOT NULL, node_id TEXT NOT NULL DEFAULT '', root_mission_id TEXT NOT NULL DEFAULT '', mission_id TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT '', vcpu_allocated REAL NOT NULL DEFAULT 0, vcpu_busy REAL NOT NULL DEFAULT 0, ram_gb_allocated REAL NOT NULL DEFAULT 0, cost_millicents INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(bucket_unix_min, machine_class, node_id, root_mission_id, mission_id, state));" ++
  "CREATE TABLE IF NOT EXISTS mission_orchestration_meta (mission_id TEXT PRIMARY KEY, root_mission_id TEXT NOT NULL DEFAULT '', role TEXT NOT NULL DEFAULT '', wave_label TEXT NOT NULL DEFAULT '', depends_on_json TEXT NOT NULL DEFAULT '[]', queued_at TEXT NOT NULL DEFAULT '', first_started_at TEXT NOT NULL DEFAULT '', completed_at TEXT NOT NULL DEFAULT '', active_run_ms INTEGER NOT NULL DEFAULT 0, estimated_duration_ms INTEGER NOT NULL DEFAULT 0, placement_node_id TEXT NOT NULL DEFAULT '', allocated_vcpu REAL NOT NULL DEFAULT 0, stall_kind TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_subagent_spans (mission_id TEXT NOT NULL, tool_call_id TEXT NOT NULL, root_mission_id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', role TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT '', started_at TEXT NOT NULL DEFAULT '', completed_at TEXT NOT NULL DEFAULT '', PRIMARY KEY(mission_id, tool_call_id));" ++
  "CREATE TABLE IF NOT EXISTS mission_search_docs (doc_id INTEGER PRIMARY KEY AUTOINCREMENT, doc_key TEXT NOT NULL UNIQUE, mission_id TEXT NOT NULL, locator TEXT NOT NULL, role TEXT NOT NULL, sequence INTEGER, event_id TEXT, timestamp TEXT NOT NULL, title_text TEXT NOT NULL DEFAULT '', body_text TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_automations (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, cron_expr TEXT NOT NULL, prompt TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, variables_used TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS model_routing_chains (id TEXT PRIMARY KEY, name TEXT NOT NULL, models_json TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS privilege_leases (grant_id TEXT PRIMARY KEY, lease_token TEXT NOT NULL UNIQUE, mission_id TEXT NOT NULL, target_host TEXT NOT NULL, scope TEXT NOT NULL, allowed_units_json TEXT NOT NULL DEFAULT '[]', require_force_cmd INTEGER NOT NULL DEFAULT 0, biometric_signed INTEGER NOT NULL DEFAULT 1, revoked INTEGER NOT NULL DEFAULT 0, expires_at_epoch INTEGER NOT NULL DEFAULT 0, lease_epoch INTEGER NOT NULL DEFAULT 0, session_scoped INTEGER NOT NULL DEFAULT 1, session_id TEXT NOT NULL DEFAULT '', session_expires_at INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE TABLE IF NOT EXISTS privilege_audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, grant_id TEXT NOT NULL, mission_id TEXT NOT NULL, target_host TEXT NOT NULL, executing_host TEXT NOT NULL, command TEXT NOT NULL, allowed INTEGER NOT NULL, created_at TEXT NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS core_boot_state (singleton_id INTEGER PRIMARY KEY CHECK(singleton_id = 1), boot_epoch INTEGER NOT NULL DEFAULT 0, bunker_state INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE TABLE IF NOT EXISTS legacy_state_migrations (name TEXT PRIMARY KEY, applied_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS remote_message_queue (sequence INTEGER PRIMARY KEY AUTOINCREMENT, user_id TEXT NOT NULL, message_id TEXT NOT NULL, mission_id TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'waiting', UNIQUE(user_id,message_id));" ++
  "CREATE INDEX IF NOT EXISTS remote_message_pending ON remote_message_queue(state,sequence);" ++
  "CREATE TABLE IF NOT EXISTS ai_providers (id TEXT PRIMARY KEY, provider_type TEXT NOT NULL, name TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, base_url TEXT NOT NULL DEFAULT '', api_key TEXT NOT NULL DEFAULT '', rpm_limit INTEGER, max_concurrency INTEGER, custom_models_json TEXT NOT NULL DEFAULT '[]', sort_order INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '', created_by_user_id TEXT NOT NULL DEFAULT '', cli_proxy_auth_file TEXT NOT NULL DEFAULT '', account_email TEXT NOT NULL DEFAULT '', reserve_only INTEGER NOT NULL DEFAULT 0, mistral_subscription INTEGER, mistral_usage_session TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS account_vpn_routes (account_id TEXT PRIMARY KEY, country TEXT NOT NULL, generation INTEGER NOT NULL DEFAULT 1 CHECK(generation > 0), preferred_server TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS account_cyber_access (account_id TEXT PRIMARY KEY, access TEXT NOT NULL CHECK(access IN ('daybreak','cvp')), source TEXT NOT NULL CHECK(source IN ('operator','detected')), updated_at TEXT NOT NULL DEFAULT '', reserved INTEGER NOT NULL DEFAULT 0, hardware_key_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS provider_audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id TEXT NOT NULL, role TEXT NOT NULL, action TEXT NOT NULL, provider_id TEXT NOT NULL, fields TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS deferred_message_batches (mission_id TEXT NOT NULL, batch_seq INTEGER NOT NULL, message_id TEXT NOT NULL, content TEXT NOT NULL, source TEXT NOT NULL DEFAULT '', unpacked INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT '', PRIMARY KEY(mission_id, batch_seq, message_id));" ++
  "CREATE UNIQUE INDEX IF NOT EXISTS deferred_message_batches_uuid ON deferred_message_batches(mission_id, message_id);" ++
  "CREATE TABLE IF NOT EXISTS queue_item_receipts (message_id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, phase INTEGER NOT NULL DEFAULT 0, claimed_generation INTEGER NOT NULL DEFAULT 0, claim_boot_epoch INTEGER NOT NULL DEFAULT 0, delivered_seq INTEGER NOT NULL DEFAULT 0, edit_revision INTEGER NOT NULL DEFAULT 0, content TEXT NOT NULL DEFAULT '', source TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS mission_continuations (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, run_generation INTEGER NOT NULL, phase INTEGER NOT NULL DEFAULT 1, due_epoch INTEGER NOT NULL DEFAULT 0, trigger_kind TEXT NOT NULL DEFAULT 'time', reason TEXT NOT NULL DEFAULT '', prompt TEXT NOT NULL DEFAULT '', request_id TEXT NOT NULL DEFAULT '', job_id TEXT NOT NULL DEFAULT '', dispatch_job_id TEXT NOT NULL DEFAULT '', scheduler_generation INTEGER, scheduler_prompt_after INTEGER, decision_payload TEXT NOT NULL DEFAULT '{}', decision_resolution TEXT NOT NULL DEFAULT '{}', dependency_owner TEXT NOT NULL DEFAULT '', source TEXT NOT NULL DEFAULT '', error TEXT NOT NULL DEFAULT '', recurrence TEXT NOT NULL DEFAULT '', stop_after_first INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', UNIQUE(mission_id, request_id));" ++
  "CREATE TABLE IF NOT EXISTS mission_supervision (mission_id TEXT PRIMARY KEY, bg_wait_arms INTEGER NOT NULL DEFAULT 0, stall_consecutive_arms INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TRIGGER IF NOT EXISTS revoke_shared_watch AFTER INSERT ON mission_shares BEGIN " ++
  "UPDATE mission_continuations SET phase=4,error='dependency_revoked' WHERE mission_id=NEW.mission_id " ++
  "AND phase=1 AND trigger_kind IN ('github_pending','dependency_ready'); END;" ++
  "CREATE TRIGGER IF NOT EXISTS revoke_transferred_watch AFTER UPDATE OF owner_user_id ON missions " ++
  "WHEN OLD.owner_user_id IS NOT NEW.owner_user_id BEGIN " ++
  "UPDATE mission_continuations SET phase=4,error='dependency_revoked' WHERE mission_id=NEW.id " ++
  "AND phase=1 AND trigger_kind IN ('github_pending','dependency_ready'); END;" ++
  "CREATE INDEX IF NOT EXISTS idx_pending_decision_due ON mission_continuations(due_epoch,id) WHERE phase=1 AND trigger_kind='decision_pending';" ++
  "CREATE TABLE IF NOT EXISTS mac_tether_requests (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL DEFAULT '', requester_label TEXT NOT NULL DEFAULT '', host_id TEXT NOT NULL DEFAULT '', is_managed_vm INTEGER NOT NULL DEFAULT 0, requested_scope TEXT NOT NULL DEFAULT 'sandbox_ssh', effective_scope TEXT NOT NULL DEFAULT '', effective_target TEXT NOT NULL DEFAULT 'sandbox', agent_ports_json TEXT NOT NULL DEFAULT '[]', mac_ports_json TEXT NOT NULL DEFAULT '[]', ttl_minutes INTEGER NOT NULL DEFAULT 60, session_scoped INTEGER NOT NULL DEFAULT 0, reason TEXT NOT NULL DEFAULT '', agent_wg_pubkey TEXT NOT NULL DEFAULT '', agent_kem_pubkey TEXT NOT NULL DEFAULT '', agent_sign_pubkey_hex TEXT NOT NULL DEFAULT '', agent_ssh_pubkey TEXT NOT NULL DEFAULT '', agent_direct_endpoint TEXT NOT NULL DEFAULT '', mac_wg_pubkey TEXT NOT NULL DEFAULT '', mac_kem_pubkey TEXT NOT NULL DEFAULT '', mac_direct_endpoint TEXT NOT NULL DEFAULT '', relay_endpoint TEXT NOT NULL DEFAULT '', sealed_psk_b64 TEXT NOT NULL DEFAULT '', overlay_ip TEXT NOT NULL DEFAULT '', lease_token TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'pending', deny_reason TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0, expires_at INTEGER NOT NULL DEFAULT 0, revoked_at INTEGER NOT NULL DEFAULT 0);" ++
  "CREATE INDEX IF NOT EXISTS idx_mac_tether_state ON mac_tether_requests(state, updated_at);" ++
  "CREATE INDEX IF NOT EXISTS idx_mac_tether_mission ON mac_tether_requests(mission_id, state);" ++
  "CREATE TABLE IF NOT EXISTS tether_lifecycle_epoch (id INTEGER PRIMARY KEY CHECK(id=1), epoch INTEGER NOT NULL);" ++
  "INSERT OR IGNORE INTO tether_lifecycle_epoch VALUES(1,0);" ++
  "DROP TRIGGER IF EXISTS tether_ends_with_session;" ++
  "CREATE TRIGGER tether_ends_with_session AFTER UPDATE OF status,superseded_by_mission_id ON missions " ++
  "WHEN (NEW.status<>OLD.status AND NEW.status IN ('completed','failed','cancelled','not_feasible','interrupted','blocked','paused','stopped','acknowledged','archived')) " ++
  "OR (NEW.superseded_by_mission_id<>'' AND NEW.superseded_by_mission_id<>OLD.superseded_by_mission_id) BEGIN " ++
  revokeMissionTethersOnStatusSql ++ " END;" ++
  "CREATE TRIGGER IF NOT EXISTS tether_ends_on_delete AFTER DELETE ON missions BEGIN " ++ revokeMissionTethersSql ++ " END;" ++
  "CREATE TABLE IF NOT EXISTS wg_relay_pairs (pair_id TEXT PRIMARY KEY, label TEXT NOT NULL DEFAULT '', peer_a_wg_pubkey TEXT NOT NULL, peer_b_wg_pubkey TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0);" ++
  transferSchemaSql ++ "\n" ++ transferCleanupSql

def projectsSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS projects (slug TEXT PRIMARY KEY NOT NULL, id TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', title TEXT, root_path TEXT NOT NULL DEFAULT '', objective TEXT, status TEXT NOT NULL DEFAULT 'active', mode TEXT, wait_ticks INTEGER NOT NULL DEFAULT 0, next_action TEXT, blocker TEXT, controller_cron_id TEXT, repository TEXT, color TEXT, skills TEXT, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS project_owners (slug TEXT PRIMARY KEY, owner_user_id TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE INDEX IF NOT EXISTS idx_project_owners_user ON project_owners(owner_user_id);" ++
  "CREATE TABLE IF NOT EXISTS project_grant (slug TEXT PRIMARY KEY, merge_authority TEXT, budget_per_tick TEXT, parallel_missions INTEGER, pause_reason TEXT, resume_condition TEXT, material_bar TEXT, autonomy_level TEXT, updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS project_track_leases (project_slug TEXT NOT NULL, track TEXT NOT NULL, reservation_id TEXT NOT NULL UNIQUE, mission_id TEXT NOT NULL, repo TEXT NOT NULL DEFAULT '', authority_mode TEXT NOT NULL DEFAULT 'writer', phase TEXT NOT NULL DEFAULT 'preparing', boot_epoch INTEGER NOT NULL DEFAULT 1, updated_at TEXT NOT NULL DEFAULT '', PRIMARY KEY(project_slug, track, mission_id));" ++
  "CREATE TABLE IF NOT EXISTS project_decisions (id TEXT PRIMARY KEY, slug TEXT NOT NULL DEFAULT '', at TEXT NOT NULL DEFAULT '', project_slug TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'pending', question TEXT NOT NULL DEFAULT '', rationale TEXT, answered INTEGER NOT NULL DEFAULT 0, kind TEXT, authority TEXT NOT NULL DEFAULT 'escalation', answer TEXT, answered_at TEXT, evidence TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS project_crons (slug TEXT NOT NULL, job_id TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT '', folder TEXT NOT NULL DEFAULT '', PRIMARY KEY(slug, job_id), UNIQUE(job_id));" ++
  "CREATE TABLE IF NOT EXISTS project_steers (id TEXT PRIMARY KEY NOT NULL, slug TEXT NOT NULL, body TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT '', consumed_at TEXT, origin TEXT NOT NULL DEFAULT 'orb');" ++
  "CREATE TABLE IF NOT EXISTS controller_archives (slug TEXT NOT NULL, job_id TEXT NOT NULL, PRIMARY KEY(slug, job_id));" ++
  "CREATE TABLE IF NOT EXISTS project_bindings (slug TEXT PRIMARY KEY NOT NULL, control_session_id TEXT NOT NULL, bound_at TEXT NOT NULL DEFAULT '', bound_by TEXT);" ++
  "CREATE TABLE IF NOT EXISTS mcp_actions_v1 (id TEXT PRIMARY KEY, owner TEXT NOT NULL DEFAULT '', scope TEXT NOT NULL, retry_key TEXT NOT NULL, fingerprint TEXT NOT NULL DEFAULT '', principal TEXT NOT NULL DEFAULT '', tool TEXT NOT NULL, arguments TEXT NOT NULL DEFAULT '{}', state TEXT NOT NULL DEFAULT 'succeeded', result TEXT, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', UNIQUE(scope, retry_key));"

def upsertProjectGrantSql : String :=
  "INSERT INTO project_grant (slug, merge_authority, budget_per_tick, parallel_missions, pause_reason, resume_condition, material_bar, autonomy_level, updated_at) " ++
  "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9) " ++
  "ON CONFLICT(slug) DO UPDATE SET " ++
  "merge_authority = COALESCE(excluded.merge_authority, project_grant.merge_authority), " ++
  "budget_per_tick = COALESCE(excluded.budget_per_tick, project_grant.budget_per_tick), " ++
  "parallel_missions = COALESCE(excluded.parallel_missions, project_grant.parallel_missions), " ++
  "pause_reason = COALESCE(excluded.pause_reason, project_grant.pause_reason), " ++
  "resume_condition = COALESCE(excluded.resume_condition, project_grant.resume_condition), " ++
  "material_bar = COALESCE(excluded.material_bar, project_grant.material_bar), " ++
  "autonomy_level = COALESCE(excluded.autonomy_level, project_grant.autonomy_level), " ++
  "updated_at = excluded.updated_at;"

def harnessContinuitySchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS harness_continuity (" ++
  "mission_id TEXT PRIMARY KEY, " ++
  "backend TEXT NOT NULL, " ++
  "session_generation INTEGER NOT NULL, " ++
  "session_id TEXT NOT NULL DEFAULT '', " ++
  "prompt_claim_id TEXT NOT NULL DEFAULT '', " ++
  "prompt_claim_phase TEXT NOT NULL DEFAULT 'none' CHECK(prompt_claim_phase IN ('none','claimed','delivered','uncertain')), " ++
  "tool_journal_json TEXT NOT NULL DEFAULT '[]', " ++
  "reconcile_required INTEGER NOT NULL DEFAULT 0, " ++
  "state_revision INTEGER NOT NULL DEFAULT 1, " ++
  "updated_at TEXT NOT NULL DEFAULT '');"

def harnessContinuityIndexSql : String :=
  "CREATE INDEX IF NOT EXISTS idx_harness_continuity_reconcile ON harness_continuity(reconcile_required, updated_at);"

def askSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS ask_requests (id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, question TEXT NOT NULL, answer TEXT, status TEXT NOT NULL DEFAULT 'pending', created_at TEXT NOT NULL DEFAULT '');" ++
  "CREATE TABLE IF NOT EXISTS inbox_state (user_id TEXT NOT NULL, entry_key TEXT NOT NULL, value_json TEXT NOT NULL, PRIMARY KEY(user_id, entry_key));" ++
  "CREATE TABLE IF NOT EXISTS inbox_state_revisions (user_id TEXT NOT NULL, entry_key TEXT NOT NULL, revision INTEGER NOT NULL, client_id TEXT NOT NULL, mutation_seq INTEGER NOT NULL, PRIMARY KEY(user_id, entry_key));" ++
  "CREATE TABLE IF NOT EXISTS inbox_digests (cache_key TEXT PRIMARY KEY, source_revision TEXT NOT NULL, digest_json TEXT NOT NULL);"

def askMidturnSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS main.operator_notes (" ++
  "note_id TEXT PRIMARY KEY, " ++
  "id TEXT NOT NULL DEFAULT '', " ++
  "mission_id TEXT NOT NULL, " ++
  "content TEXT NOT NULL DEFAULT '', " ++
  "body TEXT NOT NULL DEFAULT '', " ++
  "created_at_seq INTEGER NOT NULL DEFAULT 0, " ++
  "created_at_iso TEXT NOT NULL DEFAULT '', " ++
  "created_at TEXT NOT NULL DEFAULT '', " ++
  "delivery_tries INTEGER NOT NULL DEFAULT 0, " ++
  "flushed_at TEXT DEFAULT NULL);"

def askMidturnAdditiveAlters : Array String := #[
  "ALTER TABLE main.operator_notes ADD COLUMN note_id TEXT;",
  "ALTER TABLE main.operator_notes ADD COLUMN id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE main.operator_notes ADD COLUMN content TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE main.operator_notes ADD COLUMN body TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE main.operator_notes ADD COLUMN created_at_seq INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE main.operator_notes ADD COLUMN created_at_iso TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE main.operator_notes ADD COLUMN created_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE main.operator_notes ADD COLUMN delivery_tries INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE main.operator_notes ADD COLUMN flushed_at TEXT DEFAULT NULL;",
  "UPDATE main.operator_notes SET note_id = COALESCE(NULLIF(note_id,''), id) WHERE COALESCE(note_id,'') = '' AND COALESCE(id,'') <> '';",
  "UPDATE main.operator_notes SET id = COALESCE(NULLIF(id,''), note_id) WHERE COALESCE(id,'') = '' AND COALESCE(note_id,'') <> '';",
  "UPDATE main.operator_notes SET content = body WHERE COALESCE(content,'') = '' AND COALESCE(body,'') <> '';",
  "UPDATE main.operator_notes SET body = content WHERE COALESCE(body,'') = '' AND COALESCE(content,'') <> '';",
  "UPDATE main.operator_notes SET created_at_iso = created_at WHERE COALESCE(created_at_iso,'') = '' AND COALESCE(created_at,'') <> '';",
  "UPDATE main.operator_notes SET created_at = created_at_iso WHERE COALESCE(created_at,'') = '' AND COALESCE(created_at_iso,'') <> '';",
  "UPDATE main.operator_notes SET created_at_seq = rowid WHERE COALESCE(created_at_seq,0) = 0;"
]

def askMidturnPendingIndexSql : String :=
  "CREATE INDEX IF NOT EXISTS main.idx_operator_notes_pending ON operator_notes(mission_id, flushed_at, created_at_seq);"

def idempotencySchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS idempotency_keys (scope TEXT NOT NULL, request_key TEXT NOT NULL, response_json TEXT NOT NULL, status_code INTEGER NOT NULL DEFAULT 200, committed_oversize INTEGER NOT NULL DEFAULT 0, body_bytes INTEGER NOT NULL DEFAULT 0, phase TEXT NOT NULL DEFAULT 'committed', created_at TEXT NOT NULL DEFAULT '', PRIMARY KEY(scope, request_key));"

/-- Upgrade a legacy `custom` Infistar provider row in place to `provider_type = "infistar"`
    only when its host is strictly `https://infistar.ai` or `https://infistar.cc` (or empty with
    an Infistar name) and its label slug matches `infistar` (so custom rows with distinct direct
    route prefixes such as `"Infistar CN"` or lookalike hosts are never retyped). -/
def normalizeLegacyInfistarProvider (rawType rawName rawBaseUrl : String) : String × String :=
  let pType := rawType.trimAscii.toString
  let bTrim := rawBaseUrl.trimAscii.toString
  let lowBase := (bTrim.dropEndWhile (· == '/')).toString.toLower
  let lowName := rawName.trimAscii.toString.toLower
  let officialHost :=
    lowBase == "https://infistar.ai" || lowBase.startsWith "https://infistar.ai/" ||
    lowBase == "https://infistar.cc" || lowBase.startsWith "https://infistar.cc/"
  let allowedName :=
    lowName.isEmpty || lowName == "infistar" || lowName == "infistar key" ||
    lowName == "infistar.ai" || lowName == "infistar.cc"
  let emptyBaseNamedInfistar :=
    lowBase.isEmpty && (lowName == "infistar" || lowName == "infistar.ai" || lowName == "infistar.cc")
  if pType == "custom" && allowedName && (officialHost || emptyBaseNamedInfistar) then
    let normUrl :=
      if lowBase == "https://infistar.ai" || lowBase == "https://infistar.ai/v1" then ""
      else bTrim
    ("infistar", normUrl)
  else
    (pType, bTrim)

private def btwParentSql (tags : String) : String :=
  s!"(SELECT substr(value,12) FROM json_each(CASE WHEN json_valid({tags}) THEN {tags} ELSE '[]' END) " ++
  "WHERE type='text' AND value GLOB 'btw-parent:*' LIMIT 1)"

private def contextOrderSql :=
  "COALESCE(json_extract(payload,'$.epoch'),0) DESC,COALESCE(json_extract(payload,'$.revision'),seq) DESC,seq ASC"

private def contextFilterSql :=
  "event_type='context' AND CASE WHEN json_valid(payload) THEN " ++
  "json_type(payload,'$.used_tokens')='integer' AND json_extract(payload,'$.used_tokens')>=0 AND " ++
  "json_type(payload,'$.limit_tokens')='integer' AND json_extract(payload,'$.limit_tokens')>0 AND " ++
  "typeof(COALESCE(json_extract(payload,'$.epoch'),0))='integer' AND COALESCE(json_extract(payload,'$.epoch'),0)>=0 AND " ++
  "typeof(COALESCE(json_extract(payload,'$.revision'),seq))='integer' AND COALESCE(json_extract(payload,'$.revision'),seq)>=0 END"

/-- Owner statuses whose armed (`phase=1`) continuations can never fire again: the mission
    was acknowledged, archived, cancelled or failed. `completed` is not listed because a
    completed turn may still await a scheduled wake-up; only `remote_goal_complete` is final. -/
def deadContinuationOwnerStatusesSql : String :=
  "'acknowledged','archived','cancelled','canceled','failed','not_feasible','error','errored','timed_out','stopped'"

def missionsAdditiveAlters : Array String := #[
  -- docs/specs/btw-full-access.md. Beside `missions`, so a decision commits with the authority it changes.
  "CREATE TABLE IF NOT EXISTS full_access_requests(id TEXT PRIMARY KEY, mission_id TEXT NOT NULL, title TEXT NOT NULL, " ++
    "reason TEXT NOT NULL, status TEXT NOT NULL, created_at TEXT NOT NULL, decided_at TEXT NOT NULL DEFAULT '', revoked_at TEXT NOT NULL DEFAULT '');",
  "CREATE INDEX IF NOT EXISTS idx_full_access_mission ON full_access_requests(mission_id, status);",
  -- A stopped, cancelled or failed mission can be resumed; its unanswered request must not come back with it.
  "CREATE TRIGGER IF NOT EXISTS full_access_expires AFTER UPDATE OF status,superseded_by_mission_id ON missions " ++
    "WHEN NEW.status IN (" ++ deadContinuationOwnerStatusesSql ++ ") OR COALESCE(NEW.superseded_by_mission_id,'')<>'' " ++
    "OR (NEW.status='interrupted' AND NEW.terminal_reason IN ('hosted_stop','remote_goal_stopped')) BEGIN " ++
    "UPDATE full_access_requests SET status='expired' WHERE mission_id=NEW.id AND status='pending'; END;",
  "ALTER TABLE remote_node_jobs ADD COLUMN last_progress_epoch INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_node_jobs ADD COLUMN last_cpu_epoch INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE node_api_hangs ADD COLUMN strikes INTEGER NOT NULL DEFAULT 2;",
  "ALTER TABLE mission_continuations ADD COLUMN scheduler_generation INTEGER;",
  "ALTER TABLE mission_continuations ADD COLUMN scheduler_prompt_after INTEGER;",
  "ALTER TABLE mission_continuations ADD COLUMN dispatch_job_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_continuations ADD COLUMN decision_payload TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE mission_continuations ADD COLUMN decision_resolution TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE mission_continuations ADD COLUMN dependency_owner TEXT NOT NULL DEFAULT '';",
  -- NULL means "never set": the stock default applies (see `chainResponse`).
  "ALTER TABLE model_routing_chains ADD COLUMN is_default INTEGER;",
  "ALTER TABLE model_routing_chains ADD COLUMN strip_thinking INTEGER;",
  "ALTER TABLE model_routing_chains ADD COLUMN created_at TEXT;",
  "ALTER TABLE proxy_usage ADD COLUMN requested_model TEXT;",
  "ALTER TABLE proxy_usage ADD COLUMN owner_user_id TEXT NOT NULL DEFAULT '';",
  "CREATE INDEX IF NOT EXISTS idx_proxy_usage_owner ON proxy_usage(owner_user_id);",
  "ALTER TABLE proxy_outcomes ADD COLUMN requested_model TEXT;",
  "ALTER TABLE proxy_outcomes ADD COLUMN mission_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE proxy_outcomes ADD COLUMN owner_user_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE proxy_outcomes ADD COLUMN upstream_request_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE ai_providers ADD COLUMN cli_proxy_auth_file TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE ai_providers ADD COLUMN account_email TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE ai_providers ADD COLUMN mistral_subscription INTEGER;",
  "ALTER TABLE ai_providers ADD COLUMN mistral_usage_session TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE ai_providers ADD COLUMN reserve_only INTEGER NOT NULL DEFAULT 0;",
  "UPDATE ai_providers SET provider_type='infistar', " ++
    "base_url=CASE WHEN RTRIM(LOWER(TRIM(base_url)),'/') IN ('https://infistar.ai','https://infistar.ai/v1') THEN '' ELSE TRIM(base_url) END " ++
    "WHERE provider_type='custom' AND " ++
      "LOWER(TRIM(name)) IN ('','infistar','infistar key','infistar.ai','infistar.cc') AND (" ++
        "RTRIM(LOWER(TRIM(base_url)),'/') IN ('https://infistar.ai','https://infistar.cc') OR " ++
        "LOWER(TRIM(base_url)) LIKE 'https://infistar.ai/%' OR " ++
        "LOWER(TRIM(base_url)) LIKE 'https://infistar.cc/%' OR " ++
        "(LOWER(TRIM(name)) IN ('infistar','infistar.ai','infistar.cc') AND TRIM(base_url)=''));",
  "CREATE INDEX IF NOT EXISTS idx_proxy_outcomes_owner ON proxy_outcomes(owner_user_id);",
  "CREATE INDEX IF NOT EXISTS idx_proxy_outcomes_mission ON proxy_outcomes(mission_id);",
  "ALTER TABLE native_shared_workspace_bindings ADD COLUMN route_kind TEXT NOT NULL DEFAULT 'vpn';",
  "ALTER TABLE missions ADD COLUMN project TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN folder TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN placement_revision INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN parent_mission_id TEXT;",
  "CREATE INDEX IF NOT EXISTS idx_missions_parent ON missions(parent_mission_id);",
  "ALTER TABLE missions ADD COLUMN created_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN metadata_updated_at TEXT;",
  "ALTER TABLE missions ADD COLUMN short_description TEXT;",
  "ALTER TABLE missions ADD COLUMN github_pr TEXT;",
  "ALTER TABLE missions ADD COLUMN origin TEXT;",
  "ALTER TABLE missions ADD COLUMN origin_session_id TEXT;",
  "ALTER TABLE missions ADD COLUMN workspace_id TEXT NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000';",
  "ALTER TABLE missions ADD COLUMN workspace_name TEXT;",
  "ALTER TABLE missions ADD COLUMN agent TEXT;",
  "ALTER TABLE missions ADD COLUMN config_profile TEXT;",
  "ALTER TABLE missions ADD COLUMN session_id TEXT;",
  "ALTER TABLE missions ADD COLUMN requires_local_disk INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN resumable INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN opened_at TEXT;",
  "ALTER TABLE missions ADD COLUMN owner_user_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN history_json TEXT NOT NULL DEFAULT '[]';",
  "ALTER TABLE missions ADD COLUMN authority_mode TEXT NOT NULL DEFAULT 'writer';",
  "ALTER TABLE missions ADD COLUMN placement_kind TEXT NOT NULL DEFAULT 'managed';",
  "ALTER TABLE missions ADD COLUMN deferred_goal TEXT;",
  "ALTER TABLE missions ADD COLUMN goal_mode INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN goal_objective TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN terminal_reason TEXT;",
  "ALTER TABLE missions ADD COLUMN model_override TEXT;",
  "ALTER TABLE missions ADD COLUMN model_effort TEXT;",
  "ALTER TABLE missions ADD COLUMN tags TEXT NOT NULL DEFAULT '[]';",
  "ALTER TABLE missions ADD COLUMN total_cost_cents INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN superseded_by_mission_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN orphaned_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN reserved_disk_gib INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN state_revision INTEGER NOT NULL DEFAULT 1;",
  "ALTER TABLE missions ADD COLUMN owner_epoch INTEGER NOT NULL DEFAULT 1;",
  "ALTER TABLE missions ADD COLUMN run_generation INTEGER NOT NULL DEFAULT 1;",
  "ALTER TABLE missions ADD COLUMN node_boot_epoch INTEGER NOT NULL DEFAULT 1;",
  "ALTER TABLE missions ADD COLUMN track TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN repo TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN placement_job_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN scheduled_remote_job_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE missions ADD COLUMN deadline TEXT;",
  "ALTER TABLE missions ADD COLUMN not_before INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN resume_intent INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_log_offsets ADD COLUMN terminal_code TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE remote_log_offsets ADD COLUMN answer_checkpoint TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_runs ADD COLUMN id TEXT;",
  "ALTER TABLE mission_runs ADD COLUMN owner_actor_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_runs ADD COLUMN scope_unit TEXT;",
  "ALTER TABLE mission_runs ADD COLUMN terminal_reason TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_runs ADD COLUMN remote_job_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_runs ADD COLUMN updated_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_events ADD COLUMN seq INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE mission_events ADD COLUMN sequence INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE mission_events ADD COLUMN payload TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE mission_events ADD COLUMN created_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_events ADD COLUMN timestamp TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_events ADD COLUMN event_id TEXT;",
  "ALTER TABLE mission_events ADD COLUMN tool_call_id TEXT;",
  "ALTER TABLE mission_events ADD COLUMN tool_name TEXT;",
  "ALTER TABLE mission_events ADD COLUMN content TEXT;",
  "ALTER TABLE mission_events ADD COLUMN content_file TEXT;",
  "ALTER TABLE mission_events ADD COLUMN metadata TEXT;",
  "ALTER TABLE mission_terminal_evidence ADD COLUMN terminal_reason TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_terminal_evidence ADD COLUMN summary TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_terminal_evidence ADD COLUMN artifact_ref TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE mission_terminal_evidence ADD COLUMN verified INTEGER NOT NULL DEFAULT 1;",
  "ALTER TABLE mission_terminal_evidence ADD COLUMN evidence TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE cloud_executions ADD COLUMN id TEXT;",
  "ALTER TABLE cloud_executions ADD COLUMN provider TEXT NOT NULL DEFAULT 'hermes';",
  "ALTER TABLE cloud_executions ADD COLUMN prompt TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE cloud_executions ADD COLUMN response_text TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE cloud_executions ADD COLUMN status TEXT NOT NULL DEFAULT 'completed';",
  "ALTER TABLE cloud_executions ADD COLUMN created_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE cloud_executions ADD COLUMN updated_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE cloud_executions ADD COLUMN request_key TEXT;",
  "ALTER TABLE cloud_executions ADD COLUMN revision INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE cloud_executions ADD COLUMN data TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE ai_providers ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE ai_providers ADD COLUMN created_by_user_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE remote_message_queue ADD COLUMN phase INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN claimed_generation INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN claim_boot_epoch INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN delivered_seq INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE remote_message_queue ADD COLUMN edit_revision INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE mission_automations ADD COLUMN variables_used TEXT NOT NULL DEFAULT '{}';",
  "ALTER TABLE core_boot_state ADD COLUMN bunker_state INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE privilege_leases ADD COLUMN lease_epoch INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE privilege_leases ADD COLUMN session_scoped INTEGER NOT NULL DEFAULT 1;",
  "ALTER TABLE privilege_leases ADD COLUMN session_id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE privilege_leases ADD COLUMN session_expires_at INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE users ADD COLUMN password_seeded INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE missions ADD COLUMN owner_user_id TEXT NOT NULL DEFAULT '';",
  "CREATE INDEX IF NOT EXISTS idx_missions_owner ON missions(owner_user_id);",
  "CREATE INDEX IF NOT EXISTS idx_missions_project_folder ON missions(project, folder);",
  "CREATE INDEX IF NOT EXISTS idx_events_mission ON mission_events(mission_id, sequence);",
  "CREATE INDEX IF NOT EXISTS idx_current_bubble ON mission_events(mission_id,(CASE WHEN seq > 0 THEN seq ELSE COALESCE(sequence,0) END) DESC,id DESC) WHERE event_type IN ('user_message','text_delta','assistant_message','assistant_message_canonical');",
  "CREATE INDEX IF NOT EXISTS idx_mission_events_mission_seq ON mission_events(mission_id, seq) WHERE seq > 0;",
  "CREATE INDEX IF NOT EXISTS idx_mission_events_mission_type_seq ON mission_events(mission_id, event_type, seq) WHERE seq > 0;",
  "ALTER TABLE missions ADD COLUMN btw_parent TEXT;",
  "CREATE INDEX IF NOT EXISTS idx_active_btw ON missions(btw_parent,owner_user_id,updated_at DESC,id DESC) WHERE btw_parent IS NOT NULL AND status NOT IN ('acknowledged','archived','deleted');",
  "CREATE TRIGGER IF NOT EXISTS btw_insert AFTER INSERT ON missions WHEN instr(NEW.tags,'btw-parent:')>0 " ++
    s!"BEGIN UPDATE missions SET btw_parent={btwParentSql "NEW.tags"} WHERE id=NEW.id; END;",
  "CREATE TRIGGER IF NOT EXISTS btw_retag AFTER UPDATE OF tags ON missions WHEN OLD.tags IS NOT NEW.tags " ++
    s!"BEGIN UPDATE missions SET btw_parent={btwParentSql "NEW.tags"} WHERE id=NEW.id; END;",
  s!"UPDATE missions SET btw_parent={btwParentSql "missions.tags"} WHERE btw_parent IS NULL AND instr(tags,'btw-parent:')>0;",
  s!"CREATE INDEX IF NOT EXISTS idx_context_version ON mission_events(mission_id,{contextOrderSql}) WHERE {contextFilterSql};",
  "CREATE INDEX IF NOT EXISTS idx_missions_updated_at ON missions(updated_at DESC);",
  "CREATE INDEX IF NOT EXISTS idx_missions_project_updated ON missions(project, updated_at DESC);",
  "CREATE INDEX IF NOT EXISTS idx_cloud_executions_mission_id ON cloud_executions(mission_id);",
  "CREATE INDEX IF NOT EXISTS idx_cloud_executions_request_key ON cloud_executions(request_key);",
  "CREATE INDEX IF NOT EXISTS idx_proxy_usage_timestamp ON proxy_usage(timestamp);",
  "CREATE INDEX IF NOT EXISTS idx_proxy_usage_mission ON proxy_usage(mission_id);",
  "CREATE INDEX IF NOT EXISTS idx_proxy_outcomes_timestamp ON proxy_outcomes(timestamp);",
  -- Last authentication verdict of real proxied requests, per upstream account
  -- (`cliproxyapi:<type>` when CLIProxyAPI holds the login). A row means "rejected".
  "CREATE TABLE IF NOT EXISTS provider_auth_health (account_key TEXT PRIMARY KEY, code TEXT NOT NULL DEFAULT '', observed_at TEXT NOT NULL DEFAULT '');",
  -- An account kept for requests that need its Daybreak/CVP access (`docs/specs/subscription-cyber-access.md`).
  "ALTER TABLE account_cyber_access ADD COLUMN reserved INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE account_cyber_access ADD COLUMN hardware_key_at TEXT NOT NULL DEFAULT '';",
  "CREATE INDEX IF NOT EXISTS idx_mission_search_docs_mission ON mission_search_docs(mission_id);",
  "CREATE INDEX IF NOT EXISTS idx_mission_runs_mission ON mission_runs(mission_id);",
  "CREATE UNIQUE INDEX IF NOT EXISTS deferred_message_batches_uuid ON deferred_message_batches(mission_id, message_id);",
  "ALTER TABLE mission_handoff_jobs ADD COLUMN from_fork INTEGER NOT NULL DEFAULT 0;",
  "CREATE INDEX IF NOT EXISTS idx_transfer_queue ON remote_message_queue(mission_id,phase);",
  "CREATE INDEX IF NOT EXISTS idx_transfer_outbox ON effect_outbox(mission_id,delivered,phase);"
]

def projectsAdditiveAlters : Array String := #[
  "CREATE TABLE IF NOT EXISTS project_board(slug TEXT PRIMARY KEY, text TEXT NOT NULL, updated_at TEXT NOT NULL, updated_by_mission_id TEXT);",
  "ALTER TABLE projects ADD COLUMN controller_mission_id TEXT;",
  "ALTER TABLE projects ADD COLUMN slug TEXT;",
  "ALTER TABLE projects ADD COLUMN id TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE projects ADD COLUMN name TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE projects ADD COLUMN title TEXT;",
  "ALTER TABLE projects ADD COLUMN root_path TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE projects ADD COLUMN objective TEXT;",
  "ALTER TABLE projects ADD COLUMN status TEXT NOT NULL DEFAULT 'active';",
  "ALTER TABLE projects ADD COLUMN mode TEXT;",
  "ALTER TABLE projects ADD COLUMN wait_ticks INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE projects ADD COLUMN next_action TEXT;",
  "ALTER TABLE projects ADD COLUMN blocker TEXT;",
  "ALTER TABLE projects ADD COLUMN controller_cron_id TEXT;",
  "ALTER TABLE projects ADD COLUMN repository TEXT;",
  "ALTER TABLE projects ADD COLUMN color TEXT;",
  "ALTER TABLE projects ADD COLUMN skills TEXT;",
  "ALTER TABLE projects ADD COLUMN created_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE projects ADD COLUMN updated_at TEXT NOT NULL DEFAULT '';",
  "UPDATE projects SET slug = COALESCE(NULLIF(slug,''), id) WHERE COALESCE(slug,'') = '' AND COALESCE(id,'') <> '';",
  "UPDATE projects SET id = COALESCE(NULLIF(id,''), slug) WHERE COALESCE(id,'') = '' AND COALESCE(slug,'') <> '';",
  "UPDATE projects SET name = COALESCE(NULLIF(name,''), title, slug, id, '') WHERE COALESCE(name,'') = '';",
  "CREATE UNIQUE INDEX IF NOT EXISTS idx_projects_id_compat ON projects(id) WHERE id IS NOT NULL AND id <> '';",
  "CREATE UNIQUE INDEX IF NOT EXISTS idx_projects_slug_compat ON projects(slug) WHERE slug IS NOT NULL AND slug <> '';",
  "ALTER TABLE project_grant ADD COLUMN updated_at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE project_grant ADD COLUMN autonomy_level TEXT;",
  "ALTER TABLE project_decisions ADD COLUMN id TEXT;",
  "ALTER TABLE project_decisions ADD COLUMN slug TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE project_decisions ADD COLUMN at TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE project_decisions ADD COLUMN project_slug TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE project_decisions ADD COLUMN status TEXT NOT NULL DEFAULT 'pending';",
  "ALTER TABLE project_decisions ADD COLUMN question TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE project_decisions ADD COLUMN rationale TEXT;",
  "ALTER TABLE project_decisions ADD COLUMN answered INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE project_decisions ADD COLUMN kind TEXT;",
  "ALTER TABLE project_decisions ADD COLUMN authority TEXT NOT NULL DEFAULT 'escalation';",
  "ALTER TABLE project_decisions ADD COLUMN answer TEXT;",
  "ALTER TABLE project_decisions ADD COLUMN answered_at TEXT;",
  "ALTER TABLE project_decisions ADD COLUMN evidence TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE project_decisions ADD COLUMN updated_at TEXT NOT NULL DEFAULT '';",
  "UPDATE project_decisions SET id = slug || ':' || at WHERE COALESCE(id,'') = '' AND COALESCE(slug,'') <> '';",
  "UPDATE project_decisions SET project_slug = slug WHERE COALESCE(project_slug,'') = '' AND COALESCE(slug,'') <> '';",
  "UPDATE project_decisions SET slug = project_slug WHERE COALESCE(slug,'') = '' AND COALESCE(project_slug,'') <> '';",
  "UPDATE project_decisions SET updated_at = COALESCE(NULLIF(updated_at,''), answered_at, at, '') WHERE COALESCE(updated_at,'') = '';",
  "UPDATE project_decisions SET at = COALESCE(NULLIF(at,''), updated_at, id) WHERE COALESCE(at,'') = '';",
  "UPDATE project_decisions SET status = CASE WHEN answered <> 0 THEN 'answered' ELSE 'pending' END WHERE COALESCE(status,'') = '';",
  "CREATE UNIQUE INDEX IF NOT EXISTS idx_project_decisions_id ON project_decisions(id);",
  "ALTER TABLE project_crons ADD COLUMN folder TEXT NOT NULL DEFAULT '';",
  "CREATE TABLE IF NOT EXISTS context_entries (project_slug TEXT NOT NULL, path TEXT NOT NULL, content_hash TEXT NOT NULL DEFAULT '', directory INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, source TEXT NOT NULL DEFAULT '', PRIMARY KEY(project_slug, path));",
  "CREATE TABLE IF NOT EXISTS context_conflicts (id TEXT PRIMARY KEY, project_slug TEXT NOT NULL, path TEXT NOT NULL, base_revision INTEGER NOT NULL DEFAULT 0, base_present INTEGER NOT NULL DEFAULT 0, content_hash TEXT NOT NULL DEFAULT '', directory INTEGER NOT NULL DEFAULT 0, delete_flag INTEGER NOT NULL DEFAULT 0, source TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '');",
  "ALTER TABLE context_entries ADD COLUMN source TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE context_conflicts ADD COLUMN base_present INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE context_conflicts ADD COLUMN content_hash TEXT NOT NULL DEFAULT '';",
  "ALTER TABLE context_conflicts ADD COLUMN directory INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE context_conflicts ADD COLUMN delete_flag INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE context_conflicts ADD COLUMN source TEXT NOT NULL DEFAULT '';",
  "CREATE TABLE IF NOT EXISTS mcp_actions_v1 (id TEXT PRIMARY KEY, owner TEXT NOT NULL DEFAULT '', scope TEXT NOT NULL, retry_key TEXT NOT NULL, fingerprint TEXT NOT NULL DEFAULT '', principal TEXT NOT NULL DEFAULT '', tool TEXT NOT NULL, arguments TEXT NOT NULL DEFAULT '{}', state TEXT NOT NULL DEFAULT 'succeeded', result TEXT, created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', UNIQUE(scope, retry_key));"
]

def idempotencyAdditiveAlters : Array String := #[
  "ALTER TABLE idempotency_keys ADD COLUMN status_code INTEGER NOT NULL DEFAULT 200;",
  "ALTER TABLE idempotency_keys ADD COLUMN committed_oversize INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE idempotency_keys ADD COLUMN body_bytes INTEGER NOT NULL DEFAULT 0;",
  "ALTER TABLE idempotency_keys ADD COLUMN phase TEXT NOT NULL DEFAULT 'committed';"
]

private def hexNibble (n : Nat) : Char :=
  let v := n % 16
  if v < 10 then Char.ofNat (48 + v) else Char.ofNat (87 + v)

/-- Complete RFC 8259 JSON string escaper (escapes quotes, backslashes, and all `U+0000..U+001F`). -/
def jsonEscape (s : String) : String := Id.run do
  let mut out := "\""
  for ch in s.toList do
    let code := ch.toNat
    if ch == '"' then out := out ++ "\\\""
    else if ch == '\\' then out := out ++ "\\\\"
    else if ch == '\n' then out := out ++ "\\n"
    else if ch == '\r' then out := out ++ "\\r"
    else if ch == '\t' then out := out ++ "\\t"
    else if code == 8 then out := out ++ "\\b"
    else if code == 12 then out := out ++ "\\f"
    else if code < 0x20 then
      out := out ++ "\\u00" ++ String.singleton (hexNibble (code / 16)) ++ String.singleton (hexNibble (code % 16))
    else out := out.push ch
  return out ++ "\""

/-- Maximum per-mission/job reserved scratch disk budget (`512 GiB`, matching API schema ceiling). -/
def maxReservedDiskGib : UInt64 := 512

/-- Parse existing `missions.tags` JSON array so custom non-system tags survive authority/lease updates. -/
def parseStringJsonArray (raw : String) : Array String :=
  match OrbBin.Json.parse raw with
  | .ok (.arr xs) => xs.filterMap (fun v => match v with | .str s => some s | _ => none)
  | _ => #[]

/-- Extract parent mission ID from a `"btw-parent:<id>"` tag in `missions.tags` JSON. -/
def extractBtwParentIdFromTagsJson? (tagsJson : String) : Option String :=
  (parseStringJsonArray tagsJson).findSome? fun t =>
    if t.startsWith "btw-parent:" then
      let pid := (t.drop 11).toString.trimAscii.toString
      if pid.isEmpty then none else some pid
    else none

/-- Read-compatibility `tags` JSON array projection from typed `missions` columns (`SM-02`, `R2-B`). -/
def projectCompatibilityTagsJson
    (authorityMode placementKind supersededById orphanedAt : String)
    (reservedDiskGib : UInt64)
    (extraTags : Array String := #[]) : String := Id.run do
  let filtered := extraTags.filter fun t =>
    t != "pr-writer" && t != "pr-readonly" &&
    !t.startsWith "placement:" && !t.startsWith "superseded_by:" &&
    t != "orphaned" && !t.startsWith "disk-gib:"
  let mut out : Array String := #[]
  out := out.push (if authorityMode == "readonly" then "pr-readonly" else "pr-writer")
  if !placementKind.isEmpty then
    out := out.push s!"placement:{placementKind}"
  if !supersededById.isEmpty then
    out := out.push s!"superseded_by:{supersededById}"
  if !orphanedAt.isEmpty then
    out := out.push "orphaned"
  if reservedDiskGib > 0 then
    out := out.push s!"disk-gib:{reservedDiskGib}"
  for t in filtered do
    if !out.contains t then
      out := out.push t
  return "[" ++ String.intercalate "," (out.toList.map jsonEscape) ++ "]"

/-- Reconcile `dispatch_lease_intents` (`missions.db`) and `project_track_leases` (`projects.db`)
    deterministically on startup (`SM-08`), rolling back uncommitted `preparing` / `rejected` rows
    and clearing stale-boot leases without relying on ambient process mutexes or 6h TTL expiry. -/
def recoverDispatchLeases (mDb pDb : SqliteDb) (bootEpoch : UInt64 := 1) : IO (Except String Unit) := do
  let bootStr := s!"{bootEpoch}"
  let intentRows ← mDb.mu.atomically <|
    sqliteQueryRowsRaw mDb.handle
      "SELECT reservation_id,mission_id,project_slug,track,phase,boot_epoch,reserved_disk_gib FROM dispatch_lease_intents WHERE phase IN ('preparing','rejected') OR (phase='active' AND boot_epoch<>?1) OR (phase NOT IN ('rolled_back','released') AND NOT EXISTS (SELECT 1 FROM missions m WHERE m.id = dispatch_lease_intents.mission_id));"
      #[bootStr]
  let .ok rs := intentRows
    | return .error (match intentRows with | .error e => e | .ok _ => "lease_recovery_query_failed")
  for i in [1:rs.size] do
    let r := rs[i]!
    let rid := (r[0]?).getD ""
    let mid := (r[1]?).getD ""
    let phase := (r[4]?).getD "preparing"
    let recPhase : UInt8 := if phase == "preparing" || phase == "rejected" then 1 else 2
    let admWord := Orb.Kernel.admissionStep recPhase 0 0 0 0
    let mustRollback := ((admWord >>> 8) &&& 0xFF) == 1 || ((admWord >>> 16) &&& 0xFF) == 1
    if mustRollback then
      let pDel ← pDb.mu.atomically <|
        sqliteQueryRowsRaw pDb.handle
          "DELETE FROM project_track_leases WHERE reservation_id=?1;" #[rid]
      if let .error e := pDel then return .error e
      let mUpd ← mDb.mu.atomically <|
        sqliteQueryRowsRaw mDb.handle
          "UPDATE dispatch_lease_intents SET phase='rolled_back' WHERE reservation_id=?1;" #[rid]
      if let .error e := mUpd then return .error e
      let mTagRows ← mDb.mu.atomically <|
        sqliteQueryRowsRaw mDb.handle
          "SELECT authority_mode,placement_kind,superseded_by_mission_id,orphaned_at,tags,reserved_disk_gib FROM missions WHERE id=?1;" #[mid]
      if let .ok mtrs := mTagRows then
        if mtrs.size > 1 && (((mtrs[1]![5]?).bind String.toNat?).getD 0) > 0 then
          let am := (mtrs[1]![0]?).getD "writer"
          let pk := (mtrs[1]![1]?).getD "managed"
          let sb := (mtrs[1]![2]?).getD ""
          let oa := (mtrs[1]![3]?).getD ""
          let ex := parseStringJsonArray ((mtrs[1]![4]?).getD "[]")
          let nextTags := projectCompatibilityTagsJson am pk sb oa 0 ex
          let diskRel ← mDb.mu.atomically <|
            sqliteQueryRowsRaw mDb.handle
              "UPDATE missions SET reserved_disk_gib=0, tags=?2, state_revision=state_revision+1 WHERE id=?1 AND reserved_disk_gib>0;" #[mid, nextTags]
          if let .error e := diskRel then return .error e
  let orphanProjs ← pDb.mu.atomically <|
    sqliteQueryRowsRaw pDb.handle
      "SELECT reservation_id,phase,boot_epoch FROM project_track_leases;"
      #[]
  let .ok ors := orphanProjs
    | return .error (match orphanProjs with | .error e => e | .ok _ => "project_lease_recovery_failed")
  for i in [1:ors.size] do
    let rid := (ors[i]![0]?).getD ""
    let projPhase := (ors[i]![1]?).getD ""
    let chk ← mDb.mu.atomically <|
      sqliteQueryRowsRaw mDb.handle
        "SELECT d.phase,d.boot_epoch,CASE WHEN EXISTS (SELECT 1 FROM missions m WHERE m.id=d.mission_id) THEN '1' ELSE '0' END FROM dispatch_lease_intents d WHERE d.reservation_id=?1;" #[rid]
    let intentPhase := match chk with | .ok crs => (crs[1]?.bind (·[0]?)).getD "" | .error _ => ""
    let intentBoot := match chk with | .ok crs => (crs[1]?.bind (·[1]?)).getD "" | .error _ => ""
    let missionExists := match chk with | .ok crs => ((crs[1]?.bind (·[2]?)).getD "0") == "1" | .error _ => false
    if intentPhase == "active" && intentBoot == bootStr && missionExists then
      if projPhase != "active" then
        let pProm ← pDb.mu.atomically <|
          sqliteQueryRowsRaw pDb.handle
            "UPDATE project_track_leases SET phase='active',boot_epoch=?2 WHERE reservation_id=?1;" #[rid, bootStr]
        if let .error e := pProm then return .error e
    else
      let pDel ← pDb.mu.atomically <|
        sqliteQueryRowsRaw pDb.handle "DELETE FROM project_track_leases WHERE reservation_id=?1;" #[rid]
      if let .error e := pDel then return .error e
  return .ok ()

private def hasStoreRawTrailerMarker (s : String) : Bool :=
  (s.splitOn "<!-- sandboxed:messages:v1:").length > 1

private def stripStoreDeferredTrailer (goal : String) : String × Option String :=
  let nlMarker := "\n<!-- sandboxed:messages:v1:"
  let nlParts := goal.splitOn nlMarker
  if nlParts.length ≥ 2 && (nlParts.getLast!).endsWith " -->" then
    let head := String.intercalate nlMarker (nlParts.dropLast)
    let b64 := ((nlParts.getLast!).dropEnd 4).toString
    (head, some b64)
  else
    let marker := "<!-- sandboxed:messages:v1:"
    let parts := goal.splitOn marker
    if parts.length < 2 then
      (goal, none)
    else
      let head := String.intercalate marker (parts.dropLast)
      let tail := parts.getLast!
      if tail.endsWith " -->" then
        let b64 := (tail.dropEnd 4).toString
        (head, some b64)
      else
        (goal, none)

private def isStoreCanonicalUuid (s : String) : Bool :=
  (parseUuidCanonical? s) == some s.toLower

private def parseStoreDeferredBatch? (b64 : String) : Except String (Array (String × String)) := do
  let some bytes := base64Decode? b64 | throw "deferred_batch_b64"
  let some txt := String.fromUTF8? bytes | throw "deferred_batch_utf8"
  let .ok jv := OrbBin.Json.parse txt | throw "deferred_batch_json"
  let some arr := jv.fieldArr? "messages" | throw "deferred_batch_messages"
  if arr.isEmpty then throw "deferred_batch_empty"
  let mut out : Array (String × String) := #[]
  let mut seen : Array String := #[]
  for item in arr do
    let some pair := item.asArr? | throw "deferred_batch_pair"
    if pair.size < 2 then throw "deferred_batch_pair"
    let some mid := pair[0]!.asStr? | throw "deferred_batch_id"
    let some content := pair[1]!.asStr? | throw "deferred_batch_content"
    let canon := mid.trimAscii.toString.toLower
    if !isStoreCanonicalUuid canon then throw "deferred_batch_uuid"
    if content.trimAscii.toString.isEmpty then throw "deferred_batch_content"
    if hasStoreRawTrailerMarker content then throw "deferred_batch_nested_trailer"
    if seen.any (· == canon) then throw "deferred_batch_dup"
    seen := seen.push canon
    out := out.push (canon, content)
  return out

private def extractStoreDeferredTrailerStrict (raw : String) : Except String (String × Option (Array (String × String))) := do
  let (plain, b64?) := stripStoreDeferredTrailer raw
  match b64? with
  | none =>
    if hasStoreRawTrailerMarker raw then
      throw "deferred_batch_unterminated"
    return (raw, none)
  | some b64 =>
    if hasStoreRawTrailerMarker plain then
      throw "deferred_batch_multiple"
    let msgs ← parseStoreDeferredBatch? b64
    return (plain, some msgs)

/-- Reconcile missions stranded in transitional `status = 'pending'` whose latest `mission_runs`
    row ended with `terminal_reason = 'remote_dispatch_failed'` (or whose mission row already carries
    a `remote_dispatch_failed` / `usage_limit_wait` / `node_maintenance_wait` pre-dispatch snapshot)
    and that have zero non-terminal runs and no `deferred_goal`, gated by `Orb.Kernel.remoteReplayStep 1` (`262`). -/
def reconcileStrandedPendingMissions (mDb : SqliteDb) (nowAt : String := "startup") : IO (Except String Nat) :=
  mDb.mu.atomically do
    if let .error e ← sqliteExecRaw mDb.handle "BEGIN IMMEDIATE;" then
      return .error s!"stranded_pending_begin_failed:{e}"
    let q ← sqliteQueryRowsRaw mDb.handle
      ("SELECT m.id, m.placement_kind, COALESCE(m.deferred_goal,''), COALESCE(m.terminal_reason,''), " ++
       "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal'), " ++
       "COALESCE((SELECT r2.terminal_reason FROM mission_runs r2 WHERE r2.mission_id=m.id ORDER BY r2.generation DESC, r2.rowid DESC LIMIT 1),'') " ++
       "FROM missions m WHERE m.status='pending';") #[]
    match q with
    | .error qe =>
      discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
      return .error s!"stranded_pending_select_failed:{qe}"
    | .ok rows =>
      let mut healed : Nat := 0
      for i in [1:rows.size] do
        let r := rows[i]!
        let mid := (r[0]?).getD ""
        let pKind := (r[1]?).getD "managed"
        let defGoal := ((r[2]?).getD "").trimAscii.toString
        let mReason := (r[3]?).getD ""
        let liveCnt := ((r[4]?.bind String.toNat?).getD 0)
        let latestRunReason := (r[5]?).getD ""
        let notClientPlaced : UInt8 := if pKind == "client" then 0 else 1
        let hasActiveOrDeferred : UInt8 := if liveCnt > 0 || !defGoal.isEmpty then 1 else 0
        let reasonFailed : UInt8 :=
          if latestRunReason == "remote_dispatch_failed" ||
             mReason == "remote_dispatch_failed" ||
             mReason == "usage_limit_wait" ||
             mReason == "node_maintenance_wait" then 1 else 0
        let verdict := Orb.Kernel.remoteReplayStep 1 1 notClientPlaced 1 reasonFailed hasActiveOrDeferred 0 0 0
        if verdict == 262 then
          let restoredReason :=
            if mReason == "usage_limit_wait" || mReason == "node_maintenance_wait" then mReason
            else "remote_dispatch_failed"
          let nextStatus := if restoredReason == "usage_limit_wait" then "waiting_rate_limit" else "interrupted"
          let upd ← sqliteQueryRowsRaw mDb.handle
            "UPDATE missions SET status=?2,terminal_reason=?3,resume_intent=CASE WHEN ?2='waiting_rate_limit' THEN 1 ELSE resume_intent END,state_revision=state_revision+1,updated_at=CASE WHEN ?4='' THEN updated_at ELSE ?4 END WHERE id=?1 AND status='pending';"
            #[mid, nextStatus, restoredReason, nowAt]
          if let .error ue := upd then
            discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
            return .error s!"stranded_pending_update_failed:{ue}"
          healed := healed + 1
      if let .error ce ← sqliteExecRaw mDb.handle "COMMIT;" then
        discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
        return .error s!"stranded_pending_commit_failed:{ce}"
      return .ok healed

def runStartupAndHealthReconcile (mDb : SqliteDb) (bootEpoch : UInt64) (nowAt : String := "startup") : IO (Except String Nat) := do
  match ← reconcileStrandedPendingMissions mDb nowAt with
  | .error e => return .error e
  | .ok healedPending =>
    mDb.mu.atomically do
      if let .error e ← sqliteExecRaw mDb.handle "BEGIN IMMEDIATE;" then
        return .error s!"shared_reconcile_begin_failed:{e}"
      let q ← sqliteQueryRowsRaw mDb.handle
        ("SELECT m.id,m.status,m.placement_kind,m.node_boot_epoch,m.orphaned_at," ++
         "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal')," ++
         "EXISTS(SELECT 1 FROM mission_events ev WHERE ev.mission_id=m.id LIMIT 1)," ++
         "(SELECT COUNT(*) FROM mission_continuations c WHERE c.mission_id=m.id AND c.phase=1)," ++
         "COALESCE(m.deferred_goal,'') FROM missions m " ++
         "WHERE m.status IN ('active','awaiting_user','interrupted','waiting_background') " ++
         "   OR m.deferred_goal LIKE '%<!-- sandboxed:messages:v1:%';") #[]
      match q with
      | .error qe =>
        discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
        return .error s!"shared_reconcile_select_failed:{qe}"
      | .ok rows =>
        let mut extra : Nat := 0
        for i in [1:rows.size] do
          let r := rows[i]!
          let mid := (r[0]?).getD ""
          let status := (r[1]?).getD ""
          let pKind := (r[2]?).getD "managed"
          let rowBoot := ((r[3]?.bind String.toNat?).getD 1).toUInt64
          let orphAt := (r[4]?).getD ""
          let liveCnt := ((r[5]?.bind String.toNat?).getD 0)
          let evCnt := ((r[6]?.bind String.toNat?).getD 0)
          let armedContCnt := ((r[7]?.bind String.toNat?).getD 0)
          let defGoalRaw := (r[8]?).getD ""
          if hasStoreRawTrailerMarker defGoalRaw then
            if let .ok (strippedGoal, some msgs) := extractStoreDeferredTrailerStrict defGoalRaw then
              let seqRows ← sqliteQueryRowsRaw mDb.handle
                "SELECT COALESCE(MAX(batch_seq),0) FROM deferred_message_batches WHERE mission_id=?1;" #[mid]
              let nextBatchSeq :=
                match seqRows with
                | .ok srs => (((srs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) + 1
                | .error _ => 1
              let mut dupFound := false
              for (bMid, _) in msgs do
                if let .ok drs ← sqliteQueryRowsRaw mDb.handle
                    "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id=?1 AND message_id=?2;" #[mid, bMid] then
                  if (((drs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0 then
                    dupFound := true
              if !dupFound then
                let markAt := if nowAt.isEmpty then "startup" else nowAt
                for (bMid, bContent) in msgs do
                  discard <| sqliteQueryRowsRaw mDb.handle
                    "INSERT INTO deferred_message_batches(mission_id,batch_seq,message_id,content,source,unpacked,created_at) VALUES(?1,?2,?3,?4,'reconcile',1,?5);"
                    #[mid, s!"{nextBatchSeq}", bMid, bContent, markAt]
                discard <| sqliteQueryRowsRaw mDb.handle
                  "UPDATE missions SET deferred_goal=?2 WHERE id=?1;" #[mid, strippedGoal]
          let statusCode : UInt8 :=
            if status == "active" then 0
            else if status == "awaiting_user" then 1
            else if status == "interrupted" then 2
            else 3
          let isClient : UInt8 := if pKind == "client" then 1 else 0
          let sameBoot : UInt8 := if rowBoot == bootEpoch then 1 else 0
          let alreadyOrph : UInt8 := if orphAt.isEmpty then 0 else 1
          let hasDurableBgScope : Bool := liveCnt > 0 || armedContCnt > 0
          let verdict := Orb.Kernel.reconcileStep
            statusCode isClient sameBoot 0 0 0
            (if liveCnt > 0 then 1 else 0) 0 (if evCnt > 0 then 1 else 0) alreadyOrph 0 0 0
          if verdict == 2 && orphAt.isEmpty then
            let markAt := if nowAt.isEmpty then "startup" else nowAt
            let upd ← sqliteQueryRowsRaw mDb.handle
              "UPDATE missions SET orphaned_at=?2,state_revision=state_revision+1 WHERE id=?1 AND orphaned_at='';"
              #[mid, markAt]
            if let .error ue := upd then
              discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
              return .error s!"shared_reconcile_orphan_failed:{ue}"
            extra := extra + 1
          else if status == "waiting_background" && sameBoot == 0 && !hasDurableBgScope then
            let markAt := if nowAt.isEmpty then "startup" else nowAt
            let _ ← sqliteQueryRowsRaw mDb.handle
              "INSERT INTO mission_supervision(mission_id,bg_wait_arms,stall_consecutive_arms,updated_at) VALUES(?1,1,0,?2) ON CONFLICT(mission_id) DO UPDATE SET bg_wait_arms=mission_supervision.bg_wait_arms+1,updated_at=excluded.updated_at;"
              #[mid, markAt]
            let upd ← sqliteQueryRowsRaw mDb.handle
              "UPDATE missions SET status='interrupted',terminal_reason='background_wait_reconciled',state_revision=state_revision+1 WHERE id=?1 AND status='waiting_background';"
              #[mid]
            if let .error ue := upd then
              discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
              return .error s!"shared_reconcile_bg_failed:{ue}"
            extra := extra + 1
        let qRows ← sqliteQueryRowsRaw mDb.handle
          "SELECT user_id,message_id,COALESCE(claim_boot_epoch,0) FROM remote_message_queue WHERE COALESCE(phase,0)=1;" #[]
        if let .ok qrs := qRows then
          for i in [1:qrs.size] do
            let qr := qrs[i]!
            let uid := (qr[0]?).getD ""
            let msgId := (qr[1]?).getD ""
            let cBoot := ((qr[2]?.bind String.toNat?).getD 0).toUInt64
            let outWord := Orb.Kernel.outboxCrashReconcileStep 1 0 1 cBoot bootEpoch 1 1
            if (outWord &&& 512) != 0 && cBoot != bootEpoch then
              let _ ← sqliteQueryRowsRaw mDb.handle
                "UPDATE remote_message_queue SET phase=3,state='crash_tombstone' WHERE user_id=?1 AND message_id=?2 AND COALESCE(phase,0)=1;"
                #[uid, msgId]
              let _ ← sqliteQueryRowsRaw mDb.handle
                "UPDATE queue_item_receipts SET phase=3 WHERE message_id=?1;" #[msgId]
              extra := extra + 1
        if let .error ce ← sqliteExecRaw mDb.handle "COMMIT;" then
          discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
          return .error s!"shared_reconcile_commit_failed:{ce}"
        return .ok (healedPending + extra)

/-- Atomically allocate and persist the next monotonic `boot_epoch` in `core_boot_state` (`missions.db`),
    ensuring every `runCoreServer` / auto-epoch `openCoreStore` start increments `node_boot_epoch`. -/
private def allocateNextBootEpoch (mDb : SqliteDb) : IO (Except String UInt64) :=
  mDb.mu.atomically do
    if let .error e ← sqliteExecRaw mDb.handle "BEGIN IMMEDIATE;" then
      return .error s!"boot_epoch_begin_failed:{e}"
    if let .error e ← sqliteExecRaw mDb.handle
      "INSERT INTO core_boot_state(singleton_id,boot_epoch) VALUES(1,1) ON CONFLICT(singleton_id) DO UPDATE SET boot_epoch=core_boot_state.boot_epoch+1;" then
      discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
      return .error s!"boot_epoch_bump_failed:{e}"
    let q ← sqliteQueryRowsRaw mDb.handle "SELECT boot_epoch FROM core_boot_state WHERE singleton_id=1;" #[]
    match q with
    | .error qe =>
      discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
      return .error s!"boot_epoch_select_failed:{qe}"
    | .ok rs =>
      let ep := ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 1
      if let .error ce ← sqliteExecRaw mDb.handle "COMMIT;" then
        discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
        return .error s!"boot_epoch_commit_failed:{ce}"
      return .ok ep.toUInt64

/-- Normalize a mission folder path (`"Audits/"`, `"\\Specs//Formal/"` -> `"Audits"`, `"Specs/Formal"`),
    dropping empty/`.`/`..` segments and control characters. -/
def normalizeMissionFolder (raw : String) : String := Id.run do
  let cleaned := raw.replace "\\" "/" |>.trimAscii.toString
  if cleaned.isEmpty then return ""
  let mut segs : Array String := #[]
  for part in cleaned.splitOn "/" do
    let s := part.trimAscii.toString
    if !s.isEmpty && s != "." && s != ".." && !s.any (fun c => c.toNat < 32 || c.toNat == 127) then
      segs := segs.push s
  let joined := String.intercalate "/" segs.toList
  return if joined.length > 512 then (joined.take 512).toString else joined

/-- Strictly validate and normalize a requested mission folder path, rejecting `..` traversal or control chars. -/
def normalizeMissionFolderStrict (raw : String) : Except String String := do
  if raw.any (fun c => c.toNat < 32 || c.toNat == 127) then
    throw "folder path must not contain control characters"
  let cleaned := raw.replace "\\" "/" |>.trimAscii.toString
  if cleaned.isEmpty then return ""
  let mut segs : Array String := #[]
  for part in cleaned.splitOn "/" do
    let s := part.trimAscii.toString
    if s == ".." then
      throw "folder path must not contain '..' segments"
    if !s.isEmpty && s != "." then
      segs := segs.push s
  let joined := String.intercalate "/" segs.toList
  if joined.length > 512 then
    throw "folder path exceeds 512 characters"
  return joined

/-- True when `folder == pfx` or `folder` starts with `pfx ++ "/"`. -/
def folderMatchesPrefix (folder pfx : String) : Bool :=
  let nf := normalizeMissionFolder folder
  let np := normalizeMissionFolder pfx
  if np.isEmpty then true
  else nf == np || nf.startsWith (np ++ "/")

/-- Extract the last normalized non-empty `orb-folder:<path>` tag and return `(cleanedTags, extractedFolder?)`. -/
def stripLegacyOrbFolderTags (tags : Array String) : Array String × Option String := Id.run do
  let mut kept : Array String := #[]
  let mut extracted : Option String := none
  for t in tags do
    if t.startsWith "orb-folder:" then
      let f := normalizeMissionFolder (t.drop 11).toString
      if !f.isEmpty then
        extracted := some f
    else
      kept := kept.push t
  return (kept, extracted)

/-- Insert a `mission_runs` row compatibly across both fresh (`id PRIMARY KEY`) and legacy
    (`run_id PRIMARY KEY`, `owner_actor_id NOT NULL`, `heartbeat_at NOT NULL`, `UNIQUE(mission_id, generation)`) schemas. -/
def insertMissionRunUnlocked
    (db : SqliteDb)
    (runId missionId generation executionState terminalReason remoteJobId updatedAt : String)
    (orReplace : Bool := false)
    (ownerActorId : String := "orb-core")
    (scopeUnit : String := "") : IO (Except String (Array (Array String))) := do
  let colsRes ← sqliteQueryRowsRaw db.handle "PRAGMA table_info(mission_runs);" #[]
  let mut hasRunId := false
  let mut hasStartedAt := false
  let mut hasOwnerActorId := false
  let mut hasHeartbeatAt := false
  let mut hasScopeUnit := false
  if let .ok cols := colsRes then
    for i in [1:cols.size] do
      let colName := ((cols[i]?.bind (·[1]?)).getD "").toLower
      if colName == "run_id" then hasRunId := true
      if colName == "started_at" then hasStartedAt := true
      if colName == "owner_actor_id" then hasOwnerActorId := true
      if colName == "heartbeat_at" then hasHeartbeatAt := true
      if colName == "scope_unit" then hasScopeUnit := true
  let effTs := if updatedAt.isEmpty then "1970-01-01T00:00:00Z" else updatedAt
  let effActor := if ownerActorId.isEmpty then "orb-core" else ownerActorId
  if executionState != "terminal" && executionState != "completed" && executionState != "failed" && executionState != "aborted" then
    discard <| sqliteQueryRowsRaw db.handle
      "UPDATE mission_runs SET execution_state='terminal', updated_at=?2 WHERE mission_id=?1 AND execution_state NOT IN ('terminal','completed','failed','aborted');"
      #[missionId, effTs]
  if hasRunId && hasOwnerActorId && hasHeartbeatAt && hasScopeUnit then
    let r ← sqliteQueryRowsRaw db.handle
      ("INSERT INTO mission_runs(run_id,id,mission_id,generation,execution_state,owner_actor_id,scope_unit,terminal_reason,remote_job_id,started_at,heartbeat_at,updated_at) " ++
       "VALUES(?1,?1,?2,CAST(?3 AS INTEGER),?4,?8,NULLIF(?9,''),?5,?6,?7,?7,?7) " ++
       "ON CONFLICT(mission_id,generation) DO UPDATE SET execution_state=excluded.execution_state,owner_actor_id=excluded.owner_actor_id,scope_unit=COALESCE(excluded.scope_unit,mission_runs.scope_unit),terminal_reason=excluded.terminal_reason,remote_job_id=excluded.remote_job_id,heartbeat_at=excluded.heartbeat_at,updated_at=excluded.updated_at;")
      #[runId, missionId, generation, executionState, terminalReason, remoteJobId, effTs, effActor, scopeUnit]
    match r with
    | .ok rows => return .ok rows
    | .error _ =>
      discard <| sqliteQueryRowsRaw db.handle
        "DELETE FROM mission_runs WHERE mission_id=?1 AND generation=CAST(?2 AS INTEGER);"
        #[missionId, generation]
      sqliteQueryRowsRaw db.handle
        ("INSERT OR REPLACE INTO mission_runs(run_id,id,mission_id,generation,execution_state,owner_actor_id,scope_unit,terminal_reason,remote_job_id,started_at,heartbeat_at,updated_at) " ++
         "VALUES(?1,?1,?2,CAST(?3 AS INTEGER),?4,?8,NULLIF(?9,''),?5,?6,?7,?7,?7);")
        #[runId, missionId, generation, executionState, terminalReason, remoteJobId, effTs, effActor, scopeUnit]
  else if hasRunId && hasOwnerActorId && hasHeartbeatAt then
    let r ← sqliteQueryRowsRaw db.handle
      ("INSERT INTO mission_runs(run_id,id,mission_id,generation,execution_state,owner_actor_id,terminal_reason,remote_job_id,started_at,heartbeat_at,updated_at) " ++
       "VALUES(?1,?1,?2,CAST(?3 AS INTEGER),?4,?8,?5,?6,?7,?7,?7) " ++
       "ON CONFLICT(mission_id,generation) DO UPDATE SET execution_state=excluded.execution_state,owner_actor_id=excluded.owner_actor_id,terminal_reason=excluded.terminal_reason,remote_job_id=excluded.remote_job_id,heartbeat_at=excluded.heartbeat_at,updated_at=excluded.updated_at;")
      #[runId, missionId, generation, executionState, terminalReason, remoteJobId, effTs, effActor]
    match r with
    | .ok rows => return .ok rows
    | .error _ =>
      discard <| sqliteQueryRowsRaw db.handle
        "DELETE FROM mission_runs WHERE mission_id=?1 AND generation=CAST(?2 AS INTEGER);"
        #[missionId, generation]
      sqliteQueryRowsRaw db.handle
        ("INSERT OR REPLACE INTO mission_runs(run_id,id,mission_id,generation,execution_state,owner_actor_id,terminal_reason,remote_job_id,started_at,heartbeat_at,updated_at) " ++
         "VALUES(?1,?1,?2,CAST(?3 AS INTEGER),?4,?8,?5,?6,?7,?7,?7);")
        #[runId, missionId, generation, executionState, terminalReason, remoteJobId, effTs, effActor]
  else
    let verb := if orReplace then "INSERT OR REPLACE" else "INSERT"
    if hasRunId then
      -- Older databases can have a run_id without a heartbeat column. Do
      -- not discard the actor that client receipt settlement checks.
      let actorCol := if hasOwnerActorId then ",owner_actor_id" else ""
      let actorVal := if hasOwnerActorId then ",?8" else ""
      let hasScopeArg := hasOwnerActorId && hasScopeUnit
      let scopeCol := if hasScopeArg then ",scope_unit" else ""
      let scopeVal := if hasScopeArg then ",NULLIF(?9,'')" else ""
      let startCol := if hasStartedAt then ",started_at" else ""
      let startVal := if hasStartedAt then ",?7" else ""
      let args := #[runId, missionId, generation, executionState, terminalReason, remoteJobId, effTs]
      let args := if hasOwnerActorId then args.push effActor else args
      sqliteQueryRowsRaw db.handle
        (s!"{verb} INTO mission_runs(run_id,id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at{startCol}{actorCol}{scopeCol}) " ++
         s!"VALUES(?1,?1,?2,CAST(?3 AS INTEGER),?4,?5,?6,?7{startVal}{actorVal}{scopeVal});")
        (if hasScopeArg then args.push scopeUnit else args)
    else if hasOwnerActorId && hasScopeUnit then
      sqliteQueryRowsRaw db.handle
        s!"{verb} INTO mission_runs(id,mission_id,generation,execution_state,owner_actor_id,scope_unit,terminal_reason,remote_job_id,updated_at) VALUES(?1,?2,?3,?4,?8,NULLIF(?9,''),?5,?6,?7);"
        #[runId, missionId, generation, executionState, terminalReason, remoteJobId, updatedAt, effActor, scopeUnit]
    else
      sqliteQueryRowsRaw db.handle
        s!"{verb} INTO mission_runs(id,mission_id,generation,execution_state,terminal_reason,remote_job_id,updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7);"
        #[runId, missionId, generation, executionState, terminalReason, remoteJobId, updatedAt]

/-- Reserve a new local generation under the launcher's immediate transaction.
    The compatibility writer can retire or upsert rows. Never invoke it over a
    live owner or a generation already consumed, even on an upgraded database. -/
def reserveLocalRunUnlocked (db : SqliteDb) (mid : String) (gen : UInt64) (ts : String) :
    IO (Except String Unit) := do
  let .ok prior ← sqliteQueryRowsRaw db.handle
      ("SELECT 1 FROM mission_runs WHERE mission_id=?1 AND (CAST(generation AS INTEGER)>=CAST(?2 AS INTEGER) " ++
       "OR (execution_state NOT IN ('terminal','completed','failed','aborted','cancelled','stopped','interrupted') " ++
       "AND NOT (CAST(generation AS INTEGER)<CAST(?2 AS INTEGER)-1 AND owner_actor_id='local-core' " ++
       "AND COALESCE(remote_job_id,'')=''))) LIMIT 1;")
      #[mid, toString gen] | return .error "local_run_read_failed"
  if prior.size > 1 then return .error "local_run_busy_or_fenced"
  let runId := s!"local-{mid}-{gen}"
  if let .error e ← insertMissionRunUnlocked db runId mid (toString gen) "running" "" "" ts
      false "local-core" s!"local-run:{mid}:{gen}" then return .error e
  -- INSERT may succeed without writing a row (e.g. RAISE(IGNORE)).
  let .ok rows ← sqliteQueryRowsRaw db.handle
      ("SELECT 1 FROM mission_runs WHERE mission_id=?1 AND CAST(generation AS INTEGER)=CAST(?2 AS INTEGER) " ++
       "AND id=?3 AND execution_state='running' AND remote_job_id='' AND owner_actor_id='local-core';")
      #[mid, toString gen, runId] | return .error "local_run_read_failed"
  if rows.size != 2 then return .error "local_run_write_failed"
  return .ok ()

/-- Thread-safe wrapper around `insertMissionRunUnlocked` acquiring `db.mu`. -/
def insertMissionRun
    (db : SqliteDb)
    (runId missionId generation executionState terminalReason remoteJobId updatedAt : String)
    (orReplace : Bool := false)
    (ownerActorId : String := "orb-core")
    (scopeUnit : String := "") : IO (Except String (Array (Array String))) :=
  db.mu.atomically (insertMissionRunUnlocked db runId missionId generation executionState terminalReason remoteJobId updatedAt orReplace ownerActorId scopeUnit)

/-- Normalize a legacy single-tenant `mission_runs` table (`run_id TEXT PRIMARY KEY NOT NULL`)
    by backfilling `id` and `updated_at` from `run_id` and `started_at`. -/
private def migrateLegacyMissionRunsUnlocked (h : UInt64) : IO (Except String Unit) := do
  let colsRes ← sqliteQueryRowsRaw h "PRAGMA table_info(mission_runs);" #[]
  let .ok cols := colsRes | return .error (match colsRes with | .error e => e | .ok _ => "pragma_failed")
  let mut hasRunId := false
  let mut hasStartedAt := false
  for i in [1:cols.size] do
    let colName := ((cols[i]?.bind (·[1]?)).getD "").toLower
    if colName == "run_id" then hasRunId := true
    if colName == "started_at" then hasStartedAt := true
  if !hasRunId then
    return .ok ()
  let backfillUpd :=
    if hasStartedAt then
      "UPDATE mission_runs SET id = COALESCE(NULLIF(id,''), run_id), updated_at = COALESCE(NULLIF(updated_at,''), started_at, '') WHERE COALESCE(id,'') = '' OR COALESCE(updated_at,'') = '';"
    else
      "UPDATE mission_runs SET id = COALESCE(NULLIF(id,''), run_id) WHERE COALESCE(id,'') = '';"
  let ddl :=
    backfillUpd ++
    "DELETE FROM mission_runs WHERE rowid NOT IN (SELECT MAX(rowid) FROM mission_runs GROUP BY mission_id, generation);" ++
    "CREATE UNIQUE INDEX IF NOT EXISTS idx_mission_runs_id_compat ON mission_runs(id) WHERE id IS NOT NULL AND id <> '';" ++
    "CREATE UNIQUE INDEX IF NOT EXISTS idx_mission_runs_mission_gen_compat ON mission_runs(mission_id, generation);" ++
    "DROP TRIGGER IF EXISTS orb_mission_runs_legacy_fill_run_id;" ++
    "DROP TRIGGER IF EXISTS orb_mission_runs_legacy_fill_id;"
  sqliteExecRaw h ddl

/-- Idempotent online migration (`#1545`): migrate legacy `orb-folder:*` tags into `missions.folder`,
    strip `orb-folder:*` from `missions.tags`, keep non-fork child workers and `/btw` side sessions
    at `folder = ''`, and preserve `updated_at`. -/
def migrateLegacyOrbFolderTagsUnlocked (h : UInt64) : IO (Except String Nat) := do
  let q ← sqliteQueryRowsRaw h
    "SELECT id, COALESCE(parent_mission_id,''), COALESCE(title,''), COALESCE(folder,''), COALESCE(tags,'[]') FROM missions WHERE tags LIKE '%\"orb-folder:%';"
    #[]
  let .ok rows := q | return .error (match q with | .error e => e | .ok _ => "orb_folder_query_failed")
  let mut migrated : Nat := 0
  for i in [1:rows.size] do
    let r := rows[i]!
    let mid := (r[0]?).getD ""
    let parentId := ((r[1]?).getD "").trimAscii.toString
    let title := (r[2]?).getD ""
    let curFolder := (r[3]?).getD ""
    let rawTags := (r[4]?).getD "[]"
    if let .ok (.arr arr) := OrbBin.Json.parse rawTags then
      let strTags := arr.filterMap (fun v => match v with | .str s => some s | _ => none)
      let (cleaned, extracted?) := stripLegacyOrbFolderTags strTags
      let expectedForkTag := s!"fork-of:{parentId}"
      let isFork :=
        !parentId.isEmpty &&
        (cleaned.any (· == expectedForkTag) || title.toLower.endsWith " · fork")
      let isBtw := cleaned.any (fun t => t.startsWith "btw-parent:" || t == "btw-subagent")
      let isNestedChild := (!parentId.isEmpty && !isFork) || isBtw
      let nextFolder :=
        if isNestedChild then ""
        else if !curFolder.isEmpty then normalizeMissionFolder curFolder
        else extracted?.getD ""
      let nextTagsJson := "[" ++ String.intercalate "," (cleaned.toList.map jsonEscape) ++ "]"
      let upd ← sqliteQueryRowsRaw h
        "UPDATE missions SET folder=?2, tags=?3 WHERE id=?1;"
        #[mid, nextFolder, nextTagsJson]
      if upd.isOk then
        migrated := migrated + 1
  return .ok migrated

/-- Backfill legacy `mission_terminal_evidence.evidence` JSON into typed `terminal_reason` / `summary` / `artifact_ref`
    and legacy `cloud_executions.data` JSON into `prompt` / `response_text` / `status`. -/
private def migrateLegacyJsonSideTablesUnlocked (h : UInt64) : IO Unit := do
  if let .ok evRows ← sqliteQueryRowsRaw h
      "SELECT mission_id, COALESCE(evidence,'') FROM mission_terminal_evidence WHERE COALESCE(terminal_reason,'')='' AND COALESCE(evidence,'')<>'' AND COALESCE(evidence,'')<>'{}';" #[] then
    for i in [1:evRows.size] do
      let r := evRows[i]!
      let mid := (r[0]?).getD ""
      let rawEv := (r[1]?).getD ""
      if let .ok jv := OrbBin.Json.parse rawEv then
        let tr := ((jv.fieldStr? "terminal_reason").orElse (fun _ => jv.fieldStr? "reason")).getD "completed"
        let sm := (jv.fieldStr? "summary").getD ""
        let ar := (jv.fieldStr? "artifact_ref").getD ""
        let vf := if (jv.fieldBool? "verified").getD true then "1" else "0"
        discard <| sqliteQueryRowsRaw h
          "UPDATE mission_terminal_evidence SET terminal_reason=?2, summary=?3, artifact_ref=?4, verified=CAST(?5 AS INTEGER) WHERE mission_id=?1;"
          #[mid, tr, sm, ar, vf]
  if let .ok ceRows ← sqliteQueryRowsRaw h
      "SELECT mission_id, COALESCE(data,'') FROM cloud_executions WHERE COALESCE(prompt,'')='' AND COALESCE(response_text,'')='' AND COALESCE(data,'')<>'' AND COALESCE(data,'')<>'{}';" #[] then
    for i in [1:ceRows.size] do
      let r := ceRows[i]!
      let mid := (r[0]?).getD ""
      let rawData := (r[1]?).getD ""
      if let .ok jv := OrbBin.Json.parse rawData then
        let pr := ((jv.fieldStr? "prompt").orElse (fun _ => jv.fieldStr? "goal")).getD ""
        let rt := (((jv.fieldStr? "response_text").orElse (fun _ => jv.fieldStr? "output")).orElse (fun _ => jv.fieldStr? "response")).getD ""
        let st := (jv.fieldStr? "status").getD "completed"
        discard <| sqliteQueryRowsRaw h
          "UPDATE cloud_executions SET id=COALESCE(NULLIF(id,''), mission_id), prompt=?2, response_text=?3, status=?4 WHERE mission_id=?1;"
          #[mid, pr, rt, st]

/-- Resolve `(missionsDbPath, askDbPath)` in `trimmedRoot`, honoring legacy `missions/missions-<singleTenantUserId>.db`
    and `missions/ask.db` layouts when the root `missions.db` / `ask.db` is missing or empty (`0` bytes). -/
def resolveCoreStoreDbPaths (trimmedRoot : String) (singleTenantUserId : String := "") : IO (String × String) := do
  let defaultMissions := s!"{trimmedRoot}/missions.db"
  let defaultAsk := s!"{trimmedRoot}/ask.db"
  let defaultMStat ← statIdentity defaultMissions true
  let cleanTenant := singleTenantUserId.trimAscii.toString
  let mut missionsPath := defaultMissions
  if !defaultMStat.exists_ || defaultMStat.size == 0 then
    let mut candidates : Array String := #[]
    if !cleanTenant.isEmpty && (cleanTenant.splitOn "/").length == 1 && cleanTenant != "." && cleanTenant != ".." then
      candidates := candidates.push s!"{trimmedRoot}/missions/missions-{cleanTenant}.db"
    candidates := candidates.push s!"{trimmedRoot}/missions/missions-prod.db"
    candidates := candidates.push s!"{trimmedRoot}/missions/missions-default.db"
    candidates := candidates.push s!"{trimmedRoot}/missions/missions-dev.db"
    candidates := candidates.push s!"{trimmedRoot}/missions/missions.db"
    for cand in candidates do
      if missionsPath == defaultMissions then
        let st ← statIdentity cand true
        if st.exists_ && st.size > 0 then
          missionsPath := cand
  let defaultAStat ← statIdentity defaultAsk true
  let legacyAsk := s!"{trimmedRoot}/missions/ask.db"
  let legacyAStat ← statIdentity legacyAsk true
  let askPath :=
    if (!defaultAStat.exists_ || defaultAStat.size == 0) && legacyAStat.exists_ && legacyAStat.size > 0 then
      legacyAsk
    else
      defaultAsk
  return (missionsPath, askPath)

/-- One-shot legacy project-board archive. Tables remain for a later removal PR.
    A failed export never records completion; startup continues and retries next start.
    SQLite builds JSON so NULL, numbers, and strings retain their types. -/
def exportLegacyProjectBoard (rootDir : String) (projectsDb missionsDb : SqliteDb) : IO (Except String Nat) := do
  let archive := System.FilePath.mk rootDir / "archive"
  let marker := archive / "project-board-legacy.done"
  if ← marker.pathExists then return .ok 0
  try
    IO.FS.createDirAll archive
    let .ok dateRows ← projectsDb.mu.atomically
        (sqliteQueryRowsRaw projectsDb.handle "SELECT strftime('%Y-%m-%d','now');" #[])
      | return .error "legacy_archive_date_failed"
    let date := ((dateRows[1]?).bind (·[0]?)).getD "unknown"
    let mut lines : Array String := #[]
    for (dbName, db) in #[("projects.db", projectsDb), ("missions.db", missionsDb)] do
      let result ← db.mu.atomically do
        -- Include historical evidence/task tables when present, even if this
        -- version no longer creates them. Track leases still serve dispatch.
        let .ok tables ← sqliteQueryRowsRaw db.handle
            ("SELECT name FROM sqlite_master WHERE type='table' AND (" ++
             "name IN ('project_tracks','project_tasks','project_decisions','project_steers','project_crons','controller_archives','mission_board_tasks') " ++
             "OR name LIKE 'project_track_%' AND name <> 'project_track_leases' " ++
             "OR name LIKE 'project%_evidence') ORDER BY name;") #[]
          | return Except.error "legacy_archive_tables_failed"
        let mut out : Array String := #[]
        for row in tables.extract 1 tables.size do
          let table := row[0]?.getD ""
          let ident := "\"" ++ table.replace "\"" "\"\"" ++ "\""
          let .ok columns ← sqliteQueryRowsRaw db.handle s!"PRAGMA table_info({ident});" #[]
            | return Except.error "legacy_archive_columns_failed"
          let mut fields : Array String := #[]
          for col in columns.extract 1 columns.size do
            let name := col[1]?.getD ""
            let quoted := "\"" ++ name.replace "\"" "\"\"" ++ "\""
            let key := "'" ++ name.replace "'" "''" ++ "'"
            fields := fields.push (key ++ ",CASE WHEN typeof(" ++ quoted ++ ")='blob' THEN json_object('$blob_hex',hex(" ++ quoted ++ ")) ELSE " ++ quoted ++ " END")
          let sql := "SELECT json_object(" ++ String.intercalate "," fields.toList ++ ") FROM " ++ ident ++ ";"
          let .ok rows ← sqliteQueryRowsRaw db.handle sql #[]
            | return Except.error s!"legacy_archive_rows_failed:{table}"
          for r in rows.extract 1 rows.size do
            out := out.push ("{\"database\":" ++ jsonEscape dbName ++ ",\"table\":" ++ jsonEscape table ++ ",\"row\":" ++ r[0]?.getD "{}" ++ "}")
        return Except.ok out
      match result with
      | .error e => return .error e
      | .ok out => lines := lines ++ out
    let path := archive / s!"project-board-legacy-{date}.jsonl"
    let bytes := (String.intercalate "\n" lines.toList ++ (if lines.isEmpty then "" else "\n")).toUTF8
    if let .error e ← writeAtomicPrivate0600 path bytes then return .error e
    if let .error e ← writeAtomicPrivate0600 marker s!"{path}\nrows={lines.size}\n".toUTF8 then return .error e
    IO.eprintln s!"[orb-core] archived {lines.size} legacy project-board rows to {path}"
    return .ok lines.size
  catch e => return .error s!"legacy_archive_failed:{e}"

/-- Open or initialize the full `CoreStore` SQLite bundle in `rootDir` (preserving existing DB files in-place
    and failing closed on any persistent open/schema/recovery failure without in-memory fallback).
    When `bootEpoch == 0` (the default), atomically increments and persists `boot_epoch` in `core_boot_state`. -/
def openCoreStore (rootDir : String) (bootEpoch : UInt64 := 0) (singleTenantUserId : String := "") : IO (Except String CoreStore) := do
  let trimmedRoot := rootDir.trimAscii.toString
  if trimmedRoot.isEmpty || trimmedRoot == ":memory:" then
    return .error "core_store_invalid_root"
  let createRes ← (IO.FS.createDirAll trimmedRoot).toBaseIO
  if let .error ioErr := createRes then
    return .error s!"core_store_mkdir_failed:{ioErr}"
  let envSbx ← IO.getEnv "SANDBOXED_SINGLE_TENANT_USER_ID"
  let envLegacy ← IO.getEnv "SINGLE_TENANT_USER_ID"
  let envTenant :=
    if !singleTenantUserId.trimAscii.isEmpty then singleTenantUserId
    else if let some s := envSbx.filter (fun v => !v.trimAscii.isEmpty) then s
    else envLegacy.getD ""
  let (missionsPath, askPath) ← resolveCoreStoreDbPaths trimmedRoot envTenant
  let mRes ← openSqliteDb missionsPath missionsSchemaSql missionsAdditiveAlters
  let .ok mDb := mRes | return .error (match mRes with | .error e => e | .ok _ => "err")
  -- Legacy rows do not identify their conversation. Never charge the whole
  -- conversation again on upgrade. Seed only once, after additive columns exist.
  let cursorInit ← sqliteExecRaw mDb.handle
    ("BEGIN IMMEDIATE;" ++
     "INSERT OR IGNORE INTO agy_usage_cursor(owner,conversation) " ++
     "SELECT COALESCE(owner_user_id,''),session_id FROM missions WHERE NOT EXISTS " ++
     "(SELECT 1 FROM legacy_state_migrations WHERE name='agy_usage_cursor_v1') " ++
     "AND session_id IS NOT NULL AND session_id<>'' AND lower(backend) IN ('antigravity','agy');" ++
     "INSERT OR IGNORE INTO legacy_state_migrations(name,applied_at) VALUES('agy_usage_cursor_v1',datetime('now'));COMMIT;")
  if let .error e := cursorInit then
    discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
    sqliteCloseRaw mDb.handle
    return .error s!"core_store_usage_migration_failed:{e}"
  let boardSchemaRes ← OrbCore.MissionBoard.initSchema mDb
  if let .error boardErr := boardSchemaRes then
    sqliteCloseRaw mDb.handle
    return .error s!"core_store_board_schema_failed:{boardErr}"
  let legacyRunsRes ← mDb.mu.atomically (migrateLegacyMissionRunsUnlocked mDb.handle)
  if let .error legErr := legacyRunsRes then
    sqliteCloseRaw mDb.handle
    return .error s!"core_store_legacy_runs_migration_failed:{legErr}"
  let legacyFoldersRes ← mDb.mu.atomically (migrateLegacyOrbFolderTagsUnlocked mDb.handle)
  if let .error fErr := legacyFoldersRes then
    sqliteCloseRaw mDb.handle
    return .error s!"core_store_orb_folder_migration_failed:{fErr}"
  mDb.mu.atomically (migrateLegacyJsonSideTablesUnlocked mDb.handle)
  let contInitRes : Except String Unit ← mDb.mu.atomically do
    if let .error e ← sqliteQueryRowsRaw mDb.handle harnessContinuitySchemaSql #[] then
      return .error e
    match ← sqliteQueryRowsRaw mDb.handle harnessContinuityIndexSql #[] with
    | .ok _ => return .ok ()
    | .error e => return .error e
  if let .error contErr := contInitRes then
    sqliteCloseRaw mDb.handle
    return .error s!"core_store_continuity_schema_failed:{contErr}"
  let effBootRes : Except String UInt64 ←
    if bootEpoch == 0 then allocateNextBootEpoch mDb else pure (.ok bootEpoch)
  let .ok effBoot := effBootRes | do
    sqliteCloseRaw mDb.handle
    return .error (match effBootRes with | .error e => e | .ok _ => "boot_epoch_failed")
  let pRes ← openSqliteDb s!"{trimmedRoot}/projects.db" projectsSchemaSql projectsAdditiveAlters
  let .ok pDb := pRes | do sqliteCloseRaw mDb.handle; return .error (match pRes with | .error e => e | .ok _ => "err")
  let aRes ← openSqliteDb askPath askSchemaSql
  let .ok aDb := aRes | do sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; return .error (match aRes with | .error e => e | .ok _ => "err")
  let askNotesInitRes : Except String Unit ← aDb.mu.atomically do
    if let .error e ← sqliteQueryRowsRaw aDb.handle askMidturnSchemaSql #[] then
      return .error e
    if let .error ae ← applyAdditiveAlters aDb.handle askMidturnAdditiveAlters then
      return .error ae
    match ← sqliteQueryRowsRaw aDb.handle askMidturnPendingIndexSql #[] with
    | .ok _ => return .ok ()
    | .error e => return .error e
  if let .error askNotesErr := askNotesInitRes then
    sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle
    return .error s!"core_store_ask_midturn_schema_failed:{askNotesErr}"
  let iRes ← openSqliteDb s!"{trimmedRoot}/idempotency_keys.db" idempotencySchemaSql idempotencyAdditiveAlters
  let .ok iDb := iRes | do
    sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle
    return .error (match iRes with | .error e => e | .ok _ => "err")
  -- A native Send may already have appended or dispatched. Keep its original
  -- reservation even if receipt writes remain unavailable across restart.
  let recoverySql := "DELETE FROM idempotency_keys WHERE phase='refused' OR (phase='in_progress' AND instr(scope,'[\"control_message\",')!=1);"
  if let .error cleanErr ← iDb.mu.atomically (sqliteExecRaw iDb.handle recoverySql) then
    sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
    return .error s!"core_store_idempotency_recovery_failed:{cleanErr}"
  match ← recoverDispatchLeases mDb pDb effBoot with
  | .error recErr =>
    sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
    return .error s!"core_store_lease_recovery_failed:{recErr}"
  | .ok () =>
    match ← runStartupAndHealthReconcile mDb effBoot "" with
    | .error pendErr =>
      sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
      return .error s!"core_store_stranded_pending_recovery_failed:{pendErr}"
    | .ok _ =>
      let r7Ask :=
        "CREATE TABLE IF NOT EXISTS inbox_state (" ++
        "entry_key TEXT PRIMARY KEY, user_id TEXT NOT NULL DEFAULT 'default', value_json TEXT NOT NULL DEFAULT '{}', " ++
        "kind TEXT NOT NULL DEFAULT 'seen', payload_json TEXT NOT NULL DEFAULT '', " ++
        "stamp INTEGER NOT NULL DEFAULT 0, version INTEGER NOT NULL DEFAULT 0, " ++
        "client_id TEXT NOT NULL DEFAULT '', mutation_seq INTEGER NOT NULL DEFAULT 0);" ++
        "CREATE TABLE IF NOT EXISTS user_inbox_state (" ++
        "user_id TEXT NOT NULL, entry_key TEXT NOT NULL, kind TEXT NOT NULL DEFAULT 'seen', " ++
        "payload_json TEXT NOT NULL DEFAULT '', stamp INTEGER NOT NULL DEFAULT 0, " ++
        "version INTEGER NOT NULL DEFAULT 0, client_id TEXT NOT NULL DEFAULT '', " ++
        "mutation_seq INTEGER NOT NULL DEFAULT 0, archived INTEGER NOT NULL DEFAULT 0, " ++
        "read_at TEXT, updated_at TEXT NOT NULL DEFAULT '', PRIMARY KEY(user_id, entry_key));"
      let r7AskAlters : Array String := #[
        "ALTER TABLE inbox_state ADD COLUMN user_id TEXT NOT NULL DEFAULT 'default';",
        "ALTER TABLE inbox_state ADD COLUMN value_json TEXT NOT NULL DEFAULT '{}';",
        "ALTER TABLE inbox_state ADD COLUMN kind TEXT NOT NULL DEFAULT 'seen';",
        "ALTER TABLE inbox_state ADD COLUMN payload_json TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE inbox_state ADD COLUMN stamp INTEGER NOT NULL DEFAULT 0;",
        "ALTER TABLE inbox_state ADD COLUMN version INTEGER NOT NULL DEFAULT 0;",
        "ALTER TABLE inbox_state ADD COLUMN client_id TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE inbox_state ADD COLUMN mutation_seq INTEGER NOT NULL DEFAULT 0;",
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_inbox_state_user_entry ON inbox_state(user_id, entry_key);"
      ]
      let r7Proj :=
        "CREATE TABLE IF NOT EXISTS project_tracks (" ++
        "project_slug TEXT NOT NULL, track TEXT NOT NULL, id TEXT NOT NULL DEFAULT '', slug TEXT NOT NULL DEFAULT '', " ++
        "title TEXT NOT NULL DEFAULT '', desired_condition TEXT NOT NULL DEFAULT '', desired_state TEXT, " ++
        "lifecycle TEXT NOT NULL DEFAULT 'active', status TEXT NOT NULL DEFAULT 'open', " ++
        "created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', state_revision INTEGER NOT NULL DEFAULT 1, " ++
        "PRIMARY KEY(project_slug, track));" ++
        "CREATE TABLE IF NOT EXISTS context_entries (" ++
        "project_slug TEXT NOT NULL, path TEXT NOT NULL, content_hash TEXT NOT NULL DEFAULT '', " ++
        "directory INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL DEFAULT 0, " ++
        "size INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, " ++
        "source TEXT NOT NULL DEFAULT '', " ++
        "PRIMARY KEY(project_slug, path));" ++
        "CREATE TABLE IF NOT EXISTS context_heads (" ++
        "project_slug TEXT PRIMARY KEY, revision INTEGER NOT NULL DEFAULT 0);" ++
        "CREATE TABLE IF NOT EXISTS context_conflicts (" ++
        "id TEXT PRIMARY KEY, project_slug TEXT NOT NULL, path TEXT NOT NULL, " ++
        "base_revision INTEGER NOT NULL DEFAULT 0, base_present INTEGER NOT NULL DEFAULT 0, " ++
        "content_hash TEXT NOT NULL DEFAULT '', directory INTEGER NOT NULL DEFAULT 0, " ++
        "delete_flag INTEGER NOT NULL DEFAULT 0, source TEXT NOT NULL DEFAULT '', " ++
        "created_at TEXT NOT NULL DEFAULT '');" ++
        "CREATE TABLE IF NOT EXISTS context_history (" ++
        "project_slug TEXT NOT NULL, revision INTEGER NOT NULL, path TEXT NOT NULL, " ++
        "content_hash TEXT NOT NULL DEFAULT '', directory INTEGER NOT NULL DEFAULT 0, " ++
        "size INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, " ++
        "source TEXT NOT NULL DEFAULT '', " ++
        "PRIMARY KEY(project_slug, revision));" ++
        "CREATE TABLE IF NOT EXISTS context_receipts (" ++
        "op_id TEXT PRIMARY KEY, project_slug TEXT NOT NULL, conflict INTEGER NOT NULL, " ++
        "revision INTEGER NOT NULL);" ++
        "CREATE TABLE IF NOT EXISTS mcp_sessions_v1 (" ++
        "id TEXT PRIMARY KEY, owner TEXT NOT NULL DEFAULT '', mission_id TEXT NOT NULL DEFAULT '', " ++
        "expires_at INTEGER NOT NULL DEFAULT 0, revoked INTEGER NOT NULL DEFAULT 0, " ++
        "subject_kind TEXT NOT NULL DEFAULT 'mission', client_label TEXT NOT NULL DEFAULT '', " ++
        "host_hint TEXT NOT NULL DEFAULT '', project_scope TEXT NOT NULL DEFAULT '', " ++
        "project_scoped INTEGER NOT NULL DEFAULT 0, hard_expires_at INTEGER NOT NULL DEFAULT 0);"
      let r7ProjAlters : Array String := #[
        "ALTER TABLE project_tracks ADD COLUMN project_slug TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE project_tracks ADD COLUMN id TEXT;",
        "ALTER TABLE project_tracks ADD COLUMN slug TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE project_tracks ADD COLUMN title TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE project_tracks ADD COLUMN desired_condition TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE project_tracks ADD COLUMN desired_state TEXT;",
        "ALTER TABLE project_tracks ADD COLUMN lifecycle TEXT NOT NULL DEFAULT 'active';",
        "ALTER TABLE project_tracks ADD COLUMN status TEXT NOT NULL DEFAULT 'open';",
        "ALTER TABLE project_tracks ADD COLUMN created_at TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE project_tracks ADD COLUMN state_revision INTEGER NOT NULL DEFAULT 1;",
        "UPDATE project_tracks SET project_slug = slug WHERE COALESCE(project_slug,'') = '' AND COALESCE(slug,'') <> '';",
        "UPDATE project_tracks SET slug = project_slug WHERE COALESCE(slug,'') = '' AND COALESCE(project_slug,'') <> '';",
        "UPDATE project_tracks SET id = project_slug || ':' || track WHERE COALESCE(id,'') = '' AND COALESCE(project_slug,'') <> '';",
        "UPDATE project_tracks SET title = track WHERE COALESCE(title,'') = '';",
        "UPDATE project_tracks SET desired_condition = COALESCE(desired_state, '') WHERE COALESCE(desired_condition,'') = '' AND COALESCE(desired_state,'') <> '';",
        "UPDATE project_tracks SET status = CASE WHEN lifecycle = 'cancelled' THEN 'cancelled' ELSE 'open' END WHERE COALESCE(status,'') = '';",
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_project_tracks_pslug_track ON project_tracks(project_slug, track);",
        "ALTER TABLE mcp_sessions_v1 ADD COLUMN remote_job_id TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE mcp_sessions_v1 ADD COLUMN project_scoped INTEGER NOT NULL DEFAULT 0;",
        "UPDATE mcp_sessions_v1 SET project_scoped = 1 WHERE project_scope IS NOT NULL AND project_scope <> '' AND project_scoped = 0;",
        "ALTER TABLE context_entries ADD COLUMN source TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE context_conflicts ADD COLUMN base_present INTEGER NOT NULL DEFAULT 0;",
        "ALTER TABLE context_conflicts ADD COLUMN content_hash TEXT NOT NULL DEFAULT '';",
        "ALTER TABLE context_conflicts ADD COLUMN directory INTEGER NOT NULL DEFAULT 0;",
        "ALTER TABLE context_conflicts ADD COLUMN delete_flag INTEGER NOT NULL DEFAULT 0;",
        "ALTER TABLE context_conflicts ADD COLUMN source TEXT NOT NULL DEFAULT '';"
      ]
      let r7Miss :=
        "CREATE TABLE IF NOT EXISTS mission_board_tasks (" ++
        "task_key TEXT PRIMARY KEY, project_slug TEXT NOT NULL, track TEXT NOT NULL, " ++
        "mission_id TEXT NOT NULL, attempt_seq INTEGER NOT NULL DEFAULT 0, " ++
        "status TEXT NOT NULL DEFAULT 'open');" ++
        "CREATE TABLE IF NOT EXISTS deploy_receipts (" ++
        "id INTEGER PRIMARY KEY AUTOINCREMENT, unit_name TEXT NOT NULL, " ++
        "observed_digest TEXT NOT NULL, exec_digest TEXT NOT NULL, " ++
        "verdict TEXT NOT NULL, dry_run INTEGER NOT NULL DEFAULT 0, " ++
        "created_at TEXT NOT NULL DEFAULT '');"
      let r7AskRes ← aDb.mu.atomically do
        match ← sqliteExecRaw aDb.handle r7Ask with
        | .error e => return .error e
        | .ok () => applyAdditiveAlters aDb.handle r7AskAlters
      let r7ProjRes ← pDb.mu.atomically do
        match ← sqliteExecRaw pDb.handle r7Proj with
        | .error e => return .error e
        | .ok () => applyAdditiveAlters pDb.handle r7ProjAlters
      let r7MissRes ← mDb.mu.atomically (sqliteExecRaw mDb.handle r7Miss)
      if let .error r7Err := r7AskRes then
        sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
        return .error s!"core_store_r7_schema_failed:{r7Err}"
      if let .error r7Err := r7ProjRes then
        sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
        return .error s!"core_store_r7_schema_failed:{r7Err}"
      if let .error r7Err := r7MissRes then
        sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
        return .error s!"core_store_r7_schema_failed:{r7Err}"
      let boardNow ← mDb.mu.atomically (sqliteQueryRowsRaw mDb.handle "SELECT strftime('%Y-%m-%dT%H:%M:%fZ','now');" #[])
      let boardTimestamp := boardNow.toOption.bind (·[1]?) |>.bind (·[0]?) |>.getD ""
      if let .error boardMigErr ← OrbCore.MissionBoard.migrate mDb pDb boardTimestamp then
        sqliteCloseRaw mDb.handle; sqliteCloseRaw pDb.handle; sqliteCloseRaw aDb.handle; sqliteCloseRaw iDb.handle
        return .error s!"core_store_board_migration_failed:{boardMigErr}"
      if let .error e ← exportLegacyProjectBoard trimmedRoot pDb mDb then
        IO.eprintln s!"[orb-core] legacy project-board archive failed: {e}"
      let closedRef ← IO.mkRef false
      let evListenersRef ← IO.mkRef (#[] : Array (UInt64 × (String → UInt64 → String → String → String → IO Unit)))
      let evDispatchState ← Std.Mutex.new ({} : MissionEventDispatchState)
      let inference ← Std.Mutex.new (#[] : Array InferenceSample)
      return .ok { rootDir := trimmedRoot, bootEpoch := effBoot, missionsDb := mDb, projectsDb := pDb, askDb := aDb, idempotencyDb := iDb, closedRef := closedRef, inference? := some inference, eventListenersRef? := some evListenersRef, eventDispatchState? := some evDispatchState }

/-- Idempotently close all SQLite handles in `CoreStore` (prevents double-close). -/
def closeCoreStore (st : CoreStore) : IO Unit := do
  let already ← st.closedRef.swap true
  if !already then
    if let some ref := st.eventListenersRef? then
      ref.set #[]
    if let some dMu := st.eventDispatchState? then
      dMu.atomically do
        modify fun s => { s with queue := #[] }
      let mut waitTicks : Nat := 0
      while waitTicks < 200 && (← dMu.atomically (do return (← get).draining)) do
        IO.sleep 2
        waitTicks := waitTicks + 1
    closeSqliteDb st.missionsDb
    closeSqliteDb st.projectsDb
    closeSqliteDb st.askDb
    closeSqliteDb st.idempotencyDb

private def isIntegerCol (col : String) : Bool :=
  col == "enabled" || col == "revision" || col == "total_cost_cents" || col == "generation" ||
  col == "parallel_missions" || col == "state_revision" || col == "reserved_disk_gib" ||
  col == "owner_epoch" || col == "run_generation" || col == "node_boot_epoch" ||
  col == "phase" || col == "delivered" || col == "committed_oversize" || col == "body_bytes" ||
  col == "status_code" || col == "verified" || col == "retries" || col == "max_retries" ||
  col == "replays" || col == "deadline_epoch" || col == "not_before" || col == "resume_intent" ||
  col == "claimed_generation" || col == "claim_boot_epoch" || col == "delivered_seq" ||
  col == "edit_revision" || col == "batch_seq" || col == "unpacked" || col == "due_epoch" ||
  col == "stop_after_first" || col == "bg_wait_arms" || col == "stall_consecutive_arms"

/-- Classify authority mode (`readonly | writer`) via `Orb.Kernel.verifyLeaseMode` (`SM-02`),
    rejecting contradictory `pr-writer` + `pr-readonly` tag combinations fail-closed. -/
def classifyAuthorityMode (writerFlag : Option Bool) (tags : Array String) (isReadonlyIntent : Bool := false) : Except String String :=
  let hasRo := tags.any (fun t => t == "pr-readonly")
  let hasWr := tags.any (fun t => t == "pr-writer")
  if hasRo && hasWr then
    .error "contradictory_authority_tags"
  else
    let wf : UInt8 := match writerFlag with | some false => 0 | some true => 1 | none => 2
    let code := Orb.Kernel.verifyLeaseMode wf (if hasRo then 1 else 0) (if hasWr then 1 else 0) (if isReadonlyIntent then 1 else 0)
    .ok (if code == 0 then "readonly" else "writer")

/-- Authoritative unified mission `health_verdict` derived from `MissionLifecycle` +
    `Orb.Kernel.missionStep` + `Orb.Kernel.reconcileStep` (`SM-01`). -/
def deriveMissionHealthVerdict
    (status terminalReason orphanedAt supersededById placementKind : String)
    (sameBoot runningInActor hasLiveRun hasEvents wakeupArmed hasEvidence : Bool) : String :=
  if !supersededById.isEmpty then
    "superseded"
  else if !orphanedAt.isEmpty then
    "orphaned"
  else
    let statusCode : UInt8 :=
      if status == "active" then 0
      else if status == "awaiting_user" then 1
      else if status == "interrupted" then 2
      else 3
    let isClient : UInt8 := if placementKind == "client" then 1 else 0
    let recVerdict := Orb.Kernel.reconcileStep
      statusCode isClient (if sameBoot then 1 else 0) 0
      (if runningInActor then 1 else 0) 0 (if hasLiveRun then 1 else 0)
      0 (if hasEvents then 1 else 0) 0 0 0 0
    if recVerdict == 1 then
      "ghost_active"
    else if recVerdict == 2 then
      "orphaned"
    else if recVerdict == 3 then
      "needs_reresume"
    else
      match status with
      | "completed" => if hasEvidence then "completed" else "completed_unverified"
      | "failed" =>
        if terminalReason == "budget_limited" then "budget_limited"
        else if terminalReason == "stalled" then "stalled"
        else "failed"
      | "cancelled" => "cancelled"
      | "blocked" => if terminalReason == "budget_limited" then "budget_limited" else "blocked"
      | "not_feasible" => "not_feasible"
      | "acknowledged" => "acknowledged"
      | "paused" =>
        let stepCode := Orb.Kernel.missionStep 1 0 0 (if wakeupArmed then 1 else 0) 1 0 3 0 10 0
        if stepCode == 4 then "paused_wakeup" else "paused"
      | "waiting_background" => "waiting_background"
      | "waiting_rate_limit" => "waiting_rate_limit"
      | "pending" => "pending"
      | "interrupted" => "interrupted"
      | "awaiting_user" =>
        if wakeupArmed || terminalReason == "awaiting_wakeup" then
          let stepCode := Orb.Kernel.missionStep 1 0 0 1 1 0 3 0 10 0
          if stepCode == 4 then "paused_wakeup" else "awaiting_user"
        else "awaiting_user"
      | "active" =>
        if hasLiveRun || runningInActor then "healthy"
        else
          let stepCode := Orb.Kernel.missionStep 1 0 0 (if wakeupArmed then 1 else 0) 1 0 3 0 10 0
          if stepCode == 4 then "paused_wakeup" else "healthy"
      | _ => "unknown"

private def isRawJsonCol (col : String) : Bool :=
  col == "models_json" || col == "data" || col == "history_json" || col == "tags" || col == "allowed_units_json" || col == "payload" || col == "variables_used"

/-- Convert `(headerRow + dataRows)` from `sqliteQueryRowsRaw` into a JSON array of objects,
    preserving integer and raw JSON columns where applicable. -/
def rowsToJsonArray (rows : Array (Array String)) : String :=
  if rows.size ≤ 1 then "[]"
  else Id.run do
    let hdr := rows[0]!
    let mut objs : Array String := Array.mkEmpty (rows.size - 1)
    for rIdx in [1:rows.size] do
      let r := rows[rIdx]!
      let mut kvs : Array String := Array.mkEmpty hdr.size
      for cIdx in [0:hdr.size] do
        let k := hdr[cIdx]!
        let v := if cIdx < r.size then r[cIdx]! else ""
        let valJson :=
          if isIntegerCol k then
            match v.toInt? with
            | some n => s!"{n}"
            | none => "0"
          else if isRawJsonCol k && (v.startsWith "[" || v.startsWith "{") then
            v
          else
            jsonEscape v
        kvs := kvs.push s!"{jsonEscape k}:{valJson}"
      objs := objs.push ("{" ++ String.intercalate "," kvs.toList ++ "}")
    return "[" ++ String.intercalate "," objs.toList ++ "]"

def execParamQueryUnlocked (db : SqliteDb) (sql : String) (params : Array String) : IO (Except String (Array (Array String))) := do
  if ← db.closedRef.get then return .error "sqlite_closed"
  sqliteQueryRowsRaw db.handle sql params

def execParamQuery (db : SqliteDb) (sql : String) (params : Array String) : IO (Except String (Array (Array String))) :=
  db.mu.atomically do
    if ← db.closedRef.get then return .error "sqlite_closed"
    sqliteQueryRowsRaw db.handle sql params

/-- One upstream attempt. Times are monotonic durations since the start of this attempt,
    with an absent sample when the corresponding event was never observed. -/
structure ProxyAttemptRecord where
  requestId : String
  attemptIndex : Nat
  startedAt : String
  provider : String
  model : String
  accountId : String := ""
  upstreamRequestId : String := ""
  status : String
  httpStatus? : Option Nat := none
  headMs? : Option Nat := none
  firstOutputMs? : Option Nat := none
  totalMs : Nat
  stream : Bool
  keepaliveFrames : Nat := 0

/-- New attempts evict the oldest sample. Late callbacks never resurrect evicted requests. -/
def noteInference (store : CoreStore) (mid : String) (gen : Nat) (rid : String)
    (start output finished : Bool) (http : Nat := 0) : IO Unit := do
  let some cache := store.inference? | return
  if mid.isEmpty || gen == 0 then return
  let now ← IO.monoMsNow
  cache.atomically do
    let xs ← get
    if start then
      let recent := xs.filter fun x => x.request != rid && now - x.started < 3600000
      let kept := if recent.size < 512 then recent else recent.extract 1 recent.size
      set (kept.push { mission := mid, generation := gen, request := rid, started := now })
    else
      set (xs.map fun x =>
        if x.request == rid && x.mission == mid && x.generation == gen && !x.finished then
          { x with output := x.output || output, finished, http }
        else x)

def inferenceLabel (xs : Array InferenceSample) (mid : String) (gen now : Nat) : String := Id.run do
  let rows := xs.filter fun x => x.mission == mid && x.generation == gen && now - x.started < 3600000
  let some latest := rows.back? | return ""
  if latest.output then return if latest.finished then "" else "Streaming"
  if latest.finished && latest.http ≥ 200 && latest.http < 300 then return ""
  let waiting := rows.filter fun x => !x.finished && !x.output
  let failed := rows.filter fun x => x.finished && !x.output && x.http ≥ 400
  let error := match failed.back? with
    | some x => s!"Provider returned HTTP {x.http} before first output"
    | none => ""
  let some first := waiting[0]? | return error
  let secs := (now - first.started) / 1000
  let overlap := if waiting.size > 1 then s!" · {waiting.size} requests pending" else ""
  if !error.isEmpty then return error ++ s!" · waiting {secs}s" ++ overlap
  if secs < 10 then return ""
  let label := if secs ≥ 60 then "Provider slow" else "Waiting for provider"
  return s!"{label} · {secs}s without output" ++ overlap

def readInferenceLabel (store : CoreStore) (mid : String) (gen : Nat) : IO String := do
  let some cache := store.inference? | return ""
  let rows ← cache.atomically do get
  return inferenceLabel rows mid gen (← IO.monoMsNow)

def recordProxyAttempt (store : CoreStore) (chainId missionId ownerUserId : String)
    (attempt : ProxyAttemptRecord) : IO Unit := do
  let optionalNat (n : Option Nat) := (n.map toString).getD ""
  discard <| execParamQuery store.missionsDb
    ("INSERT INTO proxy_attempts(request_id,attempt_index,timestamp,chain_id,mission_id,owner_user_id," ++
     "provider,model,account_id,upstream_request_id,status,http_status,head_ms,first_output_ms,total_ms,stream,keepalive_frames) " ++
     "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,NULLIF(?12,''),NULLIF(?13,''),NULLIF(?14,''),?15,?16,?17);")
    #[attempt.requestId, toString attempt.attemptIndex, attempt.startedAt, chainId, missionId, ownerUserId,
      attempt.provider, attempt.model, attempt.accountId, attempt.upstreamRequestId, attempt.status,
      optionalNat attempt.httpStatus?, optionalNat attempt.headMs?, optionalNat attempt.firstOutputMs?,
      toString attempt.totalMs, if attempt.stream then "1" else "0", toString attempt.keepaliveFrames]

/-- Convert Unix epoch seconds (`1970-01-01T00:00:00Z = 0`) into canonical ISO-8601 UTC (`YYYY-MM-DDTHH:MM:SSZ`)
    using the Howard Hinnant civil-from-days algorithm (`0 import Lean`, `SM-07`). -/
def formatEpochIso8601Utc (epochSecs : UInt64) : String :=
  let totalSecs : Nat := epochSecs.toNat
  let daySecs : Nat := totalSecs % 86400
  let hh : Nat := daySecs / 3600
  let mm : Nat := (daySecs % 3600) / 60
  let ss : Nat := daySecs % 60
  let z : Int := Int.ofNat (totalSecs / 86400) + 719468
  let era : Int := (if z ≥ 0 then z else z - 146096) / 146097
  let doe : Nat := (z - era * 146097).toNat
  let yoe : Nat := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y : Int := Int.ofNat yoe + era * 400
  let doy : Nat := doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp : Nat := (5 * doy + 2) / 153
  let d : Nat := doy - (153 * mp + 2) / 5 + 1
  let m : Nat := if mp < 10 then mp + 3 else mp - 9
  let yr : Int := if m ≤ 2 then y + 1 else y
  let pad2 (n : Nat) : String := if n < 10 then s!"0{n}" else s!"{n}"
  let pad4 (n : Int) : String :=
    let k := n.toNat
    if k < 10 then s!"000{k}"
    else if k < 100 then s!"00{k}"
    else if k < 1000 then s!"0{k}"
    else s!"{k}"
  s!"{pad4 yr}-{pad2 m}-{pad2 d}T{pad2 hh}:{pad2 mm}:{pad2 ss}Z"

/-- Both sequence columns exist in imported stores. Two indexed endpoints avoid
    rescanning the entire transcript for each streamed fragment. -/
private def nextEventSeqSql : String :=
  "SELECT 1 + MAX(0, COALESCE((SELECT MAX(seq) FROM mission_events WHERE mission_id=?1 AND seq>0),0), " ++
  "COALESCE((SELECT MAX(sequence) FROM mission_events WHERE mission_id=?1),0));"

/-- Server start only (after the listen socket is bound, before any turn is launched):
    a mission still `active` with no surviving run belonged to a previous Core process.
    Left `active` it would look busy forever and its armed wake-up would never be
    admitted. `interrupted` is truthful and resumable. Never call this from a CLI or
    a second process: there, `active` local turns are owned by the running server. -/
def interruptTurnsLostToRestart (mDb : SqliteDb) : IO Nat := do
  -- Every "does this mission still have a live job" check correlates on `mission_id`. Without the
  -- index each one scanned the whole table per mission (27 s for the hung-node check on prod).
  discard <| execParamQuery mDb
    "CREATE INDEX IF NOT EXISTS idx_remote_node_jobs_mission ON remote_node_jobs(mission_id);" #[]
  let nowIso := formatEpochIso8601Utc (← coreEpochSec)
  -- Atomically interrupt every active non-client mission that has no surviving
  -- remote job (including missions whose only non-terminal `mission_runs` rows
  -- are local/non-remote rows belonging to the dead Core process), close those
  -- dead local run rows, and emit one durable `recovery_receipt` per mission.
  let txRes : Except String Nat ← mDb.mu.atomically do
    match ← sqliteExecRaw mDb.handle "BEGIN IMMEDIATE;" with
    | .error e => return .error e
    | .ok () =>
      let res ← execParamQueryUnlocked mDb
        ("UPDATE missions SET status='interrupted',terminal_reason='core_restarted',state_revision=state_revision+1,updated_at=?1 " ++
         "WHERE status='active' AND COALESCE(placement_kind,'')<>'client' " ++
         "AND NOT EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=missions.id AND r.execution_state NOT IN ('terminal','completed','failed','aborted') " ++
         "  AND (COALESCE(r.remote_job_id,'')<>'' OR COALESCE(r.owner_actor_id,'') LIKE 'remote-job:%' OR COALESCE(r.scope_unit,'') LIKE 'remote-node:%' OR COALESCE(r.remote_job_id,'')='' AND COALESCE(r.scope_unit,'')='' AND COALESCE(r.owner_actor_id,'')='')) " ++
         "AND NOT EXISTS (SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=missions.id AND j.state NOT IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted')) " ++
         "RETURNING id;") #[nowIso]
      -- Also settle local-scoped active missions whose non-terminal `mission_runs` row has a `local-proc:` / `local-run:` scope
      let localRes ← execParamQueryUnlocked mDb
        ("UPDATE missions SET status='interrupted',terminal_reason='core_restarted',state_revision=state_revision+1,updated_at=?1 " ++
         "WHERE status='active' AND COALESCE(placement_kind,'')<>'client' " ++
         "AND EXISTS (SELECT 1 FROM mission_runs r WHERE r.mission_id=missions.id AND r.execution_state NOT IN ('terminal','completed','failed','aborted') " ++
         "  AND COALESCE(r.remote_job_id,'')='' AND (COALESCE(r.owner_actor_id,'') LIKE 'local-%' OR COALESCE(r.scope_unit,'') LIKE 'local-%')) " ++
         "AND NOT EXISTS (SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=missions.id AND j.state NOT IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted')) " ++
         "RETURNING id;") #[nowIso]
      match res, localRes with
      | .ok rows1, .ok rows2 =>
        let mut lost : Array String := #[]
        for i in [1:rows1.size] do
          let mid := (rows1[i]![0]?).getD ""
          if !mid.isEmpty && !lost.contains mid then lost := lost.push mid
        for i in [1:rows2.size] do
          let mid := (rows2[i]![0]?).getD ""
          if !mid.isEmpty && !lost.contains mid then lost := lost.push mid
        for mid in lost do
          discard <| execParamQueryUnlocked mDb
            ("UPDATE mission_runs SET execution_state='terminal',terminal_reason='core_restarted',updated_at=?2 " ++
             "WHERE mission_id=?1 AND COALESCE(remote_job_id,'')='' AND execution_state NOT IN ('terminal','completed','failed','aborted');")
            #[mid, nowIso]
          discard <| execParamQueryUnlocked mDb
            "UPDATE mission_proxy_tokens SET revoked=1 WHERE mission_id=?1 AND revoked=0;" #[mid]
          let seqRes ← execParamQueryUnlocked mDb nextEventSeqSql #[mid]
          let nextSeq : UInt64 :=
            match seqRes with
            | .ok srs => (((srs[1]?.bind (·[0]?)).bind String.toNat?).getD 1).toUInt64
            | .error _ => 1
          discard <| execParamQueryUnlocked mDb
            "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload,created_at,timestamp) VALUES(?1,?2,?2,'recovery_receipt',?3,?4,?4);"
            #[mid, s!"{nextSeq}", "{\"status\":\"interrupted\",\"reason\":\"core_restarted\",\"reattached\":false}", nowIso]
        match ← sqliteExecRaw mDb.handle "COMMIT;" with
        | .ok () => return .ok lost.size
        | .error e =>
          discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
          return .error e
      | .error e, _ | _, .error e =>
        discard <| sqliteExecRaw mDb.handle "ROLLBACK;"
        return .error e
  match txRes with
  | .ok n => return n
  | .error _ => return 0

/-- Settle runs whose mission already reached a terminal or archived state.
    This is the periodic ownership backstop: a run can never outlive the mission
    that owns it. It deliberately leaves `awaiting_user` and `waiting_background`
    missions alone. -/
def reapOrphanedMissionRuns (mDb : SqliteDb) (nowAt : String) : IO Nat := do
  let res ← execParamQuery mDb
    ("UPDATE mission_runs SET execution_state='terminal',terminal_reason='orphaned_scope',updated_at=?1 " ++
     "WHERE execution_state NOT IN ('terminal','completed','failed','aborted') " ++
     "AND EXISTS (SELECT 1 FROM missions m WHERE m.id=mission_runs.mission_id " ++
     "AND m.status IN ('completed','cancelled','failed','not_feasible','acknowledged')) RETURNING mission_id;") #[nowAt]
  match res with
  | .ok rows => return rows.size - 1
  | .error _ => return 0

/-- Publish in-memory state only after SQLite commits, before releasing the DB mutex.
    The callback must not re-enter SQLite. -/
def withImmediateTxAndPublish {α : Type} (db : SqliteDb) (publish : IO Unit)
    (act : IO (Except String α)) : IO (Except String α) :=
  db.mu.atomically do
    if ← db.closedRef.get then return .error "sqlite_closed"
    match ← sqliteExecRaw db.handle "BEGIN IMMEDIATE;" with
    | .error e => return .error s!"tx_begin_failed:{e}"
    | .ok () =>
      let result ← try act catch e =>
        discard <| sqliteExecRaw db.handle "ROLLBACK;"
        throw e
      match result with
      | .ok v =>
        match ← sqliteExecRaw db.handle "COMMIT;" with
        | .ok () =>
          publish
          return .ok v
        | .error e =>
          discard <| sqliteExecRaw db.handle "ROLLBACK;"
          return .error s!"tx_commit_failed:{e}"
      | .error err =>
        discard <| sqliteExecRaw db.handle "ROLLBACK;"
        return .error err

/-- Execute `act` inside an atomic, mutex-serialized `BEGIN IMMEDIATE ... COMMIT` SQLite write transaction. -/
def withImmediateTx {α : Type} (db : SqliteDb) (act : IO (Except String α)) : IO (Except String α) :=
  withImmediateTxAndPublish db (pure ()) act

/-- Spawn the single ordered FIFO drainer task for `st.eventDispatchState?`. -/
private def spawnMissionEventDrainer
    (ref : IO.Ref (Array (UInt64 × (String → UInt64 → String → String → String → IO Unit))))
    (dMu : Std.Mutex MissionEventDispatchState) : IO Unit := do
  let popBatch : IO (Array PendingMissionEventNotice) :=
    dMu.atomically do
      let s ← get
      if s.queue.isEmpty then
        set { s with queue := #[], draining := false }
        return #[]
      else
        set { s with queue := #[], draining := true }
        return s.queue
  discard <| IO.asTask do
    let mut keepDraining := true
    while keepDraining do
      let batch ← popBatch
      if batch.isEmpty then
        keepDraining := false
      else
        let listeners ← ref.get
        for n in batch do
          for (_, cb) in listeners do
            try cb n.missionId n.seq n.eventType n.payloadJson n.createdAt catch _ => pure ()

/-- Derive a bounded (`<= 160` char) transient `mission_activity` label from `thinking` / `tool_call` events. -/
def deriveEventActivityLabel? (evType rawPayload : String) : Option String :=
  if evType == "thinking" then
    some "Thinking…"
  else if evType == "tool_call" then
    let tName :=
      match OrbBin.Json.parse rawPayload with
      | .ok jv =>
        let rawOpt : Option String :=
          match jv.fieldStr? "tool_name" with
          | some s => some s
          | none => jv.fieldStr? "name"
        match rawOpt with
        | some s =>
          let clean := s.trimAscii.toString
          if clean.isEmpty then "tool" else clean
        | none => "tool"
      | .error _ => "tool"
    let lbl := s!"Running {tName}"
    some (if lbl.length > 160 then (lbl.take 160).toString else lbl)
  else
    none

/-- Enqueue a synthetic `"__presentation__"` hint (`seq = 0`) onto the ordered live event
    dispatcher when at least one listener is registered, so `/api/control/sync` sessions with
    `set_presentation: true` receive `mission_presentation` updates on store/HTTP mutations. -/
def emitMissionPresentationNotice
    (st : CoreStore)
    (missionId kind : String)
    (ownerHint? : Option String := none)
    (sharedUids : Array String := #[])
    (btwParentId? : Option String := none)
    (activity? : Option String := none) : IO Unit := do
  if missionId.isEmpty then return
  match st.eventListenersRef?, st.eventDispatchState? with
  | some ref, some dMu =>
    if !(← ref.get).isEmpty then
      let mut fields : Array String := #[s!"\"kind\":{jsonEscape kind}"]
      if let some lbl := activity? then
        fields := fields.push ("\"label\":" ++ jsonEscape lbl)
      if let some ou := ownerHint? then
        if !ou.isEmpty then
          fields := fields.push s!"\"owner_uid\":{jsonEscape ou}"
      if !sharedUids.isEmpty then
        let arrStr := "[" ++ String.intercalate "," (sharedUids.toList.map jsonEscape) ++ "]"
        fields := fields.push s!"\"shared_uids\":{arrStr}"
      if let some bp := btwParentId? then
        if !bp.isEmpty then
          fields := fields.push s!"\"btw_parent_id\":{jsonEscape bp}"
      let payload := "{" ++ String.intercalate "," fields.toList ++ "}"
      let notice : PendingMissionEventNotice := {
        missionId := missionId
        seq := 0
        eventType := "__presentation__"
        payloadJson := payload
        createdAt := ""
      }
      let shouldSpawn : Bool ← dMu.atomically do
        let s ← get
        let nextQ := s.queue.push notice
        if s.draining then
          set { s with queue := nextQ, draining := true }
          return false
        else
          set { s with queue := nextQ, draining := true }
          return true
      if shouldSpawn then
        spawnMissionEventDrainer ref dMu
  | _, _ => pure ()

/-- Upsert a mission record into `missions.db`, persisting typed R2-B columns alongside the
    read-compatibility `tags` projection (`SM-02`) and `#1545` folder/placement columns. -/
def upsertMission (st : CoreStore) (m : MissionRecord) : IO (Except String Unit) := do
  if m.authorityMode != "readonly" && m.authorityMode != "writer" then
    return .error s!"invalid_authority_mode:{m.authorityMode}"
  if m.reservedDiskGib > maxReservedDiskGib then
    return .error s!"invalid_reserved_disk_gib:{m.reservedDiskGib}"
  let cleanedTags := (stripLegacyOrbFolderTags (parseStringJsonArray m.tagsJson)).1
  let compatTags :=
    projectCompatibilityTagsJson m.authorityMode m.placementKind m.supersededById m.orphanedAt m.reservedDiskGib
      cleanedTags
  let normFolder := normalizeMissionFolder m.folder
  let effCreated := if m.createdAt.isEmpty then m.updatedAt else m.createdAt
  let effWsId := if m.workspaceId.isEmpty then "00000000-0000-0000-0000-000000000000" else m.workspaceId
  let rev := if m.stateRevision == 0 then 1 else m.stateRevision
  let ownEp := if m.ownerEpoch == 0 then 1 else m.ownerEpoch
  let runGen := if m.runGeneration == 0 then 1 else m.runGeneration
  let bootEp := if m.nodeBootEpoch == 0 then 1 else m.nodeBootEpoch
  let sql :=
    "INSERT INTO missions(id,title,status,backend,model_override,model_effort,working_directory,project,folder,placement_revision,parent_mission_id,created_at,metadata_updated_at,workspace_id,short_description,updated_at,total_cost_cents,authority_mode,placement_kind,superseded_by_mission_id,orphaned_at,reserved_disk_gib,state_revision,owner_epoch,run_generation,node_boot_epoch,tags,track,repo,owner_user_id,goal_mode,goal_objective) " ++
    "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,NULLIF(?11,''),?12,NULLIF(?13,''),?14,NULLIF(?15,''),?16,?17,?18,?19,?20,?21,?22,?23,?24,?25,?26,?27,?28,?29,?30,?31,?32) " ++
    "ON CONFLICT(id) DO UPDATE SET title=excluded.title,status=excluded.status,backend=excluded.backend,model_override=excluded.model_override,model_effort=excluded.model_effort,working_directory=excluded.working_directory,project=excluded.project," ++
    "folder=CASE WHEN excluded.folder<>'' THEN excluded.folder ELSE missions.folder END," ++
    "placement_revision=CASE WHEN excluded.placement_revision>missions.placement_revision THEN excluded.placement_revision ELSE missions.placement_revision END," ++
    "parent_mission_id=COALESCE(excluded.parent_mission_id,missions.parent_mission_id)," ++
    "metadata_updated_at=COALESCE(excluded.metadata_updated_at,missions.metadata_updated_at)," ++
    "short_description=COALESCE(excluded.short_description,missions.short_description)," ++
    "updated_at=excluded.updated_at,total_cost_cents=excluded.total_cost_cents," ++
    "track=excluded.track,repo=excluded.repo,owner_user_id=CASE WHEN excluded.owner_user_id<>'' THEN excluded.owner_user_id ELSE missions.owner_user_id END,goal_mode=excluded.goal_mode,goal_objective=excluded.goal_objective;"
  let res ← execParamQuery st.missionsDb sql #[
    m.id, m.title, m.status, m.backend, m.modelOverride, m.modelEffort, m.workingDirectory, m.project,
    normFolder, s!"{m.placementRevision}", m.parentMissionId, effCreated, m.metadataUpdatedAt, effWsId, m.shortDescription,
    m.updatedAt, s!"{m.totalCostCents}", m.authorityMode, m.placementKind, m.supersededById, m.orphanedAt,
    s!"{m.reservedDiskGib}", s!"{rev}", s!"{ownEp}", s!"{runGen}", s!"{bootEp}", compatTags, m.track, m.repo, m.ownerUserId,
    if m.goalMode then "1" else "0", m.goalObjective
  ]
  if res.isOk then
    emitMissionPresentationNotice st m.id "mission_updated"
      (if m.ownerUserId.isEmpty then none else some m.ownerUserId)
      #[]
      (extractBtwParentIdFromTagsJson? compatTags)
  return res.map (fun _ => ())

/-- Insert a brand-new mission row (`POST /api/control/missions`), failing with `mission_already_exists`
    if `m.id` is already present so caller error-cleanup never mutates or deletes pre-existing missions. -/
private def insertNewMissionUnlocked (st : CoreStore) (m : MissionRecord) (historyJson : String) : IO (Except String Unit) := do
  if m.authorityMode != "readonly" && m.authorityMode != "writer" then
    return .error s!"invalid_authority_mode:{m.authorityMode}"
  if m.reservedDiskGib > maxReservedDiskGib then
    return .error s!"invalid_reserved_disk_gib:{m.reservedDiskGib}"
  let cleanedTags := (stripLegacyOrbFolderTags (parseStringJsonArray m.tagsJson)).1
  let compatTags :=
    projectCompatibilityTagsJson m.authorityMode m.placementKind m.supersededById m.orphanedAt m.reservedDiskGib
      cleanedTags
  let normFolder := normalizeMissionFolder m.folder
  let effCreated := if m.createdAt.isEmpty then m.updatedAt else m.createdAt
  let effWsId := if m.workspaceId.isEmpty then "00000000-0000-0000-0000-000000000000" else m.workspaceId
  let rev := if m.stateRevision == 0 then 1 else m.stateRevision
  let ownEp := if m.ownerEpoch == 0 then 1 else m.ownerEpoch
  let runGen := if m.runGeneration == 0 then 1 else m.runGeneration
  let bootEp := if m.nodeBootEpoch == 0 then 1 else m.nodeBootEpoch
  let existing ← execParamQueryUnlocked st.missionsDb "SELECT id FROM missions WHERE id=?1;" #[m.id]
  let .ok ers := existing | return .error "mission_exists_check_failed"
  if ers.size > 1 then
    return .error "mission_already_exists"
  let sql :=
    "INSERT INTO missions(id,title,status,backend,model_override,model_effort,working_directory,project,folder,placement_revision,parent_mission_id,created_at,metadata_updated_at,workspace_id,short_description,updated_at,total_cost_cents,authority_mode,placement_kind,superseded_by_mission_id,orphaned_at,reserved_disk_gib,state_revision,owner_epoch,run_generation,node_boot_epoch,tags,track,repo,owner_user_id,goal_mode,goal_objective,history_json) " ++
    "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,NULLIF(?11,''),?12,NULLIF(?13,''),?14,NULLIF(?15,''),?16,?17,?18,?19,?20,?21,?22,?23,?24,?25,?26,?27,?28,?29,?30,?31,?32,?33);"
  let res ← execParamQueryUnlocked st.missionsDb sql #[
    m.id, m.title, m.status, m.backend, m.modelOverride, m.modelEffort, m.workingDirectory, m.project,
    normFolder, s!"{m.placementRevision}", m.parentMissionId, effCreated, m.metadataUpdatedAt, effWsId, m.shortDescription,
    m.updatedAt, s!"{m.totalCostCents}", m.authorityMode, m.placementKind, m.supersededById, m.orphanedAt,
    s!"{m.reservedDiskGib}", s!"{rev}", s!"{ownEp}", s!"{runGen}", s!"{bootEp}", compatTags, m.track, m.repo, m.ownerUserId,
    if m.goalMode then "1" else "0", m.goalObjective, historyJson
  ]
  return res.map (fun _ => ())

def insertNewMission (st : CoreStore) (m : MissionRecord) : IO (Except String Unit) :=
  withImmediateTx st.missionsDb (insertNewMissionUnlocked st m "[]")

/-- Remove a mission that was refused before its creation committed, and tell live clients.
    The row exists and its first events are streamed while the dispatch is being admitted, so a
    client may already list it; a silent delete leaves a row that no later answer removes. Every
    unborn rollback (create, fork, `/btw`, MCP launch) goes through here and emits the same
    `mission_presentation` / `mission_deleted` notice as an explicit delete. -/
def discardUnbornMission (st : CoreStore) (missionId : String) : IO Unit := do
  if missionId.isEmpty then return
  let mut ownerUid := ""
  let mut btwParent? : Option String := none
  if let .ok rows ← execParamQuery st.missionsDb
      "SELECT COALESCE(owner_user_id,''), COALESCE(tags,'[]') FROM missions WHERE id=?1;" #[missionId] then
    if rows.size > 1 then
      ownerUid := (rows[1]![0]?).getD ""
      btwParent? := extractBtwParentIdFromTagsJson? ((rows[1]![1]?).getD "[]")
  discard <| withImmediateTx st.missionsDb do
    discard <| execParamQueryUnlocked st.missionsDb "DELETE FROM mission_events WHERE mission_id=?1;" #[missionId]
    discard <| execParamQueryUnlocked st.missionsDb "DELETE FROM mission_runs WHERE mission_id=?1;" #[missionId]
    execParamQueryUnlocked st.missionsDb "DELETE FROM missions WHERE id=?1;" #[missionId]
  emitMissionPresentationNotice st missionId "mission_deleted"
    (if ownerUid.isEmpty then none else some ownerUid) #[] btwParent?

/-- Record authoritative terminal evidence in `mission_terminal_evidence` (`SM-01`). -/
def upsertTerminalEvidence (st : CoreStore) (ev : TerminalEvidenceRecord) : IO (Except String Unit) := do
  let evJson :=
    s!"\{\"terminal_reason\":{jsonEscape ev.terminalReason},\"summary\":{jsonEscape ev.summary},\"artifact_ref\":{jsonEscape ev.artifactRef},\"verified\":{if ev.verified then "true" else "false"},\"recorded_at\":{jsonEscape ev.recordedAt}}"
  let res ← execParamQuery st.missionsDb
    "INSERT INTO mission_terminal_evidence(mission_id,terminal_reason,summary,artifact_ref,verified,evidence,recorded_at) VALUES(?1,?2,?3,?4,?5,?6,?7) ON CONFLICT(mission_id) DO UPDATE SET terminal_reason=excluded.terminal_reason,summary=excluded.summary,artifact_ref=excluded.artifact_ref,verified=excluded.verified,evidence=excluded.evidence,recorded_at=excluded.recorded_at;"
    #[ev.missionId, ev.terminalReason, ev.summary, ev.artifactRef, if ev.verified then "1" else "0", evJson, ev.recordedAt]
  return res.map (fun _ => ())

/-- Reusable transactional CAS state transition + durable outbox intent commit (`R2-C`, `SM-02`).
    Enforces `Orb.Kernel.epochFenceStep` over `(owner_epoch, run_generation, node_boot_epoch, state_revision)`
    and `Orb.Kernel.effectOutboxStep` (`op=0` Planned) for every atomically staged intent. -/
def commitTransitionWithIntents
    (st : CoreStore)
    (missionId : String)
    (expectedRev : UInt32)
    (liveOwnerEpoch liveRunGen liveBootEpoch writerOwnerEpoch : UInt64)
    (nextStatus nextAuthorityMode nextPlacementKind nextSupersededBy nextOrphanedAt : String)
    (nextReservedDiskGib : UInt64)
    (updatedAt : String)
    (intents : Array OutboxIntent := #[]) : IO (Except String UInt32) :=
  if nextAuthorityMode != "readonly" && nextAuthorityMode != "writer" then
    pure (.error s!"invalid_authority_mode:{nextAuthorityMode}")
  else if nextReservedDiskGib > maxReservedDiskGib then
    pure (.error s!"invalid_reserved_disk_gib:{nextReservedDiskGib}")
  else
    withImmediateTx st.missionsDb do
      let curRows ← execParamQueryUnlocked st.missionsDb
        "SELECT owner_epoch,run_generation,node_boot_epoch,state_revision,tags FROM missions WHERE id=?1;"
        #[missionId]
      let .ok rs := curRows | return .error "cas_select_failed"
      if rs.size ≤ 1 then
        return .error "mission_not_found"
      let r := rs[1]!
      let durOwner := ((r[0]?.bind String.toNat?).getD 1).toUInt64
      let durRun := ((r[1]?.bind String.toNat?).getD 1).toUInt64
      let durBoot := ((r[2]?.bind String.toNat?).getD 1).toUInt64
      let durRev := ((r[3]?.bind String.toNat?).getD 1).toUInt32
      let prevExtraTags := parseStringJsonArray ((r[4]?).getD "[]")
      let fenceWord := Orb.Kernel.epochFenceStep
        durOwner liveOwnerEpoch durRun liveRunGen durBoot liveBootEpoch durRev expectedRev writerOwnerEpoch
      let lo32 := (fenceWord &&& 0xFFFFFFFF).toUInt32
      let nextRev := (fenceWord >>> 32).toUInt32
      if (lo32 &&& 256) == 0 then
        let reason := lo32 &&& 0xFF
        return .error s!"cas_fence_rejected:{reason}:expected={expectedRev}:actual={durRev}"
      let compatTags := projectCompatibilityTagsJson
        nextAuthorityMode nextPlacementKind nextSupersededBy nextOrphanedAt nextReservedDiskGib prevExtraTags
      let upd ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET status=?2,authority_mode=?3,placement_kind=?4,superseded_by_mission_id=?5,orphaned_at=?6,reserved_disk_gib=?7,tags=?8,state_revision=?9,updated_at=?10 WHERE id=?1 AND state_revision=?11;"
        #[missionId, nextStatus, nextAuthorityMode, nextPlacementKind, nextSupersededBy, nextOrphanedAt,
          s!"{nextReservedDiskGib}", compatTags, s!"{nextRev}", updatedAt, s!"{durRev}"]
      let .ok _ := upd | return .error (match upd with | .error e => e | .ok _ => "cas_update_failed")
      let chg ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok crs := chg | return .error "cas_changes_failed"
      if ((crs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 == 0 then
        return .error s!"cas_conflict:expected={expectedRev}"
      for intent in intents do
        let attEp := if intent.attemptEpoch == 0 then liveBootEpoch else intent.attemptEpoch
        let outWord := Orb.Kernel.effectOutboxStep 3 0 0 1 attEp liveBootEpoch
        let outLo := (outWord &&& 0xFFFFFFFF).toUInt32
        if (outLo &&& 256) == 0 then
          return .error s!"outbox_plan_rejected:{outLo &&& 0xFF}"
        let ins ← execParamQueryUnlocked st.missionsDb
          "INSERT INTO effect_outbox(effect_id,mission_id,state_revision,intent_kind,payload_json,phase,delivered,attempt_epoch,created_at,updated_at) VALUES(?1,?2,?3,?4,?5,0,0,?6,?7,?7);"
          #[intent.effectId, missionId, s!"{nextRev}", intent.intentKind, intent.payloadJson, s!"{attEp}", updatedAt]
        if let .error e := ins then
          return .error e
      return .ok nextRev

/-- Advance a durable outbox effect (`Claim=1`, `Accept=2`, `RejectPreCommit=3`, `MarkUncertain=4`,
    `Reconcile=5`) gated by `Orb.Kernel.effectOutboxStep` (`StickyFence` blocks fresh retry on `Uncertain`). -/
def transitionOutboxEffect
    (st : CoreStore) (effectId : String) (op : UInt8)
    (attemptEpoch nodeBootEpoch : UInt64) (updatedAt : String) : IO (Except String (UInt8 × UInt8)) :=
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT phase,delivered FROM effect_outbox WHERE effect_id=?1;" #[effectId]
    let .ok rs := rows | return .error "outbox_select_failed"
    if rs.size ≤ 1 then return .error "outbox_not_found"
    let curPhase := ((rs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 |>.toUInt8
    let curDeliv := ((rs[1]?.bind (·[1]?)).bind String.toNat?).getD 0 |>.toUInt8
    let word := Orb.Kernel.effectOutboxStep curPhase curDeliv op 1 attemptEpoch nodeBootEpoch
    let lo32 := (word &&& 0xFFFFFFFF).toUInt32
    if (lo32 &&& 256) == 0 then
      return .error s!"outbox_transition_rejected:{lo32 &&& 0xFF}:phase={curPhase}:op={op}"
    let nextPhase := ((lo32 >>> 16) &&& 0xFF).toUInt8
    let nextDeliv := ((word >>> 32) &&& 0xFF).toUInt8
    let upd ← execParamQueryUnlocked st.missionsDb
      "UPDATE effect_outbox SET phase=?2,delivered=?3,attempt_epoch=?4,updated_at=?5 WHERE effect_id=?1 AND phase=?6;"
      #[effectId, s!"{nextPhase}", s!"{nextDeliv}", s!"{attemptEpoch}", updatedAt, s!"{curPhase}"]
    if let .error e := upd then return .error e
    return .ok (nextPhase, nextDeliv)

/-- Durable two-phase cross-DB (`missions.db` <-> `projects.db`) track/repository lease protocol (`SM-08`),
    gated by `Orb.Kernel.admissionStep`, `Orb.Kernel.verifyTrackHold`, and `Orb.Kernel.verifyRepoDisjoint`. -/
def acquireDispatchTrackLease (st : CoreStore) (req : DispatchLeaseRequest) : IO (Except String Unit) := do
  if req.projectSlug.isEmpty || req.track.isEmpty then
    return .error "lease_missing_project_or_track"
  if req.authorityMode != "readonly" && req.authorityMode != "writer" then
    return .error s!"invalid_authority_mode:{req.authorityMode}"
  if req.reservedDiskGib > maxReservedDiskGib then
    return .error s!"invalid_reserved_disk_gib:{req.reservedDiskGib}"
  let gibBytes : UInt64 := req.reservedDiskGib * 1073741824
  let admWord := Orb.Kernel.admissionStep 0 1 0 gibBytes req.freeDiskBytes
  if (admWord &&& 1) == 0 then
    return .error "lease_disk_budget_rejected"
  -- Phase 1: Durable `preparing` reservation intent in `missions.db`
  let prepRes ← withImmediateTx st.missionsDb do
    let ins ← execParamQueryUnlocked st.missionsDb
      "INSERT INTO dispatch_lease_intents(reservation_id,mission_id,project_slug,track,repo,authority_mode,reserved_disk_gib,phase,boot_epoch,created_at,updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,'preparing',?8,?9,?9);"
      #[req.reservationId, req.missionId, req.projectSlug, req.track, req.repo, req.authorityMode,
        s!"{req.reservedDiskGib}", s!"{req.bootEpoch}", req.nowAt]
    return ins.map (fun _ => ())
  if let .error e := prepRes then
    return .error e
  -- Phase 2: Atomic conflict check + lease insert in `projects.db`
  -- Track exclusivity is scoped to `project_slug`, while non-empty repository/PR writer exclusivity
  -- applies globally across all projects (`SM-08`), preventing cross-project PR writer split-brain.
  let projRes ← withImmediateTx st.projectsDb do
    let existing ← execParamQueryUnlocked st.projectsDb
      "SELECT project_slug,mission_id,track,repo,authority_mode,phase FROM project_track_leases WHERE phase IN ('preparing','active');"
      #[]
    let .ok rs := existing | return .error "project_lease_query_failed"
    for i in [1:rs.size] do
      let r := rs[i]!
      let otherProj := (r[0]?).getD ""
      let otherMid := (r[1]?).getD ""
      let otherTrack := (r[2]?).getD ""
      let otherRepo := (r[3]?).getD ""
      let otherMode := (r[4]?).getD "writer"
      let otherPhase := (r[5]?).getD "active"
      if otherMid != req.missionId then
        let inUnresolved : UInt8 := if otherPhase == "preparing" then 1 else 0
        let hasLiveOwner : UInt8 := if otherPhase == "active" then 1 else 0
        let holds := Orb.Kernel.verifyTrackHold inUnresolved 0 hasLiveOwner 0
        if holds == 1 then
          if otherProj == req.projectSlug && otherTrack == req.track && (req.authorityMode == "writer" || otherMode == "writer") then
            return .error s!"track_writer_conflict:{otherMid}"
          if req.authorityMode == "writer" && otherMode == "writer" then
            if otherProj == req.projectSlug && (!req.repo.isEmpty || !otherRepo.isEmpty) then
              let hKnown : UInt8 := if otherRepo.isEmpty then 0 else 1
              let tKnown : UInt8 := if req.repo.isEmpty then 0 else 1
              let sameRepo : UInt8 := if otherRepo == req.repo then 1 else 0
              if Orb.Kernel.verifyRepoDisjoint hKnown tKnown sameRepo == 0 then
                return .error s!"repo_writer_conflict:{otherMid}"
            else if !req.repo.isEmpty && !otherRepo.isEmpty then
              let sameRepo : UInt8 := if otherRepo == req.repo then 1 else 0
              if Orb.Kernel.verifyRepoDisjoint 1 1 sameRepo == 0 then
                return .error s!"repo_writer_conflict:{otherMid}"
    let ins ← execParamQueryUnlocked st.projectsDb
      "INSERT INTO project_track_leases(project_slug,track,reservation_id,mission_id,repo,authority_mode,phase,boot_epoch,updated_at) VALUES(?1,?2,?3,?4,?5,?6,'preparing',?7,?8) ON CONFLICT(project_slug,track,mission_id) DO UPDATE SET reservation_id=excluded.reservation_id,repo=excluded.repo,authority_mode=excluded.authority_mode,phase='preparing',boot_epoch=excluded.boot_epoch,updated_at=excluded.updated_at;"
      #[req.projectSlug, req.track, req.reservationId, req.missionId, req.repo, req.authorityMode, s!"{req.bootEpoch}", req.nowAt]
    return ins.map (fun _ => ())
  match projRes with
  | .error conflictErr =>
    discard <| withImmediateTx st.missionsDb do
      execParamQueryUnlocked st.missionsDb
        "UPDATE dispatch_lease_intents SET phase='rolled_back',updated_at=?2 WHERE reservation_id=?1;"
        #[req.reservationId, req.nowAt]
    return .error conflictErr
  | .ok () =>
    -- Phase 3: Promote intent to `active` in `missions.db` (source of truth), then promote `projects.db` row
    let actRes ← withImmediateTx st.missionsDb do
      let mRows ← execParamQueryUnlocked st.missionsDb
        "SELECT placement_kind,superseded_by_mission_id,orphaned_at,tags FROM missions WHERE id=?1;" #[req.missionId]
      let pk := match mRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "managed" | .error _ => "managed"
      let sb := match mRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
      let oa := match mRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
      let ex := match mRows with | .ok rs => parseStringJsonArray ((rs[1]?.bind (·[3]?)).getD "[]") | .error _ => #[]
      let leaseTags := projectCompatibilityTagsJson req.authorityMode pk sb oa req.reservedDiskGib ex
      let u1 ← execParamQueryUnlocked st.missionsDb
        "UPDATE dispatch_lease_intents SET phase='active',updated_at=?2 WHERE reservation_id=?1;"
        #[req.reservationId, req.nowAt]
      if let .error e := u1 then return .error e
      let u2 ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET project=?2,track=?3,repo=?4,authority_mode=?5,reserved_disk_gib=?6,tags=?8,state_revision=state_revision+1,updated_at=?7 WHERE id=?1;"
        #[req.missionId, req.projectSlug, req.track, req.repo, req.authorityMode, s!"{req.reservedDiskGib}", req.nowAt, leaseTags]
      return u2.map (fun _ => ())
    if let .error e := actRes then
      discard <| recoverDispatchLeases st.missionsDb st.projectsDb req.bootEpoch
      return .error e
    let projActRes ← withImmediateTx st.projectsDb do
      let pu ← execParamQueryUnlocked st.projectsDb
        "UPDATE project_track_leases SET phase='active',updated_at=?2 WHERE reservation_id=?1;"
        #[req.reservationId, req.nowAt]
      return pu.map (fun _ => ())
    match projActRes with
    | .ok () => return .ok ()
    | .error pe =>
      -- Phase 3b failed after the missions intent was promoted: roll the reservation back instead of
      -- leaving an active lease that the caller will treat as a failed admission.
      let rollbackTags := projectCompatibilityTagsJson req.authorityMode "managed" "" "" 0
      discard <| withImmediateTx st.missionsDb do
        let mRows ← execParamQueryUnlocked st.missionsDb
          "SELECT placement_kind,superseded_by_mission_id,orphaned_at,tags FROM missions WHERE id=?1;" #[req.missionId]
        let pk := match mRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "managed" | .error _ => "managed"
        let sb := match mRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
        let oa := match mRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
        let ex := match mRows with | .ok rs => parseStringJsonArray ((rs[1]?.bind (·[3]?)).getD "[]") | .error _ => #[]
        let rbTags := if mRows.isOk then projectCompatibilityTagsJson req.authorityMode pk sb oa 0 ex else rollbackTags
        discard <| execParamQueryUnlocked st.missionsDb
          "UPDATE dispatch_lease_intents SET phase='rolled_back',updated_at=?2 WHERE reservation_id=?1;"
          #[req.reservationId, req.nowAt]
        execParamQueryUnlocked st.missionsDb
          "UPDATE missions SET reserved_disk_gib=0,tags=?3,state_revision=state_revision+1,updated_at=?2 WHERE id=?1;"
          #[req.missionId, req.nowAt, rbTags]
      discard <| withImmediateTx st.projectsDb do
        execParamQueryUnlocked st.projectsDb
          "DELETE FROM project_track_leases WHERE reservation_id=?1;" #[req.reservationId]
      discard <| recoverDispatchLeases st.missionsDb st.projectsDb req.bootEpoch
      return .error pe

/-- Release an active cross-DB dispatch track lease cleanly across `projects.db` and `missions.db`. -/
def releaseDispatchTrackLease (st : CoreStore) (reservationId nowAt : String) : IO (Except String Unit) := do
  let pRes ← withImmediateTx st.projectsDb do
    let d ← execParamQueryUnlocked st.projectsDb
      "DELETE FROM project_track_leases WHERE reservation_id=?1;" #[reservationId]
    return d.map (fun _ => ())
  if let .error e := pRes then return .error e
  withImmediateTx st.missionsDb do
    let rows ← execParamQueryUnlocked st.missionsDb
      "SELECT mission_id,authority_mode,reserved_disk_gib FROM dispatch_lease_intents WHERE reservation_id=?1;" #[reservationId]
    let mid := match rows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "" | .error _ => ""
    let mode := match rows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "writer" | .error _ => "writer"
    let u1 ← execParamQueryUnlocked st.missionsDb
      "UPDATE dispatch_lease_intents SET phase='released',updated_at=?2 WHERE reservation_id=?1;"
      #[reservationId, nowAt]
    if let .error e := u1 then return .error e
    if !mid.isEmpty then
      let mRows ← execParamQueryUnlocked st.missionsDb
        "SELECT placement_kind,superseded_by_mission_id,orphaned_at,tags FROM missions WHERE id=?1;" #[mid]
      let pk := match mRows with | .ok rs => (rs[1]?.bind (·[0]?)).getD "managed" | .error _ => "managed"
      let sb := match mRows with | .ok rs => (rs[1]?.bind (·[1]?)).getD "" | .error _ => ""
      let oa := match mRows with | .ok rs => (rs[1]?.bind (·[2]?)).getD "" | .error _ => ""
      let ex := match mRows with | .ok rs => parseStringJsonArray ((rs[1]?.bind (·[3]?)).getD "[]") | .error _ => #[]
      let releasedTags := projectCompatibilityTagsJson mode pk sb oa 0 ex
      let u2 ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET reserved_disk_gib=0,tags=?3,state_revision=state_revision+1,updated_at=?2 WHERE id=?1;"
        #[mid, nowAt, releasedTags]
      if let .error e := u2 then return .error e
    return .ok ()

/-- Record mission opened timestamp (`mark_mission_opened` capability parity).
Opening is a read: it must not move `updated_at`, which orders the mission list. -/
def mark_mission_opened (st : CoreStore) (missionId openedAt : String) : IO (Except String Unit) := do
  let res ← execParamQuery st.missionsDb
    "UPDATE missions SET opened_at=?2 WHERE id=?1;" #[missionId, openedAt]
  return res.map (fun _ => ())

/-- Fetch one mission row, or `none` when it does not exist. -/
def getMission? (st : CoreStore) (missionId : String) : IO (Option MissionRecord) := do
  if missionId.isEmpty then return none
  match ← execParamQuery st.missionsDb
    ("SELECT id,title,status,backend,COALESCE(model_override,''),COALESCE(model_effort,''),working_directory," ++
     "COALESCE(project,''),updated_at,total_cost_cents,COALESCE(owner_user_id,''),COALESCE(placement_kind,'managed')," ++
     "COALESCE(authority_mode,'writer'),COALESCE(state_revision,1),COALESCE(tags,'[]'),COALESCE(folder,'')," ++
     "COALESCE(placement_revision,0),COALESCE(parent_mission_id,''),COALESCE(NULLIF(created_at,''),updated_at)," ++
     "COALESCE(metadata_updated_at,''),COALESCE(workspace_id,'00000000-0000-0000-0000-000000000000')," ++
     "COALESCE(short_description,''),COALESCE(track,''),COALESCE(NULLIF(github_pr,''),repo,'')," ++
     "COALESCE(run_generation,1),COALESCE(reserved_disk_gib,0),COALESCE(owner_epoch,1),COALESCE(node_boot_epoch,1),COALESCE(goal_mode,0),COALESCE(goal_objective,'') FROM missions WHERE id=?1;") #[missionId] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    let r := rows[1]!
    return some {
      id                := (r[0]?).getD ""
      title             := (r[1]?).getD ""
      status            := (r[2]?).getD ""
      backend           := (r[3]?).getD ""
      modelOverride     := (r[4]?).getD ""
      modelEffort       := (r[5]?).getD ""
      workingDirectory  := (r[6]?).getD ""
      project           := (r[7]?).getD ""
      updatedAt         := (r[8]?).getD ""
      totalCostCents    := (((r[9]?).bind String.toNat?).getD 0).toUInt64
      ownerUserId       := (r[10]?).getD ""
      placementKind     := (r[11]?).getD "managed"
      authorityMode     := (r[12]?).getD "writer"
      stateRevision     := (((r[13]?).bind String.toNat?).getD 1).toUInt32
      tagsJson          := (r[14]?).getD "[]"
      folder            := (r[15]?).getD ""
      placementRevision := (((r[16]?).bind String.toNat?).getD 0).toUInt64
      parentMissionId   := (r[17]?).getD ""
      createdAt         := (r[18]?).getD ""
      metadataUpdatedAt := (r[19]?).getD ""
      workspaceId       := (r[20]?).getD "00000000-0000-0000-0000-000000000000"
      shortDescription  := (r[21]?).getD ""
      track             := (r[22]?).getD ""
      repo              := (r[23]?).getD ""
      runGeneration     := (((r[24]?).bind String.toNat?).getD 1).toUInt64
      reservedDiskGib   := (((r[25]?).bind String.toNat?).getD 0).toUInt64
      ownerEpoch        := (((r[26]?).bind String.toNat?).getD 1).toUInt64
      nodeBootEpoch     := (((r[27]?).bind String.toNat?).getD 1).toUInt64
      goalMode          := (((r[28]?).bind String.toNat?).getD 0) != 0
      goalObjective     := (r[29]?).getD ""
    }

/-- List all mission status strings currently persisted in `missions.db`. -/
def listMissionStatuses (st : CoreStore) : IO (Except String (Array String)) := do
  let rows ← execParamQuery st.missionsDb "SELECT status FROM missions;" #[]
  return rows.map (fun rs =>
    if rs.size ≤ 1 then #[]
    else Id.run do
      let mut out : Array String := Array.mkEmpty (rs.size - 1)
      for i in [1:rs.size] do
        out := out.push ((rs[i]![0]?).getD "")
      return out)

/-- True when a single mission tag marks a `/btw` side session or its subagent. -/
def isBtwMissionTag (tag : String) : Bool :=
  tag == "side-question" || tag == "btw-subagent" || tag.startsWith "btw-parent:"

/-- True when a JSON tags array marks a `/btw` side session or its subagent. -/
def isBtwMissionTagsJson (tagsJson : String) : Bool :=
  (parseStringJsonArray tagsJson).any isBtwMissionTag

/-- List non-`/btw` mission status strings scoped to a specific `project` slug in `missions.db`.
    Side-question (`/btw`) sessions share an active workspace for read-only inspection and never
    consume a project's `parallel_missions` campaign slot. -/
def listProjectMissionStatuses (st : CoreStore) (proj : String) : IO (Except String (Array String)) := do
  let rows ← execParamQuery st.missionsDb "SELECT status, COALESCE(tags, '[]') FROM missions WHERE project=?1;" #[proj]
  return rows.map (fun rs =>
    if rs.size ≤ 1 then #[]
    else Id.run do
      let mut out : Array String := Array.mkEmpty (rs.size - 1)
      for i in [1:rs.size] do
        let r := rs[i]!
        let tagsJson := (r[1]?).getD "[]"
        if !isBtwMissionTagsJson tagsJson then
          out := out.push ((r[0]?).getD "")
      return out)

/-- Look up optional `parallel_missions` grant integer for `slug` in `projects.db`. -/
def queryProjectParallelMissions? (st : CoreStore) (slug : String) : IO (Option Int) := do
  if slug.isEmpty then return none
  match ← execParamQuery st.projectsDb "SELECT COALESCE(parallel_missions, 0) FROM project_grant WHERE slug=?1;" #[slug] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    return (rows[1]?.bind (·[0]?)).bind String.toInt?

private def isLeapYearUtc (y : Nat) : Bool :=
  (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)

private def daysInMonthUtc (y m : Nat) : Nat :=
  match m with
  | 1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
  | 4 | 6 | 9 | 11 => 30
  | 2 => if isLeapYearUtc y then 29 else 28
  | _ => 0

/-- Parse an ISO-8601 / RFC-3339 timestamp (`YYYY-MM-DDTHH:MM:SS[.fff](Z|±HH:MM)`) into `UInt64` UTC epoch seconds (`>= 0`). -/
def parseIso8601EpochU64? (s : String) : Option UInt64 := do
  if s.trimAscii.toString != s then none
  let (datePart, rest0) ← match s.splitOn "T" with
    | [d, t] => some (d, t)
    | _ => match s.splitOn "t" with
      | [d, t] => some (d, t)
      | _ => none
  let [yStr, mStr, dStr] := datePart.splitOn "-" | none
  if yStr.length != 4 || mStr.length != 2 || dStr.length != 2 then none
  if !yStr.all Char.isDigit || !mStr.all Char.isDigit || !dStr.all Char.isDigit then none
  let y ← yStr.toNat?
  let mo ← mStr.toNat?
  let da ← dStr.toNat?
  if y < 1970 || mo < 1 || mo > 12 || da < 1 || da > daysInMonthUtc y mo then none
  let (timePart, tzOffsetSec) ←
    if rest0.endsWith "Z" || rest0.endsWith "z" then
      some ((rest0.dropEnd 1).toString, (0 : Int))
    else if rest0.length > 6 then
      let tzSignPos := rest0.length - 6
      let pfx := (rest0.take tzSignPos).toString
      let sfx := (rest0.drop tzSignPos).toString
      let signChar := sfx.toList.headD ' '
      if signChar != '+' && signChar != '-' then none
      else
        match (sfx.drop 1).toString.splitOn ":" with
        | [ohS, omS] =>
          if ohS.length != 2 || omS.length != 2 || !ohS.all Char.isDigit || !omS.all Char.isDigit then none
          else
            let oh ← ohS.toNat?
            let om ← omS.toNat?
            if oh > 23 || om > 59 then none
            else
              let mag : Int := Int.ofNat (oh * 3600 + om * 60)
              some (pfx, if signChar == '+' then mag else -mag)
        | _ => none
    else none
  let baseTime ← match timePart.splitOn "." with
    | [h] => some h
    | [h, frac] =>
      if !frac.isEmpty && frac.all Char.isDigit then some h else none
    | _ => none
  let [hhS, mmS, ssS] := baseTime.splitOn ":" | none
  if hhS.length != 2 || mmS.length != 2 || ssS.length != 2 then none
  if !hhS.all Char.isDigit || !mmS.all Char.isDigit || !ssS.all Char.isDigit then none
  let hh ← hhS.toNat?
  let mm ← mmS.toNat?
  let ss ← ssS.toNat?
  if hh > 23 || mm > 59 || ss > 60 then none
  let mut yearDays : Nat := 0
  for yr in [1970:y] do
    yearDays := yearDays + (if isLeapYearUtc yr then 366 else 365)
  let mut monthDays : Nat := 0
  for mn in [1:mo] do
    monthDays := monthDays + daysInMonthUtc y mn
  let totalDays : Int := Int.ofNat (yearDays + monthDays + (da - 1))
  let utcSec : Int := totalDays * 86400 + Int.ofNat (hh * 3600 + mm * 60 + ss) - tzOffsetSec
  if utcSec < 0 then none else some utcSec.toNat.toUInt64

/-- Normalize any continuation timestamp string: if already valid ISO-8601, return canonical UTC `Z`;
    if decimal epoch seconds, format as ISO-8601 UTC (`YYYY-MM-DDTHH:MM:SSZ`). -/
def normalizeContinuationIso8601 (raw : String) (fallbackEpoch : UInt64 := 0) : String :=
  let t := raw.trimAscii.toString
  if let some ep := parseIso8601EpochU64? t then
    formatEpochIso8601Utc ep
  else if let some n := t.toNat? then
    formatEpochIso8601Utc n.toUInt64
  else
    formatEpochIso8601Utc fallbackEpoch

/-- Format continuation `next_at` JSON field value (`null` when job-triggered or `due == 0`,
    otherwise JSON-escaped ISO-8601 UTC `YYYY-MM-DDTHH:MM:SSZ`). -/
def renderContinuationNextAtJson (triggerKind : String) (dueEpoch : UInt64) : String :=
  if triggerKind == "job" || triggerKind == "durable_job_terminal" || triggerKind == "child_mission_terminal" || triggerKind == "github_pending" || dueEpoch == 0 then "null"
  else jsonEscape (formatEpochIso8601Utc dueEpoch)

/-- Map stored continuation `trigger_kind` to the client UI wire contract (`"time" | "job" | "delivery"`). -/
def renderContinuationApiTrigger (triggerKind : String) : String :=
  if triggerKind == "durable_job_terminal" then "job" else if triggerKind == "child_mission_terminal" then "child_mission" else triggerKind

-- Use the registering principal at every disclosure or claim, including after polling.
def githubWatchAllowedSql : String :=
  "(c.trigger_kind NOT IN ('github_pending','dependency_ready') OR (c.source='dependency' " ++
  "AND c.dependency_owner<>'' AND EXISTS(SELECT 1 FROM missions own JOIN users u ON u.id=own.owner_user_id " ++
  "WHERE own.id=c.mission_id AND own.owner_user_id=c.dependency_owner AND u.role='admin' AND u.disabled=0) " ++
  "AND NOT EXISTS(SELECT 1 FROM mission_shares s WHERE s.mission_id=c.mission_id)))"

/-- The list and detail projections show the same actionable recovery errors. -/
def visibleContinuationSql : String :=
  githubWatchAllowedSql ++ " AND " ++
  "(c.phase=1 OR (c.phase=2 AND c.run_generation>=COALESCE(m.run_generation,1)) " ++
  "OR (c.phase=3 AND c.error IN ('decision_delivery_uncertain','wakeup_delivery_uncertain') AND c.run_generation=m.run_generation))"

/-- `true` when `status` is one of `deadContinuationOwnerStatusesSql` (single source of truth). -/
def isDeadContinuationOwnerStatus (status : String) : Bool :=
  let s := status.trimAscii.toString
  !s.isEmpty && (deadContinuationOwnerStatusesSql.splitOn ",").any (· == s!"'{s}'")

/-- A turn that was prepared with write tools must not start once they were revoked
    (docs/specs/btw-full-access.md). `mode` is the authority the launch was built with; a revoke also
    marks submissions already on their way. A failed read refuses. Runs in the caller's transaction. -/
def launchRevokedUnlocked (st : CoreStore) (missionId mode jobId : String) : IO Bool := do
  match ← execParamQueryUnlocked st.missionsDb
      ("SELECT 1 WHERE (?2<>'readonly' AND EXISTS(SELECT 1 FROM missions m JOIN full_access_requests f ON f.mission_id=m.id " ++
       "WHERE m.id=?1 AND m.authority_mode='readonly' AND f.status='revoked')) " ++
       "OR EXISTS(SELECT 1 FROM remote_node_jobs j WHERE j.job_id=?3 AND json_valid(j.payload_json) " ++
       "AND json_extract(j.payload_json,'$.authority_revoked')=1);")
      #[missionId, mode, jobId] with
  | .ok rows => return rows.size > 1
  | .error _ => return true

/-- These one-shot retries use the scheduler clock but belong to a single run.
    Existing rows have an empty job_id just like ordinary timers. -/
def runRetrySources : List String :=
  ["empty-turn-retry", "transient-turn-retry", "antigravity-quota-failover", "antigravity-quota-wait", "google-ai-plan-failover"]

def runRetrySourcesSql : String :=
  String.intercalate "," (runRetrySources.map fun source => s!"'{source}'")

/-- Only this slot can be replaced, carried between turns or transferred.
    The prefix is a static SQL table alias (including the dot), never user input. -/
def missionTimerSql (aliasPrefix : String) : String :=
  aliasPrefix ++ "trigger_kind='time' AND COALESCE(" ++ aliasPrefix ++ "source,'') NOT IN (" ++ runRetrySourcesSql ++ ",'full-access')"

/-- Shared by restart and launch settlement. A run retry has its own occurrence
    identity, so another armed row cannot replace it. -/
def wakeupReplacedSql : String :=
  "EXISTS(SELECT 1 FROM mission_continuations n WHERE n.mission_id=c.mission_id AND n.phase=1 AND " ++
  "((" ++ missionTimerSql "c." ++ " AND " ++ missionTimerSql "n." ++ ") OR " ++
  "(c.trigger_kind<>'time' AND n.trigger_kind=c.trigger_kind AND n.job_id=c.job_id) OR " ++
  "(c.trigger_kind IN ('job','durable_job_terminal') AND n.trigger_kind IN ('job','durable_job_terminal') AND n.job_id=c.job_id))) "

/-- Retire the armed (`phase=1`) continuations of a mission whose owner can never resume
    (decision prompts keep their own lifecycle). Runs inside the caller's transaction. -/
def retireOwnerTerminalContinuationsUnlocked
    (st : CoreStore) (missionId updatedAt : String) : IO (Except String Unit) := do
  let r ← execParamQueryUnlocked st.missionsDb
    ("UPDATE mission_continuations SET phase=4, error='owner_terminal', updated_at=?2 " ++
     "WHERE mission_id=?1 AND phase=1 AND trigger_kind<>'decision_pending';")
    #[missionId, updatedAt]
  return r.map (fun _ => ())

/-- Target statuses that settle a `child_mission_terminal` continuation: the watched child
    blocked on input, ended its turn or is dead. -/
def settledChildContinuationTargetStatusesSql : String :=
  "'blocked','awaiting_user','interrupted','completed','succeeded'," ++ deadContinuationOwnerStatusesSql

/-- SQL predicate: the child watched by the `child_mission_terminal` continuation at `alias`
    has settled (ended its turn or is dead) or no longer exists. -/
def settledChildContinuationSql (alias : String) : String :=
  "(EXISTS(SELECT 1 FROM missions ch WHERE ch.id=" ++ alias ++ ".job_id AND COALESCE(ch.status,'') IN (" ++
  settledChildContinuationTargetStatusesSql ++ ") AND NOT (ch.status='awaiting_user' AND EXISTS(" ++
  "SELECT 1 FROM mission_continuations retry WHERE retry.mission_id=ch.id AND retry.phase IN (1,2) " ++
  "AND retry.run_generation=ch.run_generation AND retry.source IN (" ++ runRetrySourcesSql ++ ")))) OR (COALESCE(" ++ alias ++ ".job_id,'')<>'' AND " ++
  "NOT EXISTS(SELECT 1 FROM missions ch WHERE ch.id=" ++ alias ++ ".job_id)))"

/-- Direct children executing, queued, waiting for background work, or holding an armed
    continuation that can still fire, independent of the list response's filters and
    pagination. A continuation does not keep a terminal/archived child live, and a
    `child_mission_terminal` continuation only counts while its target child is unsettled.
    Uses parent alias `m`. -/
def liveChildrenCountSql : String :=
  "(SELECT COUNT(*) FROM missions child WHERE child.parent_mission_id=m.id AND (" ++
  "child.status IN ('active','running','starting','resuming','working','in_progress','processing','streaming','pending','queued','waiting_background') " ++
  "OR (COALESCE(child.status,'') NOT IN (" ++ deadContinuationOwnerStatusesSql ++ ") " ++
  "AND NOT (child.status='completed' AND COALESCE(child.terminal_reason,'')='remote_goal_complete') " ++
  "AND EXISTS (SELECT 1 FROM mission_continuations cc WHERE cc.mission_id=child.id AND cc.phase=1 " ++
  "AND COALESCE(cc.run_generation,1)=COALESCE(child.run_generation,1) " ++
  "AND (cc.trigger_kind NOT IN ('child_mission_terminal','child_mission') " ++
  "OR (COALESCE(cc.job_id,'')<>'' AND EXISTS (SELECT 1 FROM missions target WHERE target.id=cc.job_id " ++
  "AND COALESCE(target.status,'') NOT IN (" ++ settledChildContinuationTargetStatusesSql ++ "))))))))"

/-- Ordered autonomous choices for the mission at alias `m`. Resolved rows retain
    their resolution through claim, retry, and completion. -/
def autonomousDecisionsSql : String :=
  "(SELECT json_group_array(json(decision_resolution)) FROM (" ++
  "SELECT c.decision_resolution FROM mission_continuations c WHERE c.mission_id=m.id " ++
  "AND c.error<>'stale_run_generation' " ++
  "AND json_extract(c.decision_resolution,'$.reason') IN ('timeout','afk') " ++
  "ORDER BY json_extract(c.decision_resolution,'$.timestamp'), c.rowid))"

/-- Query filter options for `GET /api/control/missions` (`listMissionsJson`). -/
structure MissionListFilter where
  limit?           : Option Nat := none
  offset?          : Option Nat := none
  updatedSince?    : Option String := none
  status?          : Option String := none
  statusesFilter   : Array String := #[]
  sidebar          : Bool := false
  includeAncestors : Bool := false
  includeArchived  : Bool := true
  bootstrapAdminId : String := ""
  project?         : Option String := none
  unassignedOnly   : Bool := false
  projectPrefix?   : Option String := none
  folder?          : Option String := none
  folderPrefix?    : Option String := none
  track?           : Option String := none
  tag?             : Option String := none
  originSessionId? : Option String := none
  workspaceId?     : Option String := none
  deriving Repr, DecidableEq, Inhabited

/-- The current generation owns its job. A placement-only legacy row can supply
    the binding if no run owns it in an earlier generation of this mission. -/
def missionRemoteJobJoinSql : String :=
  " LEFT JOIN mission_runs job_run ON job_run.rowid=(SELECT r.rowid FROM mission_runs r " ++
  "WHERE r.mission_id=m.id AND r.generation=m.run_generation ORDER BY r.rowid DESC LIMIT 1) " ++
  "LEFT JOIN remote_node_jobs job ON job.mission_id=m.id AND job.job_id=CASE " ++
  "WHEN job_run.mission_id IS NOT NULL THEN NULLIF(job_run.remote_job_id,'') " ++
  "WHEN m.placement_job_id<>'' AND NOT EXISTS (SELECT 1 FROM mission_runs prior WHERE prior.mission_id=m.id " ++
  "AND prior.remote_job_id=m.placement_job_id) THEN m.placement_job_id END "

/-- SQL predicate: the `remote_node_jobs` row (`payload_json` column, optionally qualified)
    holds the operator force-slot reservation written by `forceQueuedRemoteJobForMission`. -/
def operatorForcedJobSql (payloadCol : String := "payload_json") : String :=
  s!"(json_valid({payloadCol}) AND json_extract({payloadCol},'$.operator_forced')=1)"

/-- Public execution evidence shared by list and single-mission reads. The
    node submission payload contains private dispatch metadata and is excluded. -/
def missionRemoteJobJsonSql : String :=
  "CASE WHEN job.job_id IS NULL THEN 'null' ELSE json_object(" ++
  "'job_id',job.job_id,'node_id',job.node_id,'node_state',job.state,'phase',CASE " ++
  "WHEN job.state IN ('succeeded','failed','cancelled','lost','terminal','completed','aborted') THEN 'finished' " ++
  "WHEN job.state='uncertain' THEN 'submit_ambiguous' " ++
  "WHEN job.state IN ('queued','running','launching') THEN 'observed' ELSE 'unobserved' END," ++
  "'lease_state',NULLIF(job_run.execution_state,''),'heartbeat_at',NULLIF(job.updated_at,'')," ++
  "'terminal_reason',CASE WHEN job_run.execution_state='terminal' THEN NULLIF(job_run.terminal_reason,'') END," ++
  s!"'forced',json(CASE WHEN {operatorForcedJobSql "job.payload_json"} THEN 'true' ELSE 'false' END)) END"

private def lineageBudget : Nat := 16

/-- Fetch the bounded evidence in the same SQLite snapshot as the viewed row.
    The usual unlinked case performs no subquery. Each destination must pass
    the same ownership, direct fork and viewer checks as the original read. -/
def missionLineageSql (viewerParam? : Option Nat) : String :=
  let scope := match viewerParam? with
    | none => ""
    | some p => s!" AND (x.owner_user_id=?{p} OR EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id=x.id AND s.user_id=?{p}))"
  "CASE WHEN COALESCE(m.superseded_by_mission_id,'')='' THEN '' ELSE (" ++
  "WITH RECURSIVE hops(id,rev,gen,status,next,depth) AS (" ++
  "SELECT m.id,m.state_revision,m.run_generation,m.status,m.superseded_by_mission_id,1 UNION ALL " ++
  "SELECT x.id,x.state_revision,x.run_generation,x.status,COALESCE(x.superseded_by_mission_id,''),h.depth+1 " ++
  "FROM hops h JOIN missions x ON x.id=h.next " ++
  s!"WHERE h.depth<{lineageBudget} AND h.status IN ('acknowledged','archived') AND h.next<>'' " ++
  "AND x.owner_user_id=m.owner_user_id AND x.parent_mission_id=h.id " ++
  "AND EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid(x.tags) THEN x.tags ELSE '[]' END) tag " ++
  "WHERE typeof(tag.key)='integer' AND tag.type='text' AND tag.value='fork-of:'||h.id)" ++ scope ++ ") " ++
  "SELECT json_group_array(json_object('id',id,'revision',rev,'generation',gen,'next',next)) " ++
  "FROM (SELECT * FROM hops ORDER BY depth)) END"

/-- Keep the source's own harness and job. Only a complete, confirmed path
    exposes destination identities. No unshared next ID leaves this adapter. -/
def missionLineageJson (id successor revision raw : String) : String := Id.run do
  let some rev := revision.toNat? | return "{\"kind\":\"incomplete\"}"
  let incomplete := s!"\{\"kind\":\"incomplete\",\"revision\":{rev}}"
  if successor.isEmpty then return s!"\{\"kind\":\"current\",\"revision\":{rev}}"
  let .ok (.arr rows) := OrbBin.Json.parse raw | return incomplete
  if rows.isEmpty || rows.size > lineageBudget then return incomplete
  let mut ids := #[id]
  let mut facts : List Orb.Lineage.Fact := []
  let mut path : Array JVal := #[]
  for i in [0:rows.size] do
    let row := rows[i]!
    let some source := row.fieldStr? "id" | return incomplete
    let some r := row.fieldNat? "revision" | return incomplete
    let some g := row.fieldNat? "generation" | return incomplete
    let some next := row.fieldStr? "next" | return incomplete
    if ids[i]? != some source || (i == 0 && (r != rev || next != successor)) then return incomplete
    if i > 0 then path := path.push (.obj #[("id", .str source), ("revision", JVal.nat r), ("generation", JVal.nat g)])
    ids := ids.push next
    facts := .confirmed (ids.idxOf source) r (if next.isEmpty then none else some (ids.idxOf next)) :: facts
  let ceiling := fun n => ((rows[n]?.bind (·.fieldNat? "revision")).getD 0)
  match Orb.Lineage.resolve facts ceiling 0 lineageBudget with
  | .current head =>
    if head != path.size || path.isEmpty then return incomplete
    return renderCompact (.obj #[("kind", .str "current"), ("revision", JVal.nat rev), ("path", .arr path)])
  | .incomplete _ => return incomplete
  | .conflict _ => return s!"\{\"kind\":\"conflict\",\"revision\":{rev}}"

/-- List missions from `missions.db` joined with `mission_terminal_evidence` as JSON (`SM-01`, `SM-02`),
    preserving `total_cost_cents` telemetry, typed authority/placement/revision columns, `#1545` folder/placement
    metadata, and unified `health_verdict`.
    When `callerUserId?` is `some uid`, strictly filters to `m.owner_user_id = uid` or `mission_shares` participation
    (never disclosing unowned/unshared missions even when the caller is `admin`!). -/
def listMissionsJson
    (st : CoreStore)
    (nodeBootEpoch? : Option UInt64 := none)
    (callerUserId? : Option String := none)
    (filter : MissionListFilter := {}) : IO (Except String String) := do
  let nodeBootEpoch := nodeBootEpoch?.getD st.bootEpoch
  let mut conds : Array String := #[]
  let mut params : Array String := #[]
  let viewerScope (row : String) := s!"({row}.owner_user_id = ?1 OR EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id = {row}.id AND s.user_id = ?1))"
  if let some uid := callerUserId? then
    params := params.push uid
    conds := conds.push (viewerScope "m")
  let mut hasUpdatedSince := false
  if let some rawSince := filter.updatedSince? then
    let cleanSince := rawSince.trimAscii.toString
    if !cleanSince.isEmpty then
      hasUpdatedSince := true
      params := params.push cleanSince
      let p := params.size
      conds := conds.push (
        s!"((CASE WHEN m.updated_at != '' AND NOT (m.updated_at GLOB '*[^0-9]*') THEN CAST(m.updated_at AS INTEGER) ELSE COALESCE(CAST(strftime('%s', m.updated_at) AS INTEGER), 0) END) >= " ++
        s!"(CASE WHEN ?{p} != '' AND NOT (?{p} GLOB '*[^0-9]*') THEN CAST(?{p} AS INTEGER) ELSE COALESCE(CAST(strftime('%s', ?{p}) AS INTEGER), 9223372036854775807) END) " ++
        s!"OR (COALESCE(m.metadata_updated_at,'') != '' AND COALESCE(m.metadata_updated_at,'') >= ?{p}))"
      )
  if !filter.statusesFilter.isEmpty then
    let mut phs : Array String := Array.mkEmpty filter.statusesFilter.size
    for stVal in filter.statusesFilter do
      params := params.push stVal
      phs := phs.push s!"?{params.size}"
    conds := conds.push s!"m.status IN ({String.intercalate "," phs.toList})"
  else if let some stVal := filter.status? then
    if !stVal.isEmpty then
      params := params.push stVal
      conds := conds.push s!"m.status = ?{params.size}"
  else if !filter.includeArchived then
    conds := conds.push "m.status NOT IN ('acknowledged','archived')"
  if filter.unassignedOnly then
    conds := conds.push "COALESCE(m.project,'') = ''"
  else if let some rawProj := filter.project? then
    let cleanProj := rawProj.trimAscii.toString
    if !cleanProj.isEmpty then
      match callerUserId? with
      | some uid =>
        let scopedProj :=
          if !filter.bootstrapAdminId.isEmpty && uid == filter.bootstrapAdminId then cleanProj
          else if cleanProj.startsWith (uid ++ ":") then cleanProj
          else s!"{uid}:{cleanProj}"
        let unoped :=
          if cleanProj.startsWith (uid ++ ":") then (cleanProj.drop (uid.length + 1)).toString else cleanProj
        params := params.push unoped
        let p1 := params.size
        params := params.push scopedProj
        let p2 := params.size
        params := params.push s!"%:{unoped}"
        let p3 := params.size
        conds := conds.push s!"(COALESCE(m.project,'') = ?{p1} OR COALESCE(m.project,'') = ?{p2} OR COALESCE(m.project,'') LIKE ?{p3})"
      | none =>
        params := params.push cleanProj
        conds := conds.push s!"COALESCE(m.project,'') = ?{params.size}"
  if let some pfx := filter.projectPrefix? then
    if !pfx.isEmpty then
      params := params.push pfx
      let pIdx := params.size
      conds := conds.push s!"(COALESCE(m.project,'') = ?{pIdx} OR COALESCE(m.project,'') LIKE (?{pIdx} || '/%'))"
  if let some fld := filter.folder? then
    params := params.push (normalizeMissionFolder fld)
    conds := conds.push s!"COALESCE(m.folder,'') = ?{params.size}"
  if let some fpfx := filter.folderPrefix? then
    let normPfx := normalizeMissionFolder fpfx
    if !normPfx.isEmpty then
      params := params.push normPfx
      let pIdx := params.size
      conds := conds.push s!"(COALESCE(m.folder,'') = ?{pIdx} OR COALESCE(m.folder,'') LIKE (?{pIdx} || '/%'))"
  if let some trk := filter.track? then
    if !trk.isEmpty then
      params := params.push trk
      conds := conds.push s!"COALESCE(m.track,'') = ?{params.size}"
  if let some osid := filter.originSessionId? then
    if !osid.isEmpty then
      params := params.push osid
      conds := conds.push s!"COALESCE(m.origin_session_id,'') = ?{params.size}"
  if let some wsid := filter.workspaceId? then
    if !wsid.isEmpty then
      params := params.push wsid
      conds := conds.push s!"COALESCE(m.workspace_id,'') = ?{params.size}"
  -- Rank visible, unfinished rows separately. A busy sibling folder cannot consume
  -- this folder's budget, and the expensive projection runs only for winners.
  let sidebar := filter.sidebar && !hasUpdatedSince && filter.tag?.isNone &&
    (filter.unassignedOnly || !(filter.project?.getD "").trimAscii.toString.isEmpty)
  if sidebar then
    -- A transferred conversation is still filed here when its last answer finishes.
    -- Require the source's authoritative replacement pointer, not a fork tag alone.
    let sourceScope := if callerUserId?.isSome then " AND " ++ viewerScope "src" else ""
    conds := conds.push ("(m.status NOT IN ('completed','succeeded','cancelled','canceled','acknowledged','archived','deleted') " ++
      "OR (m.status='completed' AND EXISTS (SELECT 1 FROM missions src WHERE src.id=m.parent_mission_id " ++
      "AND src.superseded_by_mission_id=m.id" ++ sourceScope ++ ")))")
    conds := conds.push "COALESCE(m.superseded_by_mission_id,'')=''"
    -- Preserve the sidebar's seven-day recovery window for stopped work.
    conds := conds.push "(m.status NOT IN ('failed','interrupted','paused','blocked') OR julianday(m.updated_at) >= julianday('now','-7 days'))"
  let whereClause :=
    if conds.isEmpty then ""
    else "WHERE " ++ String.intercalate " AND " conds.toList ++ " "
  let whereClause := if sidebar then
      let budget := max 1 (min 200 (filter.limit?.getD 200))
      "WHERE m.id IN (SELECT id FROM (SELECT m.id,ROW_NUMBER() OVER (" ++
        "PARTITION BY COALESCE(m.folder,''), (m.status='completed') ORDER BY " ++
        "CASE WHEN m.status='awaiting_user' THEN 0 " ++
        "WHEN m.status IN ('active','running','pending','queued','resuming','starting','waiting_background') THEN 1 ELSE 2 END," ++
        "m.updated_at DESC,m.id ASC) AS position FROM missions m " ++ whereClause ++
        s!") WHERE position <= {budget}) "
    else whereClause
  let mut tailClause := "ORDER BY m.updated_at DESC, m.id ASC"
  if !sidebar && !hasUpdatedSince && filter.tag?.isNone then
    if let some lim := filter.limit? then
      let clampedLim := max 1 (min 1000 lim)
      params := params.push s!"{clampedLim}"
      tailClause := tailClause ++ s!" LIMIT CAST(?{params.size} AS INTEGER)"
      let off := filter.offset?.getD 0
      if off > 0 then
        params := params.push s!"{off}"
        tailClause := tailClause ++ s!" OFFSET CAST(?{params.size} AS INTEGER)"
    else if let some off := filter.offset? then
      if off > 0 then
        params := params.push s!"{off}"
        tailClause := tailClause ++ s!" LIMIT -1 OFFSET CAST(?{params.size} AS INTEGER)"
  -- Ancestors are context outside the requested page. Recheck the same viewer
  -- scope at every link, before reading the next parent of a shared mission.
  let (prefixSql, selection) :=
    if filter.includeAncestors && filter.limit?.isSome && !hasUpdatedSince && filter.tag?.isNone then
      let scope := if callerUserId?.isSome then " AND " ++ viewerScope "m" else ""
      let prefixSql := "WITH RECURSIVE page(id,parent) AS (SELECT m.id,m.parent_mission_id FROM missions m " ++
        whereClause ++ tailClause ++ "), lineage(id,parent,depth) AS (SELECT id,parent,0 FROM page UNION " ++
        "SELECT m.id,m.parent_mission_id,l.depth+1 FROM lineage l JOIN missions m ON m.id=l.parent " ++
        "WHERE l.depth<8" ++ scope ++ ") "
      (prefixSql, "WHERE m.id IN (SELECT id FROM lineage) ORDER BY m.updated_at DESC, m.id ASC;")
    else ("", whereClause ++ tailClause ++ ";")
  let sql := prefixSql ++
    "SELECT m.id,m.title,m.status,m.backend,COALESCE(m.model_override,'') AS model_override," ++
    "COALESCE(m.model_effort,'') AS model_effort,m.working_directory,m.updated_at,m.total_cost_cents," ++
    "m.authority_mode,m.placement_kind,m.superseded_by_mission_id,m.orphaned_at,m.reserved_disk_gib," ++
    "m.state_revision,m.node_boot_epoch,COALESCE(m.terminal_reason,'') AS mission_term_reason," ++
    "COALESCE(e.terminal_reason,'') AS ev_reason,COALESCE(e.summary,'') AS ev_summary," ++
    "COALESCE(e.artifact_ref,'') AS ev_artifact,COALESCE(e.recorded_at,'') AS ev_recorded_at," ++
    "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal') AS live_runs," ++
    "EXISTS(SELECT 1 FROM mission_events ev WHERE ev.mission_id=m.id LIMIT 1) AS ev_cnt," ++
    "m.tags," ++
    "(SELECT COUNT(*) FROM mission_continuations c WHERE c.mission_id=m.id AND c.phase=1) AS armed_wakeups," ++
    "COALESCE(e.verified,1) AS ev_verified," ++
    "COALESCE(m.owner_user_id,'') AS owner_user_id," ++
    "COALESCE((SELECT u.username FROM users u WHERE u.id = m.owner_user_id),'') AS owner_username," ++
    "COALESCE(m.project,'') AS project_slug," ++
    "COALESCE(m.folder,'') AS folder," ++
    "COALESCE(m.placement_revision,0) AS placement_revision," ++
    "COALESCE(m.parent_mission_id,'') AS parent_mission_id," ++
    "COALESCE(NULLIF(m.created_at,''),m.updated_at) AS created_at," ++
    "COALESCE(m.metadata_updated_at,'') AS metadata_updated_at," ++
    "COALESCE(m.short_description,'') AS short_description," ++
    "COALESCE(NULLIF(m.github_pr,''),m.repo,'') AS github_pr," ++
    "COALESCE(m.workspace_id,'00000000-0000-0000-0000-000000000000') AS workspace_id," ++
    "COALESCE(m.workspace_name,'') AS workspace_name," ++
    "COALESCE(m.track,'') AS track," ++
    "COALESCE(m.origin,'') AS origin," ++
    "COALESCE(m.origin_session_id,'') AS origin_session_id," ++
    "COALESCE(m.agent,'') AS agent," ++
    "COALESCE(m.resumable,0) AS resumable," ++
    liveChildrenCountSql ++ " AS live_children_count," ++
    autonomousDecisionsSql ++ " AS autonomous_decisions," ++ missionRemoteJobJsonSql ++ ",m.run_generation," ++
    missionLineageSql (callerUserId?.map fun _ => 1) ++ ",COALESCE(m.goal_mode,0) AS goal_mode " ++
    "FROM missions m LEFT JOIN mission_terminal_evidence e ON e.mission_id = m.id " ++ missionRemoteJobJoinSql ++
    selection
  let rows ← execParamQuery st.missionsDb sql params
  let .ok rs := rows | return .error (match rows with | .error e => e | .ok _ => "missions_query_failed")
  if rs.size ≤ 1 then
    return .ok "[]"
  let mut returnedMids : Array String := Array.mkEmpty (rs.size - 1)
  for i in [1:rs.size] do
    returnedMids := returnedMids.push (rs[i]![0]?.getD "")
  -- An ancestor-expanded page can exceed 200. Keep metadata reads scoped up
  -- to SQLite’s portable 999-parameter limit.
  let useScopedIn := returnedMids.size ≤ 999
  let inPlaceholders :=
    if useScopedIn then
      String.intercalate "," ((List.range returnedMids.size).map (fun k => s!"?{k + 1}"))
    else ""
  let inParams := if useScopedIn then returnedMids else #[]
  let shareSql :=
    if useScopedIn then
      s!"SELECT s.mission_id, s.user_id, COALESCE(u.username,''), s.created_at FROM mission_shares s LEFT JOIN users u ON u.id = s.user_id WHERE s.mission_id IN ({inPlaceholders}) ORDER BY s.created_at ASC, s.user_id ASC;"
    else
      "SELECT s.mission_id, s.user_id, COALESCE(u.username,''), s.created_at FROM mission_shares s LEFT JOIN users u ON u.id = s.user_id ORDER BY s.created_at ASC, s.user_id ASC;"
  let shareRows ← execParamQuery st.missionsDb shareSql inParams
  let sharesMap : Std.HashMap String (Array String) := Id.run do
    let mut m : Std.HashMap String (Array String) := {}
    if let .ok srs := shareRows then
      for si in [1:srs.size] do
        let sr := srs[si]!
        let mid := (sr[0]?).getD ""
        let suid := (sr[1]?).getD ""
        let suname := (sr[2]?).getD ""
        let scat := (sr[3]?).getD ""
        let entry := s!"\{\"user_id\":{jsonEscape suid},\"username\":{jsonEscape suname},\"created_at\":{jsonEscape scat}}"
        m := m.insert mid (((m[mid]?).getD #[]).push entry)
    return m
  let contSql :=
    "SELECT c.mission_id,c.id,c.phase,c.due_epoch,c.trigger_kind,c.reason,c.source,c.error,c.recurrence " ++
    "FROM mission_continuations c JOIN missions m ON m.id=c.mission_id WHERE " ++
    (if useScopedIn then s!"c.mission_id IN ({inPlaceholders}) AND " else "") ++
    visibleContinuationSql ++ " ORDER BY c.due_epoch ASC, c.id ASC;"
  let contRows ← execParamQuery st.missionsDb contSql inParams
  let contMap : Std.HashMap String (Array String) := Id.run do
    let mut m : Std.HashMap String (Array String) := {}
    if let .ok crs := contRows then
      for ci in [1:crs.size] do
        let cr := crs[ci]!
        let mid := (cr[0]?).getD ""
        let cid := (cr[1]?).getD ""
        let cphase := ((cr[2]?.bind String.toNat?).getD 1).toUInt8
        let cdue := (cr[3]?.bind String.toNat?).getD 0
        let ctrig := (cr[4]?).getD "time"
        let creason := (cr[5]?).getD ""
        let csrc := (cr[6]?).getD ""
        let cerr := (cr[7]?).getD ""
        let crec := (cr[8]?).getD ""
        let cstate :=
          if cphase == 2 then (if ctrig == "delivery" then "waiting_for_client" else "queued")
          else if cphase == 3 then "error"
          else "scheduled"
        let srcJson := if csrc.isEmpty then "" else s!",\"source\":{jsonEscape csrc}"
        let errJson := if cerr.isEmpty then "" else s!",\"error\":{jsonEscape cerr}"
        let recJson := if crec.isEmpty then "" else s!",\"recurrence\":{jsonEscape crec}"
        let entry :=
          s!"\{\"id\":{jsonEscape cid},\"state\":{jsonEscape cstate}," ++
          s!"\"next_at\":{renderContinuationNextAtJson ctrig cdue.toUInt64},\"trigger\":{jsonEscape (renderContinuationApiTrigger ctrig)},\"reason\":{jsonEscape creason}{srcJson}{errJson}{recJson}}"
        m := m.insert mid (((m[mid]?).getD #[]).push entry)
    return m
  let outStr : String := Id.run do
    let mut items : Array String := Array.mkEmpty (rs.size - 1)
    let mut seenTagMatched : Nat := 0
    let tagSkip := if filter.tag?.isSome then filter.offset?.getD 0 else 0
    for i in [1:rs.size] do
      let r := rs[i]!
      let rawTags := r[23]?.getD "[]"
      let tagOk :=
        match filter.tag? with
        | none => true
        | some wantTag => (parseStringJsonArray rawTags).contains wantTag
      if tagOk then
        let withinWindow :=
          if filter.tag?.isNone then true
          else
            let afterOffset := seenTagMatched ≥ tagSkip
            let beforeLimit :=
              match filter.limit? with
              | none => true
              | some lim => items.size < lim
            afterOffset && beforeLimit
        seenTagMatched := seenTagMatched + 1
        if withinWindow then
          let c0 := r[0]?.getD ""
          let c1 := r[1]?.getD ""
          let c2 := r[2]?.getD ""
          let c3 := r[3]?.getD ""
          let c4 := r[4]?.getD ""
          let c5 := r[5]?.getD ""
          let c6 := r[6]?.getD ""
          -- Some writers store `updated_at` as epoch seconds; clients order rows by
          -- parsing it as ISO-8601, so an epoch reads as the oldest copy and a stale
          -- one (e.g. with the pre-rename title) wins. Always emit ISO-8601.
          let c7 := match (r[7]?.getD "").trimAscii.toString.toNat? with
            | some ep => formatEpochIso8601Utc ep.toUInt64
            | none => r[7]?.getD ""
          let total_cost_cents := (r[8]?.bind String.toNat?).getD 0
          let authMode := r[9]?.getD "writer"
          let placeKind := r[10]?.getD "managed"
          let superBy := r[11]?.getD ""
          let orphAt := r[12]?.getD ""
          let diskGib := (r[13]?.bind String.toNat?).getD 0
          let stateRev := (r[14]?.bind String.toNat?).getD 1
          let rowBoot := ((r[15]?.bind String.toNat?).getD 1).toUInt64
          let mTermReason := r[16]?.getD ""
          let evReason := r[17]?.getD ""
          let evSummary := r[18]?.getD ""
          let evArtifact := r[19]?.getD ""
          let evRecorded := r[20]?.getD ""
          let liveRuns := (r[21]?.bind String.toNat?).getD 0
          let evCnt := (r[22]?.bind String.toNat?).getD 0
          let armedWakeups := (r[24]?.bind String.toNat?).getD 0
          let evVerified := ((r[25]?.bind String.toNat?).getD 1) != 0
          let ownerUid := r[26]?.getD ""
          let ownerUname := r[27]?.getD ""
          let rawProjSlug := r[28]?.getD ""
          let projSlug :=
            match callerUserId? with
            | some uid =>
              if !rawProjSlug.isEmpty && rawProjSlug.startsWith (uid ++ ":") then
                (rawProjSlug.drop (uid.length + 1)).toString
              else if !filter.bootstrapAdminId.isEmpty && uid == filter.bootstrapAdminId then
                rawProjSlug
              else
                match rawProjSlug.splitOn ":" with
                | [_, rest] => rest
                | _ => rawProjSlug
            | none => rawProjSlug
          let folderVal := normalizeMissionFolder (r[29]?.getD "")
          let placeRev := (r[30]?.bind String.toNat?).getD 0
          let parentMid := r[31]?.getD ""
          let createdAtVal := r[32]?.getD c7
          let metaUpdVal := r[33]?.getD ""
          let shortDescVal := r[34]?.getD ""
          let ghPrVal := r[35]?.getD ""
          let wsIdVal := r[36]?.getD "00000000-0000-0000-0000-000000000000"
          let wsNameVal := r[37]?.getD ""
          let trackVal := r[38]?.getD ""
          let originVal := r[39]?.getD ""
          let originSessVal := r[40]?.getD ""
          let agentVal := r[41]?.getD ""
          let resumableBool := ((r[42]?.bind String.toNat?).getD 0) != 0
          let liveChildrenCount := (r[43]?.bind String.toNat?).getD 0
          let projJson := if projSlug.isEmpty then "null" else jsonEscape projSlug
          let parentJson := if parentMid.isEmpty then "null" else jsonEscape parentMid
          let metaUpdJson := if metaUpdVal.isEmpty then "null" else jsonEscape metaUpdVal
          let shortDescJson := if shortDescVal.isEmpty then "null" else jsonEscape shortDescVal
          let wsNameJson := if wsNameVal.isEmpty then "null" else jsonEscape wsNameVal
          let originJson := if originVal.isEmpty then "null" else jsonEscape originVal
          let originSessJson := if originSessVal.isEmpty then "null" else jsonEscape originSessVal
          let agentJson := if agentVal.isEmpty then "null" else jsonEscape agentVal
          let viewerRole :=
            match callerUserId? with
            | some uid => if ownerUid == uid then "owner" else "participant"
            | none => "owner"
          let shItems := (sharesMap[c0]?).getD #[]
          let sharedWithJson := "[" ++ String.intercalate "," shItems.toList ++ "]"
          let effReason := if !evReason.isEmpty then evReason else mTermReason
          let hasEv := !evRecorded.isEmpty || !evReason.isEmpty
          let verdict := deriveMissionHealthVerdict
            c2 effReason orphAt superBy placeKind
            (rowBoot == nodeBootEpoch) false (liveRuns > 0) (evCnt > 0) (armedWakeups > 0) hasEv
          let evJson :=
            if hasEv then
              s!"\{\"terminal_reason\":{jsonEscape evReason},\"summary\":{jsonEscape evSummary},\"artifact_ref\":{jsonEscape evArtifact},\"verified\":{if evVerified then "true" else "false"},\"recorded_at\":{jsonEscape evRecorded}}"
            else "null"
          let cItems := (contMap[c0]?).getD #[]
          let contJson := s!"\{\"count\":{cItems.size},\"items\":[{String.intercalate "," cItems.toList}]}"
          let tagsOut :=
            if rawTags.startsWith "[" then rawTags
            else projectCompatibilityTagsJson authMode placeKind superBy orphAt diskGib.toUInt64
          let goalMode := ((r[48]?.bind String.toNat?).getD 0) != 0
          let termReasonField :=
            if goalMode || (!mTermReason.isEmpty && (c2 == "interrupted" || c2 == "failed" || c2 == "cancelled" || c2 == "canceled" || c2 == "not_feasible" || (c2 == "awaiting_user" && mTermReason == "awaiting_wakeup")))
            then s!",\"terminal_reason\":{jsonEscape mTermReason}" else ""
          items := items.push (
            s!"\{\"id\":{jsonEscape c0},\"title\":{jsonEscape c1},\"status\":{jsonEscape c2},\"backend\":{jsonEscape c3}," ++
            s!"\"model_override\":{jsonEscape c4},\"model_effort\":{jsonEscape c5},\"working_directory\":{jsonEscape c6}," ++
            s!"\"project\":{projJson},\"folder\":{jsonEscape folderVal},\"placement_revision\":{placeRev}," ++
            s!"\"parent_mission_id\":{parentJson},\"live_children_count\":{liveChildrenCount},\"created_at\":{jsonEscape createdAtVal},\"updated_at\":{jsonEscape c7}," ++
            s!"\"metadata_updated_at\":{metaUpdJson},\"short_description\":{shortDescJson},\"github_pr\":{jsonEscape ghPrVal}," ++
            s!"\"workspace_id\":{jsonEscape wsIdVal},\"workspace_name\":{wsNameJson},\"track\":{jsonEscape trackVal}," ++
            s!"\"origin\":{originJson},\"origin_session_id\":{originSessJson},\"agent\":{agentJson}," ++
            s!"\"resumable\":{if resumableBool then "true" else "false"},\"total_cost_cents\":{total_cost_cents}," ++
            s!"\"authority_mode\":{jsonEscape authMode},\"placement_kind\":{jsonEscape placeKind}," ++
            s!"\"superseded_by_mission_id\":{jsonEscape superBy},\"orphaned_at\":{jsonEscape orphAt}," ++
            s!"\"lineage\":{missionLineageJson c0 superBy (r[14]?.getD "") (r[47]?.getD "")}," ++
            s!"\"reserved_disk_gib\":{diskGib},\"state_revision\":{stateRev}," ++
            s!"\"viewer_role\":{jsonEscape viewerRole},\"owner_username\":{jsonEscape ownerUname},\"shared_with\":{sharedWithJson}," ++
            s!"\"autonomous_decisions\":{r[44]?.getD "[]"},\"remote_job\":{r[45]?.getD "null"},\"run_generation\":{(r[46]?.bind String.toNat?).getD 1}," ++
            s!"\"goal_mode\":{if goalMode then "true" else "false"}," ++
            s!"\"health_verdict\":{jsonEscape verdict},\"terminal_evidence\":{evJson},\"continuation\":{contJson},\"tags\":{tagsOut}{termReasonField}}"
          )
    return "[" ++ String.intercalate "," items.toList ++ "]"
  return .ok outStr

/-- Check whether `status` permits starting a machine transfer. -/
def isStatusMovable (status : String) : Bool :=
  status == "awaiting_user" || status == "completed" || status == "failed" ||
  status == "interrupted" || status == "paused" || status == "blocked" ||
  status == "not_feasible" || status == "acknowledged" || status == "waiting_rate_limit"

/-- Statuses whose mission still owns a live turn or live background work. -/
def isLiveMissionStatus (status : String) : Bool :=
  status == "active" || status == "pending" || status == "waiting_background"

/-- The node's terminal receipt for the job identified by the same run/placement
    binding used by remote cancellation. A stop may already have advanced the
    mission generation while closing the lease for its source job. -/
private def transferSourceReceiptsSql : String :=
  let terminal := "('succeeded','failed','cancelled','lost','terminal','completed','aborted')"
  "WITH src(jid) AS (SELECT COALESCE((SELECT COALESCE(NULLIF(r.remote_job_id,'')," ++
  "CASE WHEN r.owner_actor_id LIKE 'remote-job:%' THEN substr(r.owner_actor_id,12) END) " ++
  "FROM mission_runs r WHERE r.mission_id=m.id ORDER BY generation DESC,rowid DESC LIMIT 1)," ++
  "NULLIF(m.placement_job_id,'')) FROM missions m WHERE m.id=?1) " ++
  "SELECT src.jid IS NOT NULL,EXISTS(SELECT 1 FROM remote_node_jobs j WHERE j.mission_id=?1 " ++
  "AND j.job_id=src.jid AND j.state IN " ++ terminal ++ "),EXISTS(SELECT 1 FROM remote_node_jobs j " ++
  "WHERE j.mission_id=?1 AND j.state NOT IN " ++ terminal ++ ") FROM src;"

/-- Transactional fence-checked machine-transfer initiation gated by `verifyTransferFence` (`OrbCore.Spec`). -/
def startMachineTransfer (st : CoreStore) (t : TransferRecord) : IO (Except String TransferRecord) := do
  let nowSec ← coreEpochSec
  withImmediateTx st.missionsDb do
    let activeRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COUNT(*) FROM machine_transfers WHERE mission_id=?1 AND phase NOT IN ('activated','cancelled');" #[t.missionId]
    let .ok ar := activeRows | return .error "transfer_active_query_failed"
    let activeCnt := ((ar[1]?.bind (·[0]?)).bind String.toNat?).getD 1
    let runRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COUNT(*), COALESCE(MAX(generation),0) FROM mission_runs WHERE mission_id=?1 AND execution_state<>'terminal';" #[t.missionId]
    let .ok rr := runRows | return .error "transfer_runs_query_failed"
    let nonTermCnt := ((rr[1]?.bind (·[0]?)).bind String.toNat?).getD 1
    let leaseRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COUNT(*) FROM privilege_leases WHERE mission_id=?1 AND revoked=0 AND expires_at_epoch>?2;" #[t.missionId, s!"{nowSec}"]
    let .ok lr := leaseRows | return .error "transfer_lease_query_failed"
    let liveLeaseCnt := ((lr[1]?.bind (·[0]?)).bind String.toNat?).getD 0
    let genRows ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(MAX(generation),0) FROM mission_runs WHERE mission_id=?1;" #[t.missionId]
    let .ok gr := genRows | return .error "transfer_gen_query_failed"
    let storedGen := (((gr[1]?.bind (·[0]?)).bind String.toNat?).getD 0).toUInt64
    let mRows ← execParamQueryUnlocked st.missionsDb
      "SELECT status, updated_at, terminal_reason FROM missions WHERE id=?1;" #[t.missionId]
    let .ok mr := mRows | return .error "transfer_mission_query_failed"
    if mr.size ≤ 1 then return .error "mission_not_found"
    let status := (mr[1]?.bind (·[0]?)).getD ""
    let rev := (mr[1]?.bind (·[1]?)).getD ""
    let .ok receiptRows ← execParamQueryUnlocked st.missionsDb transferSourceReceiptsSql #[t.missionId]
      | return .error "transfer_source_receipt_query_failed"
    let some receipt := receiptRows[1]? | return .error "transfer_source_receipt_query_failed"
    let bound := receipt[0]? == some "1"
    let stopped := receipt[1]? == some "1"
    let sourceStopped := status == "cancelled" || (status == "interrupted" &&
      ["hosted_stop", "remote_goal_stopped"].contains ((mr[1]?.bind (·[2]?)).getD ""))
    if receipt[2]? != some "0" || (sourceStopped && bound && !stopped) then
      return .error "Source remote job termination has not been confirmed"
    let statusOk := isStatusMovable status || (status == "cancelled" && stopped)
    let movable : UInt8 := if statusOk && rev == t.sourceRevision then 1 else 0
    let activeFlag : UInt8 := if activeCnt > 0 then 1 else 0
    let nonTermFlag : UInt8 := if nonTermCnt > 0 then 1 else 0
    let leaseContendedFlag : UInt8 := if liveLeaseCnt > 0 then 1 else 0
    if verifyTransferFence activeFlag nonTermFlag leaseContendedFlag movable storedGen t.sourceGeneration != 1 then
      return .error "Machine transfer fenced or source state changed"
    let nextGen := storedGen + 1
    let outRec := { t with generation := nextGen, revision := 0 }
    let dataJson := s!"\{\"id\":{jsonEscape outRec.id},\"mission_id\":{jsonEscape outRec.missionId},\"phase\":{jsonEscape outRec.phase},\"destination\":{jsonEscape outRec.destination},\"generation\":{outRec.generation}}"
    let ins ← execParamQueryUnlocked st.missionsDb
      "INSERT INTO machine_transfers(id,mission_id,request_key,revision,phase,data,created_at) VALUES(?1,?2,?3,?4,?5,?6,?7);"
      #[outRec.id, outRec.missionId, outRec.requestKey, "0", outRec.phase, dataJson, outRec.createdAt]
    let .ok _ := ins | return .error (match ins with | .error e => e | .ok _ => "transfer_insert_failed")
    let runIns ← insertMissionRunUnlocked st.missionsDb
      s!"txrun-{outRec.id}" outRec.missionId s!"{nextGen}" "terminal" "" "" outRec.createdAt true
    match runIns with
    | .error e => return .error e
    | .ok _ => return .ok outRec

/-- Insert or update a hardware-approved JIT privilege lease in `missions.db`. -/
def upsertPrivilegeLease (st : CoreStore) (rec : PrivilegeLeaseRecord) : IO (Except String Unit) := do
  let res ← execParamQuery st.missionsDb
    "INSERT OR REPLACE INTO privilege_leases(grant_id,lease_token,mission_id,target_host,scope,allowed_units_json,require_force_cmd,biometric_signed,revoked,expires_at_epoch,lease_epoch,session_scoped,session_id,session_expires_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14);"
    #[rec.grantId, rec.leaseToken, rec.missionId, rec.targetHost, rec.scope, rec.allowedUnitsJson,
      if rec.requireForceCmd then "1" else "0",
      if rec.biometricSigned then "1" else "0",
      if rec.revoked then "1" else "0",
      s!"{rec.expiresAtEpoch}",
      s!"{rec.leaseEpoch}",
      if rec.sessionScoped then "1" else "0",
      rec.sessionId,
      s!"{rec.sessionExpiresAtEpoch}"]
  return res.map (fun _ => ())

/-- Look up a privilege lease by `lease_token` in `missions.db`. -/
def lookupPrivilegeLease? (st : CoreStore) (leaseToken : String) : IO (Option PrivilegeLeaseRecord) := do
  if leaseToken.isEmpty then return none
  match ← execParamQuery st.missionsDb
    "SELECT grant_id,lease_token,mission_id,target_host,scope,allowed_units_json,require_force_cmd,biometric_signed,revoked,expires_at_epoch,lease_epoch,session_scoped,session_id,session_expires_at FROM privilege_leases WHERE lease_token=?1;" #[leaseToken] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    let r := rows[1]!
    return some {
      grantId          := (r[0]?).getD ""
      leaseToken       := (r[1]?).getD ""
      missionId        := (r[2]?).getD ""
      targetHost       := (r[3]?).getD ""
      scope            := (r[4]?).getD "ops_read"
      allowedUnitsJson := (r[5]?).getD "[]"
      requireForceCmd  := ((r[6]?).getD "0") == "1"
      biometricSigned  := ((r[7]?).getD "0") == "1"
      revoked          := ((r[8]?).getD "0") == "1"
      expiresAtEpoch   := (((r[9]?).bind String.toNat?).getD 0).toUInt64
      leaseEpoch       := (((r[10]?).bind String.toNat?).getD 0).toUInt64
      sessionScoped    := ((r[11]?).getD "1") != "0"
      sessionId        := (r[12]?).getD ""
      sessionExpiresAtEpoch := (((r[13]?).bind String.toNat?).getD 0).toUInt64
    }

/-- Persistent bunker lattice (`0` normal, `1` soft, `2` hard). Shared by every process on this store. -/
def readPersistedBunkerState (st : CoreStore) : IO UInt8 := do
  match ← execParamQuery st.missionsDb
      "SELECT bunker_state FROM core_boot_state WHERE singleton_id=1;" #[] with
  | .ok rows =>
    let n := ((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
    pure (if n ≥ 2 then 2 else n.toUInt8)
  | .error _ => pure 0

def writePersistedBunkerState (st : CoreStore) (state : UInt8) : IO (Except String Unit) := do
  let clamped : Nat := if state.toNat ≥ 2 then 2 else state.toNat
  let res ← execParamQuery st.missionsDb
    "INSERT INTO core_boot_state(singleton_id,boot_epoch,bunker_state) VALUES(1,0,?1) ON CONFLICT(singleton_id) DO UPDATE SET bunker_state=excluded.bunker_state;"
    #[s!"{clamped}"]
  return res.map (fun _ => ())

/-- True when a one-time legacy state migration has already been durably recorded. -/
def legacyMigrationApplied? (st : CoreStore) (name : String) : IO Bool := do
  match ← execParamQuery st.missionsDb
      "SELECT 1 FROM legacy_state_migrations WHERE name=?1;" #[name] with
  | .ok rows => pure (rows.size > 1)
  | .error _ => pure false

/-- Durably mark a legacy state migration as applied. Marking is idempotent and must
    happen only after the migrated authority has been written. -/
def markLegacyMigration (st : CoreStore) (name : String) : IO (Except String Unit) := do
  let res ← execParamQuery st.missionsDb
    "INSERT OR IGNORE INTO legacy_state_migrations(name,applied_at) VALUES(?1,strftime('%Y-%m-%dT%H:%M:%SZ','now'));"
    #[name]
  return res.map (fun _ => ())

/-- Live writer missions: non-terminal runs plus active writer track leases. -/
def countLiveWriters (st : CoreStore) : IO (Except String UInt32) := do
  let runs ← execParamQuery st.missionsDb
    "SELECT COUNT(*) FROM mission_runs WHERE execution_state NOT IN ('terminal','failed','cancelled','completed');" #[]
  let leases ← execParamQuery st.projectsDb
    "SELECT COUNT(*) FROM project_track_leases WHERE phase IN ('preparing','active') AND authority_mode='writer';" #[]
  match runs, leases with
  | .ok rr, .ok lr =>
    let n := ((rr[1]?.bind (·[0]?)).bind String.toNat?).getD 0
    let m := ((lr[1]?.bind (·[0]?)).bind String.toNat?).getD 0
    let sum := n + m
    pure (.ok (Nat.min sum 0xFFFFFFFF).toUInt32)
  | .error e, _ => pure (.error e)
  | _, .error e => pure (.error e)

/-- Wall-clock seconds of the newest non-dry-run admitted deploy of `unitName`, if any. -/
def lastAdmittedDeployEpoch? (st : CoreStore) (unitName : String) : IO (Option UInt64) := do
  match ← execParamQuery st.missionsDb
      "SELECT created_at FROM deploy_receipts WHERE unit_name=?1 AND verdict='admitted' AND dry_run=0 ORDER BY id DESC LIMIT 1;"
      #[unitName] with
  | .ok rows =>
    match (rows[1]?.bind (·[0]?)).bind String.toNat? with
    | some n => pure (some n.toUInt64)
    | none => pure none
  | .error _ => pure none

/-- Append a privilege verification & execution audit entry to `privilege_audit_log`. -/
def appendPrivilegeAuditLog (st : CoreStore)
    (grantId missionId targetHost execHost command : String) (allowed : Bool) (createdAt : String) : IO (Except String Unit) := do
  let res ← execParamQuery st.missionsDb
    "INSERT INTO privilege_audit_log(grant_id,mission_id,target_host,executing_host,command,allowed,created_at) VALUES(?1,?2,?3,?4,?5,?6,?7);"
    #[grantId, missionId, targetHost, execHost, command, if allowed then "1" else "0", createdAt]
  return res.map (fun _ => ())

/-- Maximum inline response payload stored verbatim in `idempotency_keys` (`512 KiB`, `SM-12`). -/
def maxIdempotencyResponseBytes : Nat := 524288

/-- Outcome of `recordOrReplayIdempotency` (`SM-12` durable `committed_oversize` sentinel). -/
structure IdempotencyReceipt where
  statusCode        : Nat
  bodyJson          : String
  replayed          : Bool
  committedOversize : Bool
  deriving Repr, DecidableEq

/-- Outcome of `claimIdempotencySlot` (pre-effect reservation preventing concurrent duplicate mutation). -/
inductive IdempotencySlotClaim where
  | Claimed
  | Replayed (receipt : IdempotencyReceipt)
  | InFlight
  deriving Repr, DecidableEq

/-- How long a pre-commit refusal answers a repeat of its own key. A transport that retries a
    failed write (the desktop daemon walks its failover origins within two seconds) gets the same
    refusal back; a person retrying the same draft later starts a fresh attempt. -/
def idempotencyRefusalReplaySecs : Nat := 10

/-- Whether a refusal stamped `refusedAt` still answers a claim stamped `claimedAt`. Both are
    epoch seconds; a stamp in any other format never replays. -/
def idempotencyRefusalFresh (refusedAt claimedAt : String) : Bool :=
  match refusedAt.toNat?, claimedAt.toNat? with
  | some refused, some now => refused ≤ now && now < refused + idempotencyRefusalReplaySecs
  | _, _ => false

/-- Atomically reserve an in-flight `(scope, reqKey)` slot in `idempotency_keys.db` BEFORE performing side effects.
    - If already `committed`, returns `.Replayed` with the durable receipt (gated by `effectOutboxStep`).
    - If `in_progress`, returns `.InFlight` (`409 idempotency_key_in_flight`), preventing concurrent duplicate creation.
    - If `refused` (`refuseIdempotencySlot`), replays the refusal while it is fresh and reserves the key again afterwards.
    - Otherwise inserts a `phase='in_progress'` reservation row (`Planned -> Claimed` via `effectOutboxStep`). -/
def claimIdempotencySlot (st : CoreStore) (scope reqKey createdAt : String) : IO (Except String IdempotencySlotClaim) :=
  withImmediateTx st.idempotencyDb do
    let existing ← execParamQueryUnlocked st.idempotencyDb
      "SELECT response_json,status_code,committed_oversize,phase,created_at FROM idempotency_keys WHERE scope=?1 AND request_key=?2;"
      #[scope, reqKey]
    match existing with
    | .error e => return .error e
    | .ok rows =>
      if rows.size > 1 then
        let r := rows[1]!
        let storedBody := (r[0]?).getD "{}"
        let storedCode := ((r[1]?.bind String.toNat?).getD 200)
        let storedOver := (((r[2]?.bind String.toNat?).getD 0) != 0)
        let storedPhase := (r[3]?).getD "committed"
        if storedPhase == "refused" then
          if idempotencyRefusalFresh ((r[4]?).getD "") createdAt then
            return .ok (.Replayed {
              statusCode := storedCode
              bodyJson := storedBody
              replayed := true
              committedOversize := false
            })
          let again ← execParamQueryUnlocked st.idempotencyDb
            "UPDATE idempotency_keys SET response_json='{}',status_code=202,committed_oversize=0,body_bytes=0,phase='in_progress',created_at=?3 WHERE scope=?1 AND request_key=?2;"
            #[scope, reqKey, createdAt]
          return again.map (fun _ => .Claimed)
        if storedPhase == "in_progress" then
          let claimConflict := Orb.Kernel.effectOutboxStep 1 0 1 1 1 1
          if (claimConflict &&& 256) != 0 then
            return .error "idempotency_inflight_fence_broken"
          return .ok .InFlight
        let fenceWord := Orb.Kernel.effectOutboxStep (if storedOver then 4 else 2) 1 1 1 1 1
        if (fenceWord &&& 256) != 0 then
          return .error "idempotency_sticky_fence_broken"
        return .ok (.Replayed {
          statusCode := storedCode
          bodyJson := storedBody
          replayed := true
          committedOversize := storedOver
        })
      let planWord := Orb.Kernel.effectOutboxStep 0 0 1 1 1 1
      if (planWord &&& 256) == 0 then
        return .error "idempotency_claim_fence_rejected"
      let ins ← execParamQueryUnlocked st.idempotencyDb
        "INSERT INTO idempotency_keys(scope,request_key,response_json,status_code,committed_oversize,body_bytes,phase,created_at) VALUES(?1,?2,'{}',202,0,0,'in_progress',?3);"
        #[scope, reqKey, createdAt]
      return ins.map (fun _ => .Claimed)

/-- Release an uncommitted `in_progress` idempotency reservation when pre-commit admission fails (`4xx`/`5xx`). -/
def abortIdempotencySlot (st : CoreStore) (scope reqKey : String) : IO (Except String Unit) :=
  withImmediateTx st.idempotencyDb do
    let d ← execParamQueryUnlocked st.idempotencyDb
      "DELETE FROM idempotency_keys WHERE scope=?1 AND request_key=?2 AND phase='in_progress';"
      #[scope, reqKey]
    return d.map (fun _ => ())

/-- Keep the answer of a reservation that Core refused before committing, instead of releasing
    the key at once: a repeat within `idempotencyRefusalReplaySecs` gets the same refusal and
    repeats none of the work. `nowSec` is epoch seconds, like the claim's stamp. Without a
    matching `in_progress` row nothing is written. -/
def refuseIdempotencySlot (st : CoreStore) (scope reqKey : String)
    (statusCode : Nat) (responseJson nowSec : String) : IO (Except String Unit) :=
  withImmediateTx st.idempotencyDb do
    let d ← execParamQueryUnlocked st.idempotencyDb
      "UPDATE idempotency_keys SET response_json=?3,status_code=?4,phase='refused',created_at=?5 WHERE scope=?1 AND request_key=?2 AND phase='in_progress';"
      #[scope, reqKey, responseJson, s!"{statusCode}", nowSec]
    return d.map (fun _ => ())

/-- Durable HTTP idempotency guard (`SM-12`, `R1-01` / `R2-C`):
    - If `(scope, reqKey)` is already `committed`, replays the stored `statusCode` and `response_json`
      (including `committed_oversize = 1` sentinel receipts, preventing duplicate mutation on retry!).
    - If `(scope, reqKey)` is `in_progress` (reserved by `claimIdempotencySlot`), finalizes it to `committed`.
    - If committed `2xx` exceeds `512 KiB` (`maxIdempotencyResponseBytes`), persists a compact
      `committed_oversize = 1` durable sentinel receipt (never dropping the key or returning `500`),
      gated by `Orb.Kernel.effectOutboxStep` (`StickyFence`). -/
def recordOrReplayIdempotency
    (st : CoreStore) (scope reqKey : String)
    (statusCode : Nat) (responseJson createdAt : String) : IO (Except String IdempotencyReceipt) :=
  withImmediateTx st.idempotencyDb do
    let existing ← execParamQueryUnlocked st.idempotencyDb
      "SELECT response_json,status_code,committed_oversize,phase FROM idempotency_keys WHERE scope=?1 AND request_key=?2;"
      #[scope, reqKey]
    match existing with
    | .error e => return .error e
    | .ok rows =>
      let hasInProgress :=
        rows.size > 1 && ((rows[1]?.bind (·[3]?)).getD "committed") == "in_progress"
      if rows.size > 1 && !hasInProgress then
        let r := rows[1]!
        let storedBody := (r[0]?).getD "{}"
        let storedCode := ((r[1]?.bind String.toNat?).getD 200)
        let storedOver := (((r[2]?.bind String.toNat?).getD 0) != 0)
        -- StickyFence witness: once Accepted/Uncertain, fresh Claim (`op=1`) is rejected (`bit 8 == 0`)
        let fenceWord := Orb.Kernel.effectOutboxStep (if storedOver then 4 else 2) 1 1 1 1 1
        if (fenceWord &&& 256) != 0 then
          return .error "idempotency_sticky_fence_broken"
        return .ok {
          statusCode := storedCode
          bodyJson := storedBody
          replayed := true
          committedOversize := storedOver
        }
      let rawBytes := responseJson.utf8ByteSize
      let isOversizeCommitted := statusCode ≥ 200 && statusCode < 300 && rawBytes > maxIdempotencyResponseBytes
      let persistedBody :=
        if isOversizeCommitted then
          s!"\{\"ok\":true,\"committed_oversize\":true,\"status_code\":{statusCode},\"original_body_bytes\":{rawBytes},\"scope\":{jsonEscape scope},\"idempotency_key\":{jsonEscape reqKey}}"
        else
          responseJson
      let overFlag := if isOversizeCommitted then "1" else "0"
      let writeRes ←
        if hasInProgress then
          execParamQueryUnlocked st.idempotencyDb
            "UPDATE idempotency_keys SET response_json=?3,status_code=?4,committed_oversize=?5,body_bytes=?6,phase='committed',created_at=?7 WHERE scope=?1 AND request_key=?2;"
            #[scope, reqKey, persistedBody, s!"{statusCode}", overFlag, s!"{rawBytes}", createdAt]
        else
          execParamQueryUnlocked st.idempotencyDb
            "INSERT INTO idempotency_keys(scope,request_key,response_json,status_code,committed_oversize,body_bytes,phase,created_at) VALUES(?1,?2,?3,?4,?5,?6,'committed',?7);"
            #[scope, reqKey, persistedBody, s!"{statusCode}", overFlag, s!"{rawBytes}", createdAt]
      match writeRes with
      | .error e => return .error e
      | .ok _ =>
        return .ok {
          statusCode := statusCode
          bodyJson := persistedBody
          replayed := false
          committedOversize := isOversizeCommitted
        }

/-- Transactional idempotency key read-or-insert (`idempotency_keys.db`), backed by `recordOrReplayIdempotency`
    so oversize committed payloads persist a durable `committed_oversize` sentinel rather than failing (`SM-12`). -/
def checkOrStoreIdempotency (st : CoreStore) (scope reqKey responseJson createdAt : String) : IO (Except String String) := do
  let res ← recordOrReplayIdempotency st scope reqKey 200 responseJson createdAt
  return res.map (·.bodyJson)

/-- Durable remote follow-up edit. Same id and FIFO sequence; content changes only while waiting and unbound. -/
inductive QueueEditOutcome where
  | Edited (missionId : String) (source? : Option String)
  | AlreadyDelivered
  | NotFound
  deriving Repr, DecidableEq

private def queuePayload (content missionId : String) (source? : Option String) : String :=
  let sourceJson := match source? with | some s => jsonEscape s | none => "null"
  s!"\{\"message\":\{\"id\":\"\",\"content\":{jsonEscape content},\"mission_id\":{jsonEscape missionId},\"source\":{sourceJson}},\"job_id\":null}"

private def payloadContent? (payload : String) : Option String :=
  (OrbBin.Json.parse payload).toOption.bind (·.field? "message") |>.bind (·.fieldStr? "content")

private def payloadSource? (payload : String) : Option String :=
  (OrbBin.Json.parse payload).toOption.bind (·.field? "message") |>.bind (·.fieldStr? "source")

/-- Enqueue a waiting remote follow-up. Replaying the same id returns its current content without moving it.
    Strips any `<!-- sandboxed:messages:v1:<b64> -->` trailer into `deferred_message_batches` (`SM-05`)
    and fails closed on malformed trailers or duplicate batch UUIDs. -/
def enqueueRemoteMessage (st : CoreStore) (userId messageId missionId content : String)
    (source? : Option String := some "remote-queue") : IO (Except String String) :=
  withImmediateTx st.missionsDb do
    let existing ← execParamQueryUnlocked st.missionsDb
      "SELECT payload FROM remote_message_queue WHERE user_id=?1 AND message_id=?2;" #[userId, messageId]
    match existing with
    | .error e => return .error e
    | .ok rows =>
      if rows.size > 1 then
        return .ok ((payloadContent? ((rows[1]?.bind (·[0]?)).getD "")).getD "")
      let (plain, batchMsgs?) ←
        match extractStoreDeferredTrailerStrict content with
        | .error e => return .error e
        | .ok p => pure p
      if plain.trimAscii.toString.isEmpty then
        return .error "deferred_batch_content"
      if let some msgs := batchMsgs? then
        let seqRows ← execParamQueryUnlocked st.missionsDb
          "SELECT COALESCE(MAX(batch_seq),0) FROM deferred_message_batches WHERE mission_id=?1;" #[missionId]
        let .ok srs := seqRows | return .error "deferred_batch_seq_failed"
        let batchSeq := (((srs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) + 1
        for (mid, _) in msgs do
          let dupBatch ← execParamQueryUnlocked st.missionsDb
            "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id=?1 AND message_id=?2;" #[missionId, mid]
          let .ok drs := dupBatch | return .error "deferred_batch_dup_check_failed"
          if (((drs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0 then
            return .error "deferred_batch_dup"
        for (mid, c) in msgs do
          let insB ← execParamQueryUnlocked st.missionsDb
            "INSERT INTO deferred_message_batches(mission_id,batch_seq,message_id,content,source,unpacked,created_at) VALUES(?1,?2,?3,?4,?5,1,'');"
            #[missionId, s!"{batchSeq}", mid, c, source?.getD ""]
          if let .error e := insB then return .error e
      let ins ← execParamQueryUnlocked st.missionsDb
        "INSERT INTO remote_message_queue(user_id,message_id,mission_id,payload,state,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision) VALUES(?1,?2,?3,?4,'waiting',0,0,0,0,0);"
        #[userId, messageId, missionId, queuePayload plain missionId source?]
      if let .error e := ins then return .error e
      let rec ← execParamQueryUnlocked st.missionsDb
        "INSERT INTO queue_item_receipts(message_id,mission_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content,source,updated_at) VALUES(?1,?2,0,0,0,0,0,?3,?4,'') ON CONFLICT(message_id) DO NOTHING;"
        #[messageId, missionId, plain, source?.getD ""]
      match rec with
      | .error e => return .error e
      | .ok _ => return .ok plain

/-- List one mission's waiting queue in FIFO order (`sequence ASC`). -/
def listRemoteQueueJson (st : CoreStore) (userId missionId : String) : IO (Except String String) := do
  let rows ← execParamQuery st.missionsDb
    "SELECT sequence,message_id,mission_id,payload,state FROM remote_message_queue WHERE user_id=?1 AND mission_id=?2 AND state='waiting' AND COALESCE(phase,0)=0 AND json_extract(payload,'$.job_id') IS NULL ORDER BY sequence ASC;"
    #[userId, missionId]
  match rows with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok "[]"
    let mut items : Array String := #[]
    for i in [1:rs.size] do
      let r := rs[i]!
      let id := (r[1]?).getD ""
      let mid := (r[2]?).getD ""
      let payload := (r[3]?).getD ""
      let content := (payloadContent? payload).getD ""
      let sourceJson := match payloadSource? payload with | some s => jsonEscape s | none => "null"
      items := items.push s!"\{\"id\":{jsonEscape id},\"mission_id\":{jsonEscape mid},\"content\":{jsonEscape content},\"source\":{sourceJson},\"inflight\":false}"
    return .ok ("[" ++ String.intercalate "," items.toList ++ "]")

/-- Edit a waiting unbound row in place via `Orb.Lifecycle.stepQueueSlice` (`opCode = 6`, `SM-04`/`SM-05`).
    Bound or non-waiting rows (`claimed`/`delivered`/`crash_tombstone`/`cancelled`) are `AlreadyDelivered`;
    missing ids are `NotFound`; empty or trailer-bearing content returns `.error`. -/
def editRemoteMessage (st : CoreStore) (userId messageId content : String) : IO (Except String QueueEditOutcome) := do
  let cleanContent ←
    match extractStoreDeferredTrailerStrict content with
    | .error e => return .error e
    | .ok (_, some _) => return .error "deferred_batch_edit_trailer"
    | .ok (plain, none) =>
      let t := plain.trimAscii.toString
      if t.isEmpty then return .error "deferred_batch_content"
      else pure plain
  withImmediateTx st.missionsDb do
    let found ← execParamQueryUnlocked st.missionsDb
      ("SELECT mission_id,payload,state,json_extract(payload,'$.job_id'),COALESCE(phase,0)," ++
       "COALESCE(claimed_generation,0),COALESCE(claim_boot_epoch,0),COALESCE(delivered_seq,0),COALESCE(edit_revision,0) " ++
       "FROM remote_message_queue WHERE user_id=?1 AND message_id=?2;")
      #[userId, messageId]
    match found with
    | .error e => return .error e
    | .ok rows =>
      if rows.size ≤ 1 then return .ok .NotFound
      let r := rows[1]!
      let missionId := (r[0]?).getD ""
      let payload := (r[1]?).getD ""
      let state := (r[2]?).getD ""
      let job := (r[3]?).getD ""
      let phaseNat := ((r[4]?.bind String.toNat?).getD 0)
      let claimedGen := ((r[5]?.bind String.toNat?).getD 0).toUInt64
      let claimBoot := ((r[6]?.bind String.toNat?).getD 0).toUInt64
      let delivSeq := ((r[7]?.bind String.toNat?).getD 0).toUInt64
      let editRev := ((r[8]?.bind String.toNat?).getD 0).toUInt32
      let source? := payloadSource? payload
      let effPhase : UInt8 :=
        if phaseNat != 0 then phaseNat.toUInt8
        else if state == "claimed" || !job.isEmpty then 1
        else if state == "delivered" then 2
        else if state == "crash_tombstone" then 3
        else if state == "cancelled" then 4
        else 0
      let pendingRows ← execParamQueryUnlocked st.missionsDb
        "SELECT COUNT(*) FROM deferred_message_batches WHERE mission_id=?1 AND unpacked=0;" #[missionId]
      let .ok prs := pendingRows | return .error "deferred_pending_select_failed"
      let pendingCnt := ((prs[1]?.bind (·[0]?)).bind String.toNat?).getD 0
      let deferredUnpacked : UInt8 :=
        if hasStoreRawTrailerMarker payload || pendingCnt > 0 then 0 else 1
      let effBoot : UInt64 := if st.bootEpoch == 0 then 1 else st.bootEpoch
      let (nextState, effs) := stepQueueSlice
        { phaseCode := effPhase, claimedGeneration := claimedGen, claimBootEpoch := claimBoot, deliveredSeq := delivSeq, editRevision := editRev }
        { opCode := 6, deferredUnpacked := deferredUnpacked, durablyStarted := 1, uncertainTimeout := 0, operatorConfirmedNotDelivered := 0,
          contentNonEmpty := 1, runGeneration := 0, nodeBootEpoch := effBoot, deliverySeq := 0 }
      if effs.isEmpty || state != "waiting" || !job.isEmpty then
        return .ok .AlreadyDelivered
      let (nextPhase, nextClaimed, nextDeliv) :=
        match effs with
        | .persistQueuePhase ph cg ds :: _ => (ph, cg, ds)
        | _ => (nextState.phaseCode, nextState.claimedGeneration, nextState.deliveredSeq)
      let nextBoot := nextState.claimBootEpoch
      let updated ← execParamQueryUnlocked st.missionsDb
        ("UPDATE remote_message_queue SET payload=json_set(payload,'$.message.content',?3)," ++
         "phase=?4,claimed_generation=?5,claim_boot_epoch=?6,delivered_seq=?7,edit_revision=?8 " ++
         "WHERE user_id=?1 AND message_id=?2 AND state='waiting' AND COALESCE(phase,0)=0 AND COALESCE(edit_revision,0)=CAST(?9 AS INTEGER) AND json_extract(payload,'$.job_id') IS NULL;")
        #[userId, messageId, cleanContent, s!"{nextPhase.toNat}", s!"{nextClaimed}", s!"{nextBoot}",
          s!"{nextDeliv}", s!"{nextState.editRevision}", s!"{editRev}"]
      match updated with
      | .error e => return .error e
      | .ok _ =>
        let changed ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
        match changed with
        | .error e => return .error e
        | .ok crs =>
          let n := ((crs[1]?.bind (·[0]?)).bind String.toNat?).getD 0
          if n == 0 then return .ok .AlreadyDelivered
          let rec ← execParamQueryUnlocked st.missionsDb
            ("INSERT INTO queue_item_receipts(message_id,mission_id,phase,claimed_generation,claim_boot_epoch,delivered_seq,edit_revision,content,source,updated_at) " ++
             "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,'') ON CONFLICT(message_id) DO UPDATE SET " ++
             "phase=excluded.phase,claimed_generation=excluded.claimed_generation," ++
             "claim_boot_epoch=excluded.claim_boot_epoch,delivered_seq=excluded.delivered_seq," ++
             "edit_revision=excluded.edit_revision,content=excluded.content;")
            #[messageId, missionId, s!"{nextPhase.toNat}", s!"{nextClaimed}", s!"{nextBoot}",
              s!"{nextDeliv}", s!"{nextState.editRevision}", cleanContent, source?.getD ""]
          if let .error re := rec then return .error re
          return .ok (.Edited missionId source?)

/-- Per-model metadata & router pacing limits on a custom inference provider. -/
structure CustomModelConfig where
  id              : String
  name?           : Option String := none
  contextLimit?   : Option UInt32 := none
  outputLimit?    : Option UInt32 := none
  rpmLimit?       : Option UInt32 := none
  tpmLimit?       : Option UInt64 := none
  maxConcurrency? : Option UInt32 := none
  /-- Longest wait for this model's response head before the proxy gives up on the target and
      tries the next one in the chain. Unset keeps the proxy defaults. -/
  firstByteTimeoutSecs? : Option UInt32 := none
  deriving Repr, DecidableEq, Inhabited

/-- Persisted AI provider account record (`ai_providers` in `missions.db`). -/
structure AIProviderRecord where
  id              : String
  providerType    : String
  name            : String
  enabled         : Bool := true
  baseUrl         : String := ""
  apiKey          : String := ""
  mistralSubscription : Bool := false
  mistralUsageSession : String := ""
  rpmLimit?       : Option UInt32 := none
  maxConcurrency? : Option UInt32 := none
  customModels    : Array CustomModelConfig := #[]
  updatedAt       : String := ""
  /-- User who added the account (`''` for operator/legacy rows). Set once on insert, never updated. -/
  createdByUserId  : String := ""
  /-- Explicit CLIProxyAPI auth filename bound to this row (`PROV09`/`PROV11`). -/
  cliProxyAuthFile : String := ""
  /-- Account email bound to this row (`PROV09`/`PROV11`). -/
  accountEmail     : String := ""
  /-- When true, exclude this account from concurrency spreading; use only when all non-reserve accounts are unavailable. -/
  reserveOnly      : Bool := false
  deriving Repr, DecidableEq, Inhabited

/-- Validate account-level and per-model RPM (`1..=100000`), concurrency (`1..=1024`),
    and TPM (`1..=1000000000`) bounds. -/
def validateAIProviderRecord (p : AIProviderRecord) : Except String Unit := do
  if p.name.trimAscii.toString.isEmpty then
    throw "provider_name_required"
  if let some rpm := p.rpmLimit? then
    if rpm < 1 || rpm > 100000 then
      throw "rpm_limit_out_of_range"
  if let some conc := p.maxConcurrency? then
    if conc < 1 || conc > 1024 then
      throw "max_concurrency_out_of_range"
  for m in p.customModels do
    if m.id.trimAscii.toString.isEmpty then
      throw "custom_model_id_required"
    if let some mrpm := m.rpmLimit? then
      if mrpm < 1 || mrpm > 100000 then
        throw s!"model_rpm_limit_out_of_range:{m.id}"
    if let some mconc := m.maxConcurrency? then
      if mconc < 1 || mconc > 1024 then
        throw s!"model_max_concurrency_out_of_range:{m.id}"
    if let some mtpm := m.tpmLimit? then
      if mtpm < 1 || mtpm > 1000000000 then
        throw s!"model_tpm_limit_out_of_range:{m.id}"

/-- Parse an optional bounded `UInt32` field from a JSON object (`null` / absent -> `.ok none`,
    non-integer or out-of-range -> `.error`). -/
def parseOptionalBoundedU32 (jv : JVal) (field : String) (lo hi : Nat) : Except String (Option UInt32) :=
  match jv.field? field with
  | none | some .null => .ok none
  | some v =>
    match v.asInt? with
    | some n =>
      if n ≥ Int.ofNat lo && n ≤ Int.ofNat hi then
        .ok (some n.toNat.toUInt32)
      else
        .error s!"{field}_out_of_range"
    | none => .error s!"{field}_invalid_integer"

/-- Parse an optional bounded `UInt64` field from a JSON object (`null` / absent -> `.ok none`,
    non-integer or out-of-range -> `.error`). -/
def parseOptionalBoundedU64 (jv : JVal) (field : String) (lo hi : Nat) : Except String (Option UInt64) :=
  match jv.field? field with
  | none | some .null => .ok none
  | some v =>
    match v.asInt? with
    | some n =>
      if n ≥ Int.ofNat lo && n ≤ Int.ofNat hi then
        .ok (some n.toNat.toUInt64)
      else
        .error s!"{field}_out_of_range"
    | none => .error s!"{field}_invalid_integer"

/-- Strictly parse and validate a `custom_models` JSON array from an API request body. -/
def parseCustomModelsStrict (arr : Array JVal) : Except String (Array CustomModelConfig) := do
  let mut out : Array CustomModelConfig := Array.mkEmpty arr.size
  for it in arr do
    let mid := ((it.fieldStr? "id").getD "").trimAscii.toString
    if mid.isEmpty then
      throw "custom_model_id_required"
    let nm? := (it.fieldStr? "name").map (·.trimAscii.toString) |>.filter (fun s => !s.isEmpty)
    let ctx? ← parseOptionalBoundedU32 it "context_limit" 1 100000000
    let outLim? ← parseOptionalBoundedU32 it "output_limit" 1 100000000
    let rpm? ← parseOptionalBoundedU32 it "rpm_limit" 1 100000
    let tpm? ← parseOptionalBoundedU64 it "tpm_limit" 1 1000000000
    let conc? ← parseOptionalBoundedU32 it "max_concurrency" 1 1024
    let firstByte? ← parseOptionalBoundedU32 it "first_byte_timeout_secs" 5 3600
    out := out.push {
      id := mid
      name? := nm?
      contextLimit? := ctx?
      outputLimit? := outLim?
      rpmLimit? := rpm?
      tpmLimit? := tpm?
      maxConcurrency? := conc?
      firstByteTimeoutSecs? := firstByte?
    }
  return out

/-- Best-effort hydration of stored `custom_models_json` from SQLite. -/
def parseCustomModelsStored (rawJson : String) : Array CustomModelConfig :=
  match OrbBin.Json.parse rawJson with
  | .ok (.arr arr) => (parseCustomModelsStrict arr).toOption.getD #[]
  | _ => #[]

/-- Render `CustomModelConfig` array as compact JSON. -/
def renderCustomModelsJson (models : Array CustomModelConfig) : String := Id.run do
  let mut items : Array String := Array.mkEmpty models.size
  for m in models do
    let mut kvs : Array String := #[s!"\"id\":{jsonEscape m.id}"]
    if let some nm := m.name? then
      kvs := kvs.push s!"\"name\":{jsonEscape nm}"
    if let some ctx := m.contextLimit? then
      kvs := kvs.push s!"\"context_limit\":{ctx}"
    if let some outLim := m.outputLimit? then
      kvs := kvs.push s!"\"output_limit\":{outLim}"
    if let some rpm := m.rpmLimit? then
      kvs := kvs.push s!"\"rpm_limit\":{rpm}"
    if let some tpm := m.tpmLimit? then
      kvs := kvs.push s!"\"tpm_limit\":{tpm}"
    if let some conc := m.maxConcurrency? then
      kvs := kvs.push s!"\"max_concurrency\":{conc}"
    if let some secs := m.firstByteTimeoutSecs? then
      kvs := kvs.push s!"\"first_byte_timeout_secs\":{secs}"
    items := items.push ("{" ++ String.intercalate "," kvs.toList ++ "}")
  return "[" ++ String.intercalate "," items.toList ++ "]"

/-- Render `AIProviderRecord` for API responses (redacting `apiKey` completely). -/
def renderAIProviderJson (p : AIProviderRecord) (observedKeyRpm? : Option UInt32 := none) : String := Id.run do
  let enStr := if p.enabled then "true" else "false"
  let hasKeyStr := if p.apiKey.isEmpty then "false" else "true"
  let statusStr := if p.enabled then "{\"type\":\"connected\"}" else "{\"type\":\"disabled\"}"
  let mut kvs : Array String := #[
    s!"\"id\":{jsonEscape p.id}",
    s!"\"provider_type\":{jsonEscape p.providerType}",
    s!"\"name\":{jsonEscape p.name}",
    s!"\"enabled\":{enStr}",
    s!"\"has_api_key\":{hasKeyStr}",
    s!"\"uses_oauth\":{p.mistralSubscription}",
    "\"auto_reset_on_limit\":false",
    s!"\"status\":{statusStr}"
  ]
  if !p.baseUrl.isEmpty then
    kvs := kvs.push s!"\"base_url\":{jsonEscape p.baseUrl}"
  if let some rpm := p.rpmLimit? then
    kvs := kvs.push s!"\"rpm_limit\":{rpm}"
  if let some conc := p.maxConcurrency? then
    kvs := kvs.push s!"\"max_concurrency\":{conc}"
  kvs := kvs.push s!"\"reserve_only\":{if p.reserveOnly then "true" else "false"}"
  if let some obs := observedKeyRpm? then
    kvs := kvs.push s!"\"observed_key_rpm_limit\":{obs}"
  if !p.customModels.isEmpty || p.providerType == "custom" then
    kvs := kvs.push s!"\"custom_models\":{renderCustomModelsJson p.customModels}"
  if !p.updatedAt.isEmpty then
    kvs := kvs.push s!"\"updated_at\":{jsonEscape p.updatedAt}"
  if !p.createdByUserId.isEmpty then
    kvs := kvs.push s!"\"created_by_user_id\":{jsonEscape p.createdByUserId}"
  return "{" ++ String.intercalate "," kvs.toList ++ "}"

private def rowToAIProviderRecord (r : Array String) : AIProviderRecord :=
  let rpm? := ((r[6]?).bind String.toNat?).filter (fun n => n ≥ 1 && n ≤ 100000) |>.map (·.toUInt32)
  let conc? := ((r[7]?).bind String.toNat?).filter (fun n => n ≥ 1 && n ≤ 1024) |>.map (·.toUInt32)
  {
    id               := (r[0]?).getD ""
    providerType     := (r[1]?).getD "custom"
    name             := (r[2]?).getD ""
    enabled          := ((r[3]?).getD "1") != "0"
    baseUrl          := (r[4]?).getD ""
    apiKey           := (r[5]?).getD ""
    rpmLimit?        := rpm?
    maxConcurrency?  := conc?
    customModels     := parseCustomModelsStored ((r[8]?).getD "[]")
    updatedAt        := (r[9]?).getD ""
    createdByUserId  := (r[10]?).getD ""
    cliProxyAuthFile := (r[11]?).getD ""
    accountEmail     := (r[12]?).getD ""
    mistralSubscription := r[1]? == some "mistral" && r[14]? == some "1"
    mistralUsageSession := (r[15]?).getD ""
    reserveOnly      := ((r[13]?).getD "0") != "0"
  }

/-- List all persisted `AIProviderRecord` rows ordered by `updated_at ASC, id ASC`. -/
def listAIProviders (st : CoreStore) : IO (Array AIProviderRecord) := do
  match ← execParamQuery st.missionsDb
    "SELECT id,provider_type,name,enabled,base_url,api_key,COALESCE(CAST(rpm_limit AS TEXT),''),COALESCE(CAST(max_concurrency AS TEXT),''),custom_models_json,updated_at,created_by_user_id,COALESCE(cli_proxy_auth_file,''),COALESCE(account_email,''),COALESCE(CAST(reserve_only AS TEXT),'0'),mistral_subscription,mistral_usage_session FROM ai_providers ORDER BY id ASC;" #[] with
  | .error _ => return #[]
  | .ok rows =>
    if rows.size ≤ 1 then return #[]
    let mut out : Array AIProviderRecord := Array.mkEmpty (rows.size - 1)
    for i in [1:rows.size] do
      out := out.push (rowToAIProviderRecord rows[i]!)
    return out

/-- Look up a single `AIProviderRecord` by `id`. -/
def getAIProvider? (st : CoreStore) (pid : String) : IO (Option AIProviderRecord) := do
  if pid.isEmpty then return none
  match ← execParamQuery st.missionsDb
    "SELECT id,provider_type,name,enabled,base_url,api_key,COALESCE(CAST(rpm_limit AS TEXT),''),COALESCE(CAST(max_concurrency AS TEXT),''),custom_models_json,updated_at,created_by_user_id,COALESCE(cli_proxy_auth_file,''),COALESCE(account_email,''),COALESCE(CAST(reserve_only AS TEXT),'0'),mistral_subscription,mistral_usage_session FROM ai_providers WHERE id=?1;" #[pid] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    return some (rowToAIProviderRecord rows[1]!)

/-- Validate and upsert an `AIProviderRecord` into `missions.db`. -/
def upsertAIProvider (st : CoreStore) (p : AIProviderRecord) (memberEdit : Bool := false)
    (credentialOwner : Bool := false) : IO (Except String Unit) := do
  match validateAIProviderRecord p with
  | .error e => return .error e
  | .ok () =>
    let rpmParam := match p.rpmLimit? with | some v => s!"{v}" | none => ""
    let concParam := match p.maxConcurrency? with | some v => s!"{v}" | none => ""
    let reserveParam := if p.reserveOnly then "1" else "0"
    let params := #[p.id, p.providerType, p.name, if p.enabled then "1" else "0", p.baseUrl, p.apiKey,
      rpmParam, concParam, renderCustomModelsJson p.customModels, p.updatedAt, p.createdByUserId,
      p.cliProxyAuthFile.trimAscii.toString, p.accountEmail.trimAscii.toString, reserveParam,
      if p.mistralSubscription then "1" else "", p.mistralUsageSession]
    if memberEdit then
      -- A stale settings edit must never restore an account disabled or deleted since authorization.
      let res ← execParamQuery st.missionsDb
        ("UPDATE ai_providers SET name=?3,base_url=?5,api_key=?6,rpm_limit=NULLIF(?7,'')," ++
         "mistral_subscription=CASE WHEN api_key=?6 THEN mistral_subscription ELSE 0 END," ++
         "mistral_usage_session=CASE WHEN api_key=?6 THEN mistral_usage_session ELSE '' END," ++
         "max_concurrency=NULLIF(?8,''),custom_models_json=?9,updated_at=?10 " ++
         "WHERE id=?1 AND provider_type=?2 AND enabled=?4 AND created_by_user_id=?11 " ++
         "AND (?12='1' OR (base_url=?5 AND api_key=?6)) RETURNING id;")
        (#[p.id, p.providerType, p.name, if p.enabled then "1" else "0", p.baseUrl, p.apiKey,
          rpmParam, concParam, renderCustomModelsJson p.customModels, p.updatedAt, p.createdByUserId,
          if credentialOwner then "1" else "0"])
      return res.bind fun rows => if rows.size == 2 then .ok () else .error "provider_changed"
    let res ← execParamQuery st.missionsDb
      ("INSERT INTO ai_providers(id,provider_type,name,enabled,base_url,api_key,rpm_limit,max_concurrency,custom_models_json,sort_order,updated_at,created_by_user_id,cli_proxy_auth_file,account_email,reserve_only,mistral_subscription,mistral_usage_session) " ++
       "VALUES(?1,?2,?3,?4,?5,?6,NULLIF(?7,''),NULLIF(?8,''),?9,COALESCE((SELECT MAX(sort_order)+1 FROM ai_providers WHERE provider_type=?2),0),?10,?11,?12,?13,CAST(?14 AS INTEGER),NULLIF(?15,''),?16) " ++
       "ON CONFLICT(id) DO UPDATE SET provider_type=excluded.provider_type,name=excluded.name,enabled=excluded.enabled,base_url=excluded.base_url,api_key=excluded.api_key,rpm_limit=excluded.rpm_limit,max_concurrency=excluded.max_concurrency,custom_models_json=excluded.custom_models_json,updated_at=excluded.updated_at," ++
       "cli_proxy_auth_file=CASE WHEN excluded.cli_proxy_auth_file<>'' THEN excluded.cli_proxy_auth_file ELSE ai_providers.cli_proxy_auth_file END," ++
       "account_email=CASE WHEN excluded.account_email<>'' THEN excluded.account_email ELSE ai_providers.account_email END," ++
       "mistral_subscription=CASE WHEN api_key=excluded.api_key AND provider_type=excluded.provider_type THEN mistral_subscription ELSE 0 END," ++
       "mistral_usage_session=CASE WHEN api_key=excluded.api_key AND provider_type=excluded.provider_type THEN mistral_usage_session ELSE '' END," ++
       "reserve_only=excluded.reserve_only;") params
    return res.map (fun _ => ())

/-- Durably bind a verified CLIProxyAPI auth file (and optional email) to an existing SQLite provider row. -/
def bindAIProviderAuthFile (st : CoreStore) (providerId authFile email updatedAt : String) : IO (Except String Bool) := do
  let pid := providerId.trimAscii.toString
  let af := authFile.trimAscii.toString
  let em := email.trimAscii.toString
  if pid.isEmpty || af.isEmpty then return .error "invalid_provider_binding"
  let res ← execParamQuery st.missionsDb
    ("UPDATE ai_providers SET cli_proxy_auth_file=?2," ++
     "account_email=CASE WHEN account_email='' AND ?3<>'' THEN ?3 ELSE account_email END," ++
     "updated_at=CASE WHEN ?4<>'' THEN ?4 ELSE updated_at END " ++
     "WHERE id=?1 RETURNING id;")
    #[pid, af, em, updatedAt]
  return res.map fun rows => rows.size == 2

/-- Append a provider-account audit entry. `fields` names the changed fields only; values
    (keys, URLs, names) are never recorded. -/
def appendProviderAuditLog (st : CoreStore) (userId role action providerId : String)
    (fields : Array String) (createdAt : String) : IO Unit := do
  discard <| execParamQuery st.missionsDb
    "INSERT INTO provider_audit_log(user_id,role,action,provider_id,fields,created_at) VALUES(?1,?2,?3,?4,?5,?6);"
    #[userId, role, action, providerId, String.intercalate "," fields.toList, createdAt]

/-- Most recent provider-account audit entries (newest first) as a JSON array string. -/
def listProviderAuditLogJson (st : CoreStore) (limit : Nat := 200) : IO String := do
  match ← execParamQuery st.missionsDb
    "SELECT a.id,a.user_id,COALESCE(u.username,''),a.role,a.action,a.provider_id,a.fields,a.created_at FROM provider_audit_log a LEFT JOIN users u ON u.id=a.user_id ORDER BY a.id DESC LIMIT ?1;"
    #[toString limit] with
  | .error _ => return "[]"
  | .ok rows =>
    let mut items : Array String := #[]
    for i in [1:rows.size] do
      let r := rows[i]!
      let g (k : Nat) := (r[k]?).getD ""
      let fieldsArr := ((g 6).splitOn ",").filter (!·.isEmpty) |>.map jsonEscape
      items := items.push s!"\{\"id\":{(g 0).toNat?.getD 0},\"user_id\":{jsonEscape (g 1)},\"username\":{jsonEscape (g 2)},\"role\":{jsonEscape (g 3)},\"action\":{jsonEscape (g 4)},\"provider_id\":{jsonEscape (g 5)},\"fields\":[{String.intercalate "," fieldsArr}],\"created_at\":{jsonEscape (g 7)}}"
    return "[" ++ String.intercalate "," items.toList ++ "]"

/-- `(user_id, username)` pairs, used to label who added a provider account. -/
def listUsernamesById (st : CoreStore) : IO (Array (String × String)) := do
  match ← execParamQuery st.missionsDb "SELECT id,username FROM users;" #[] with
  | .error _ => return #[]
  | .ok rows =>
    let mut out : Array (String × String) := #[]
    for i in [1:rows.size] do
      out := out.push (((rows[i]!)[0]?).getD "", ((rows[i]!)[1]?).getD "")
    return out

/-- Delete an `AIProviderRecord` by `id`. -/
def deleteAIProvider (st : CoreStore) (pid : String) : IO (Except String Unit) := do
  let res ← execParamQuery st.missionsDb "DELETE FROM ai_providers WHERE id=?1;" #[pid]
  return res.map (fun _ => ())

/-- Non-zero FNV-1a 64-bit hash for non-empty job IDs (`0` iff empty string), used by
    `OrbCore.Spec.verifyRemoteReplaySupersession` (`0 import Lean`). -/
def nonZeroJobIdHash (s : String) : UInt64 :=
  let trimmed := s.trimAscii.toString
  if trimmed.isEmpty then 0
  else Id.run do
    let mut h : UInt64 := 14695981039346656037
    for b in trimmed.toUTF8 do
      h := (h ^^^ b.toUInt64) * 1099511628211
    return if h == 0 then 1 else h

/-- Encode mission status string into `Orb.Kernel.activationRollbackAdmit` domain (`0..10`, `255` unknown). -/
def encodeRollbackStatus (status : String) : UInt8 :=
  match status with
  | "pending" => 0
  | "active" => 1
  | "awaiting_user" => 2
  | "acknowledged" => 3
  | "waiting_background" => 4
  | "completed" => 5
  | "failed" => 6
  | "interrupted" => 7
  | "blocked" => 8
  | "not_feasible" => 9
  | "paused" => 10
  | "waiting_rate_limit" => 7
  | _ => 255

/-- Atomically restore pre-activation `(snapshotStatus, snapshotReason)` after a rejected local or
    remote dispatch attempt, gated by `Orb.Kernel.activationRollbackAdmit`:
    - Admits `pending (0)` (remote pre-dispatch activation), `active (1)` (host pre-dispatch activation),
      and idempotent `currentStatus == snapshotStatus` when zero non-terminal `mission_runs` exist.
    - Strictly fences `acknowledged (3)` (`StickyFence`), live non-terminal runs (`hasActiveRun = 1`),
      and third-party concurrent transitions (`completed`, `failed`, etc.). -/
def restoreMissionStatus
    (st : CoreStore) (missionId snapshotStatus snapshotReason updatedAt : String) : IO (Except String Bool) :=
  withImmediateTx st.missionsDb do
    let q ← execParamQueryUnlocked st.missionsDb
      "SELECT m.status, (SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal') FROM missions m WHERE m.id=?1;"
      #[missionId]
    match q with
    | .error e => return .error e
    | .ok rows =>
      if rows.size ≤ 1 then
        return .error s!"mission_not_found:{missionId}"
      let curStatus := (rows[1]?.bind (·[0]?)).getD ""
      let liveRuns := ((rows[1]?.bind (·[1]?)).bind String.toNat?).getD 0
      let exactStatusGuard :=
        curStatus == "pending" || curStatus == "active" || curStatus == snapshotStatus
      let curCode := encodeRollbackStatus curStatus
      let snapCode := encodeRollbackStatus snapshotStatus
      let hasActiveRun : UInt8 := if liveRuns > 0 then 1 else 0
      if !exactStatusGuard || Orb.Kernel.activationRollbackAdmit curCode snapCode hasActiveRun != 1 then
        return .ok false
      let upd ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET status=?2,terminal_reason=?3,state_revision=state_revision+1,updated_at=?4 WHERE id=?1;"
        #[missionId, snapshotStatus, snapshotReason, updatedAt]
      match upd with
      | .error ue => return .error ue
      | .ok _ => return .ok true

/-- Extra condition for the recursive member of an archive tree walk (parent alias `t` carrying
    `t.superseded_by`, child alias `m`). A child that already superseded its parent
    (`m.id = t.superseded_by`) is an independent replacement and stays out of every archive walk.
    With `skipForks`, any other child tagged `fork-of:<its parent>` also stays out of the tree. -/
def archiveTreeForkFilterSql (skipForks : Bool) : String :=
  " AND m.id <> t.superseded_by" ++
  if skipForks then " AND instr(COALESCE(m.tags,''), '\"fork-of:' || t.id || '\"')=0" else ""

/-- Transfer writes authorize precisely two distinct rows. A proposed new edge may
    replace a clear, never a committed link. Resolve a retry against the stored
    link. Any third ID lacks a row in this snapshot and must remain unresolved.
    No fact from the prospective snapshot is published before commit. -/
private def admitsTransferEdge (source target : String) (src dst : Array String) : Bool := Id.run do
  let some revision := src[6]?.bind String.toNat? | return false
  let some targetRevision := dst[6]?.bind String.toNat? | return false
  let some previous := src[7]? | return false
  let some onward := dst[7]? | return false
  let ids := #[source, target, previous, onward]
  let next := if previous.isEmpty then target else previous
  let proposed := if previous.isEmpty then revision + 1 else revision
  let facts : List Orb.Lineage.Fact := [
    .confirmed 0 proposed (some (ids.idxOf next)),
    .confirmed 1 targetRevision (if onward.isEmpty then none else some (ids.idxOf onward))]
  return Orb.Lineage.resolve facts (fun id => if id == 0 then proposed else targetRevision) 0 2 == .current 1

/-- The selected harness and any explicit model and effort choices. -/
structure TransferTarget where
  backend : String
  model? : Option String
  effort? : Option String
  deriving Repr, DecidableEq

/-- A confirmed stopped source may authorize the archive alongside an idle fork.
    Keep the selection the operator actually requested, including optional defaults. -/
structure ForkArchiveIntent where
  id : String
  sessionEpoch : UInt64
  revision : Nat
  generation : Nat
  target : TransferTarget
  now : UInt64
  deriving Repr, DecidableEq

def handoffArgs (source dest owner : String) (epoch : UInt64) (revision generation : Nat)
    (target? : Option TransferTarget) : Array String :=
  #[source, dest, owner, toString epoch, toString revision, toString generation,
    (target?.map (·.backend)).getD "", (target?.bind (·.model?)).getD "", (target?.bind (·.effort?)).getD ""]

def handoffInsertSql : String :=
  "INSERT OR IGNORE INTO mission_handoff_jobs " ++
  "(source_id,successor_id,owner_id,session_epoch,revision,generation,backend,model,effort,id,due,deadline,from_fork) " ++
  "SELECT ?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13 FROM missions m JOIN missions d " ++
  "ON d.id=?2 AND d.parent_mission_id=m.id AND d.owner_user_id=m.owner_user_id " ++
  "WHERE m.id=?1 AND m.owner_user_id=?3 AND m.state_revision=?5 AND m.run_generation=?6 " ++
  "AND (?13='0' OR (d.status='awaiting_user' AND d.placement_kind<>'client' " ++
  "AND m.placement_kind<>'client' AND m.superseded_by_mission_id='' AND m.status IN " ++
  "('interrupted','cancelled','paused','completed','succeeded','failed','not_feasible','blocked','acknowledged'," ++
  "'waiting_user','awaiting_user','waiting_for_user','needs_input','awaiting_approval','error','errored','timed_out'))) " ++
  "RETURNING id;"

/-- Transfer-archive prelude (`docs/specs/harness-transfer-archive.md`); the caller holds the
    `missionsDb` write transaction and rolls it back when the archive is refused afterwards.
    `successorId` replaces `sourceId`: it must be a conversation fork of it (`fork-of:<sourceId>`),
    have the same owner and not be archived. The source's direct children that are still live
    (busy, an open run or an armed wake-up anywhere below them) move under the successor, the
    source's armed child-completion and time wake-ups move to the successor at its
    `run_generation`, and the source records `superseded_by_mission_id`.
    Returns true only for a replay of an already committed transfer. -/
private def adoptTransferSuccessorUnlocked
    (st : CoreStore) (sourceId successorId updatedAt : String)
    (expectedRevision? expectedGeneration? : Option Nat)
    (target? : Option TransferTarget) : IO (Except String Bool) := do
  let q ← execParamQueryUnlocked st.missionsDb
    ("SELECT m.id,COALESCE(m.status,''),COALESCE(m.owner_user_id,''),COALESCE(m.tags,'[]')," ++
     "COALESCE(m.run_generation,1),COALESCE(m.parent_mission_id,''),m.state_revision,COALESCE(m.superseded_by_mission_id,'')," ++
     "COALESCE(m.backend,''),COALESCE(m.model_override,''),COALESCE(m.model_effort,''),COALESCE(job.state,'') " ++
     "FROM missions m " ++ missionRemoteJobJoinSql ++ "WHERE m.id IN (?1,?2);")
    #[sourceId, successorId]
  match q with
  | .error e => return .error e
  | .ok rows =>
    let dataRows := rows.extract 1 rows.size
    let some src := dataRows.find? (fun r => (r[0]?).getD "" == sourceId)
      | return .error "mission_not_found"
    if successorId == sourceId then return .error "successor_not_fork"
    let some succ := dataRows.find? (fun r => (r[0]?).getD "" == successorId)
      | return .error "successor_not_found"
    let owner := (src[2]?).getD ""
    if (succ[2]?).getD "" != owner then return .error "successor_owner_mismatch"
    if (succ[5]?).getD "" != sourceId || !(parseStringJsonArray ((succ[3]?).getD "[]")).contains s!"fork-of:{sourceId}" then
      return .error "successor_not_fork"
    if Orb.LifecycleEffectFence.isArchivedMissionStatus ((succ[1]?).getD "").trimAscii.toString then
      return .error "successor_archived"
    if !admitsTransferEdge sourceId successorId src succ then
      return .error "transfer_lineage_conflict"
    let stale := expectedRevision?.any (fun n => src[6]?.bind String.toNat? != some n) ||
                 expectedGeneration?.any (fun n => src[4]?.bind String.toNat? != some n)
    if src[7]? == some successorId && src[1]? == some "acknowledged" then
      -- A stale precondition may only acknowledge an identical committed
      -- request, never authorize writes. Missing receipts predate this fence
      -- and still need the legacy retained-worker repair below.
      let prior ← execParamQueryUnlocked st.missionsDb
        ("SELECT request_revision,request_generation,committed_revision,committed_generation " ++
         "FROM mission_handoff_receipts WHERE source_id=?1 AND successor_id=?2;")
        #[sourceId, successorId]
      let .ok receipts := prior | return .error "transfer_receipt_read_failed"
      if let some receipt := receipts[1]? then
        if stale && !(expectedRevision?.isSome && expectedGeneration?.isSome &&
            receipt[0]?.bind String.toNat? == expectedRevision? &&
            receipt[1]?.bind String.toNat? == expectedGeneration? &&
            receipt[2]? == src[6]? && receipt[3]? == src[4]?) then
          return .error "transfer_source_changed"
        return .ok true
    if stale then return .error "transfer_source_changed"
    -- An edited fork cannot replace the source on the strength of its id.
    -- A receipt above is already committed and must survive later edits.
    let destinationStatus := ((succ[1]?).getD "").trimAscii.toString.toLower
    -- The poller stores the job result before settling the mission. Use the
    -- detail view's current-generation binding, never an older failed job.
    let jobState := (succ[11]?).getD ""
    if destinationStatus == "interrupted" || isDeadContinuationOwnerStatus destinationStatus ||
        ["failed", "cancelled", "canceled", "lost", "aborted"].contains jobState then
      return .error "successor_changed"
    if let some target := target? then
      let backend := ((succ[8]?).getD "").trimAscii.toString.toLower
      let model := ((succ[9]?).getD "").trimAscii.toString
      let effort := ((succ[10]?).getD "").trimAscii.toString.toLower
      if backend != target.backend || target.model?.any (· != model) || target.effort?.any (· != effort) then
        return .error "successor_changed"
    let succGen := ((succ[4]?).bind String.toNat?).getD 1
    let reparent ← execParamQueryUnlocked st.missionsDb
      ("WITH RECURSIVE sub(root,id,superseded_by) AS (" ++
       "SELECT c.id,c.id,COALESCE(c.superseded_by_mission_id,'') FROM missions c WHERE c.parent_mission_id=?1 AND c.id<>?2 " ++
       "AND COALESCE(c.owner_user_id,'')=?3 AND COALESCE(c.status,'') NOT IN ('acknowledged','archived') " ++
       "AND instr(COALESCE(c.tags,''), '\"fork-of:' || ?1 || '\"')=0 " ++
       "UNION SELECT s.root,m.id,COALESCE(m.superseded_by_mission_id,'') FROM missions m JOIN sub s ON m.parent_mission_id=s.id " ++
       "WHERE m.id<>s.superseded_by) " ++
       "UPDATE missions SET parent_mission_id=?2,state_revision=state_revision+1,metadata_updated_at=?4 WHERE id IN (" ++
       "SELECT s.root FROM sub s JOIN missions m ON m.id=s.id WHERE " ++
       "m.status IN ('active','pending','waiting_background') " ++
       "OR EXISTS(SELECT 1 FROM mission_runs r WHERE r.mission_id=m.id AND " ++
       "r.execution_state NOT IN ('terminal','completed','failed','aborted')) " ++
       "OR EXISTS(SELECT 1 FROM mission_continuations cc WHERE cc.mission_id=m.id AND cc.phase=1)) " ++
       "AND id NOT IN (SELECT x.root FROM sub x WHERE x.id=?2);")
      #[sourceId, successorId, owner, updatedAt]
    if let .error e := reparent then return .error e
    let moveChildWakes ← execParamQueryUnlocked st.missionsDb
      ("UPDATE OR IGNORE mission_continuations SET mission_id=?2,run_generation=CAST(?3 AS INTEGER),updated_at=?4 " ++
       "WHERE mission_id=?1 AND phase=1 AND trigger_kind='child_mission_terminal';")
      #[sourceId, successorId, s!"{succGen}", updatedAt]
    if let .error e := moveChildWakes then return .error e
    -- A mission holds at most one armed time wake-up (`registerContinuation`): the successor's own wins.
    let moveTimeWake ← execParamQueryUnlocked st.missionsDb
      ("UPDATE OR IGNORE mission_continuations SET mission_id=?2,run_generation=CAST(?3 AS INTEGER),updated_at=?4 " ++
       "WHERE id=(SELECT c.id FROM mission_continuations c WHERE c.mission_id=?1 AND c.phase=1 " ++
       "AND " ++ missionTimerSql "c." ++ " ORDER BY c.due_epoch ASC, c.id ASC LIMIT 1) " ++
       "AND NOT EXISTS(SELECT 1 FROM mission_continuations d WHERE d.mission_id=?2 AND d.phase=1 " ++
       "AND " ++ missionTimerSql "d." ++ ");")
      #[sourceId, successorId, s!"{succGen}", updatedAt]
    if let .error e := moveTimeWake then return .error e
    let link ← execParamQueryUnlocked st.missionsDb
      -- The cascade bumps the revision for every newly archived row. An
      -- already acknowledged source still needs a fresh revision on first link.
      ("UPDATE missions SET superseded_by_mission_id=?2," ++
       "state_revision=state_revision+(status='acknowledged'),updated_at=?3 " ++
       "WHERE id=?1 AND COALESCE(superseded_by_mission_id,'')='';")
      #[sourceId, successorId, updatedAt]
    return link.map (fun _ => false)

/-- Apply a status chosen by a client (archive, reopen, mark finished) to a mission that is not running.
    When `nextStatus == "acknowledged"`, atomically cascades to all `parent_mission_id` descendants,
    refusing with `mission_running` if the mission or any descendant has a live run or live status;
    `blockedBy?` then receives the missions that refused. `fenceArchiveFor id` returns the
    missions that block archiving `id` (empty admits), which may be descendants of `id`.
    A non-empty `successorId` makes it a transfer-archive (`docs/specs/harness-transfer-archive.md`):
    `adoptTransferSuccessorUnlocked` runs first in the same transaction, and conversation forks
    (`fork-of:<parent>`) are neither archived with the mission nor able to block it.
    Reopening a mission archived that way clears its `superseded_by_mission_id`.
    Returns the array of mission IDs whose status actually changed. -/
def setMissionStatusFromClientCascade
    (st : CoreStore) (missionId nextStatus updatedAt : String)
    (fenceArchiveFor : String → IO (Array String) := fun _ => pure #[])
    (successorId : String := "")
    (blockedBy? : Option (IO.Ref (Array String)) := none)
    (expectedRevision? expectedGeneration? : Option Nat := none)
    (target? : Option TransferTarget := none)
    (handoffJob? : Option String := none)
    (revokeTransfer? : Option (String → IO (Except String Nat)) := none) : IO (Except String (Array String)) := do
  let started ← IO.monoMsNow
  let entered ← IO.mkRef started
  let result : Except String (Array String × Bool) ← withImmediateTx st.missionsDb do
    entered.set (← IO.monoMsNow)
    -- Revalidate the durable worker's authority inside the same writer transaction as adoption.
    if let some job := handoffJob? then
      let .ok rows ← execParamQueryUnlocked st.missionsDb
          ("SELECT j.from_fork,d.status,d.state_revision,d.run_generation FROM mission_handoff_jobs j " ++
           "JOIN users u ON u.id=j.owner_id JOIN missions d ON d.id=j.successor_id AND d.owner_user_id=j.owner_id " ++
           "JOIN missions m ON m.id=j.source_id AND m.owner_user_id=j.owner_id " ++
           "WHERE j.id=?1 AND j.source_id=?2 AND j.successor_id=?3 AND j.failure_code=0 " ++
           "AND j.deadline>=CAST(?4 AS INTEGER) AND u.disabled=0 AND u.session_epoch=j.session_epoch;")
          #[job, missionId, successorId, toString (← coreEpochSec)]
        | return .error "transfer_authority_unavailable"
      let some row := rows[1]? | return .error "transfer_source_changed"
      if row[0]? == some "1" &&
          (row[1]? != some "awaiting_user" || row[2]? != some "1" || row[3]? != some "1") then
        return .error "successor_changed"
    else if nextStatus == "acknowledged" then
      -- A synchronous archive cannot choose a different successor while
      -- the durable worker still owns the source.
      let .ok pending ← execParamQueryUnlocked st.missionsDb
          "SELECT 1 FROM mission_handoff_jobs WHERE source_id=?1 AND failure_code=0;" #[missionId]
        | return .error "transfer_authority_unavailable"
      if pending.size > 1 then return .error "transfer_lineage_conflict"
    if nextStatus != "acknowledged" then
      let q ← execParamQueryUnlocked st.missionsDb
        ("SELECT m.status, (SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND " ++
         "r.execution_state NOT IN ('terminal','completed','failed','aborted')) FROM missions m WHERE m.id=?1;")
        #[missionId]
      match q with
      | .error e => return .error e
      | .ok rows =>
        if rows.size ≤ 1 then return .error "mission_not_found"
        let curStatus := (rows[1]?.bind (·[0]?)).getD ""
        let liveRuns := ((rows[1]?.bind (·[1]?)).bind String.toNat?).getD 0
        if liveRuns > 0 then
          return .error "mission_running"
        if curStatus == nextStatus then return .ok (#[], false)
        let upd ← execParamQueryUnlocked st.missionsDb
          ("UPDATE missions SET status=?2,state_revision=state_revision+1,updated_at=?3," ++
           "superseded_by_mission_id=CASE WHEN status IN ('acknowledged','archived') AND EXISTS(" ++
           "SELECT 1 FROM missions s WHERE s.id=missions.superseded_by_mission_id " ++
           "AND instr(COALESCE(s.tags,''), '\"fork-of:' || missions.id || '\"')>0) " ++
           "THEN '' ELSE superseded_by_mission_id END WHERE id=?1;")
          #[missionId, nextStatus, updatedAt]
        if let .error e := upd then return .error e
        if isDeadContinuationOwnerStatus nextStatus then
          if let .error e ← retireOwnerTerminalContinuationsUnlocked st missionId updatedAt then
            return .error e
        return .ok (#[missionId], false)
    else
      let transfer := !successorId.isEmpty
      if transfer then
        match ← adoptTransferSuccessorUnlocked st missionId successorId updatedAt expectedRevision? expectedGeneration? target? with
        | .error e => return .error e
        | .ok true => return .ok (#[], false)
        | .ok false => pure ()
      let q ← execParamQueryUnlocked st.missionsDb
        ("WITH RECURSIVE tree(id,superseded_by) AS (" ++
         "SELECT id, COALESCE(superseded_by_mission_id,'') FROM missions WHERE id=?1 " ++
         "UNION " ++
         "SELECT m.id, COALESCE(m.superseded_by_mission_id,'') FROM missions m JOIN tree t ON m.parent_mission_id = t.id" ++
         archiveTreeForkFilterSql transfer ++ ") " ++
         "SELECT m.id, m.status, (SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND " ++
         "r.execution_state NOT IN ('terminal','completed','failed','aborted')) " ++
         "FROM missions m JOIN tree t ON m.id = t.id;")
        #[missionId]
      match q with
      | .error e => return .error e
      | .ok rows =>
        if rows.size ≤ 1 then return .error "mission_not_found"
        let mut toArchive : Array String := #[]
        let mut blockers : Array String := #[]
        for i in [1:rows.size] do
          let row := rows[i]!
          let id := (row[0]?).getD ""
          let curStatus := (row[1]?).getD ""
          let liveRuns := ((row[2]?).bind String.toNat?).getD 0
          -- Turn acceptance can mark a mission live before its run row is inserted.
          if !Orb.LifecycleEffectFence.admitArchiveFence curStatus.trimAscii.toString liveRuns 0 false then
            blockers := blockers.push id
          else if !id.isEmpty && curStatus != "acknowledged" then
            toArchive := toArchive.push id
        if !blockers.isEmpty then
          if let some ref := blockedBy? then ref.set blockers
          return .error "mission_running"
        -- A legacy transfer may have already archived both controller and workers.
        -- Check retained workers before moving them even when their status will stay archived.
        let toFence := if transfer && rows.size > 2 then
          (rows.extract 1 rows.size).filterMap (·[0]?)
        else toArchive
        for id in toFence do
          let fenced ← fenceArchiveFor id
          if !fenced.isEmpty then
            if let some ref := blockedBy? then ref.set fenced
            return .error "mission_running"
        -- Keep the receipt and native-process fences above before adopting settled work.
        -- The successor remains a version of the source. Its workers retain their own subtrees.
        if transfer then
          let moved ← execParamQueryUnlocked st.missionsDb
            ("UPDATE missions SET parent_mission_id=?2,state_revision=state_revision+1,metadata_updated_at=?3 " ++
             "WHERE parent_mission_id=?1 AND id<>?2 AND owner_user_id=(SELECT owner_user_id FROM missions WHERE id=?1) " ++
             "AND instr(COALESCE(tags,''), '\"fork-of:' || ?1 || '\"')=0;")
            #[missionId, successorId, updatedAt]
          if let .error e := moved then return .error e
          toArchive := toArchive.filter (· == missionId)
        for id in toArchive do
          let upd ← execParamQueryUnlocked st.missionsDb
            "UPDATE missions SET status='acknowledged',state_revision=state_revision+1,run_generation=run_generation+1,updated_at=?2 WHERE id=?1;"
            #[id, updatedAt]
          if let .error e := upd then return .error e
          -- After `adoptTransferSuccessorUnlocked` moved the wake-ups worth keeping, the
          -- archived missions' remaining armed continuations can never fire.
          if let .error e ← retireOwnerTerminalContinuationsUnlocked st id updatedAt then
            return .error e
          -- The receipt must not outlive an interrupted post-commit queue cleanup.
          if transfer then
            if let some revoke := revokeTransfer? then
              if let .error e ← revoke id then return .error e
        if transfer then
          let receipt ← execParamQueryUnlocked st.missionsDb
            ("INSERT OR REPLACE INTO mission_handoff_receipts " ++
             "(source_id,successor_id,request_revision,request_generation,committed_revision,committed_generation) " ++
             "SELECT id,?2,NULLIF(?3,''),NULLIF(?4,''),state_revision,run_generation FROM missions WHERE id=?1;")
            #[missionId, successorId, (expectedRevision?.map toString).getD "",
              (expectedGeneration?.map toString).getD ""]
          if let .error e := receipt then return .error e
          -- The committed source version supersedes every old selection.
          if let .error e ← execParamQueryUnlocked st.missionsDb
              "DELETE FROM mission_handoff_jobs WHERE source_id=?1;" #[missionId] then return .error e
        return .ok (toArchive, transfer)
  if !successorId.isEmpty then
    let finished ← IO.monoMsNow
    let acquired ← entered.get
    IO.eprintln s!"[handoff] db_wait_ms={acquired - started} transaction_ms={finished - acquired} success={result.isOk}"
  match result with
  | .error e => return .error e
  | .ok (changed, adopted) =>
    -- A new edge can leave both statuses unchanged. Invalidate both views
    -- after commit without emitting a spurious archive for the successor.
    if adopted then
      emitMissionPresentationNotice st missionId "mission_updated"
      emitMissionPresentationNotice st successorId "mission_updated"
    return .ok changed

/-- Apply a status chosen by a client (archive, reopen, mark finished) to a mission that is not running.
    Returns `false` when the mission already has that status. A mission with a live run is refused:
    stopping it is the job of cancel/interrupt, and writing a status over a live run would leave the
    run without an owner. -/
def setMissionStatusFromClient
    (st : CoreStore) (missionId nextStatus updatedAt : String)
    (fenceArchive : IO Bool := pure true) : IO (Except String Bool) := do
  match ← setMissionStatusFromClientCascade st missionId nextStatus updatedAt
      (fun id => do return if ← fenceArchive then #[] else #[id]) with
  | .error e => return .error e
  | .ok changed => return .ok (!changed.isEmpty)

/-- Arm a `RemoteWait` recovery record (`mission_remote_waits`) when a remote node pauses on
    `usage_limit_wait` or `node_maintenance_wait`, persisting the failed remote job ID and optional
    scheduled-wakeup origin job ID. -/
def armRemoteMissionWait
    (st : CoreStore)
    (missionId nodeId failedJobId scheduledOriginJobId : String)
    (maxRetries : UInt32 := 10)
    (deadlineEpoch : UInt64 := 0)
    (terminalReason : String := "usage_limit_wait")
    (updatedAt : String := "") : IO (Except String Unit) :=
  withImmediateTx st.missionsDb do
    if nodeId.trimAscii.isEmpty || failedJobId.trimAscii.isEmpty then
      return .error "remote_wait_invalid_ids"
    let q ← execParamQueryUnlocked st.missionsDb
      "SELECT id,status,superseded_by_mission_id,COALESCE(owner_epoch,1),COALESCE(state_revision,1),COALESCE(not_before,0) FROM missions WHERE id=?1;" #[missionId]
    match q with
    | .error e => return .error e
    | .ok rows =>
      if rows.size ≤ 1 then
        return .error s!"mission_not_found:{missionId}"
      let curStatus := (rows[1]?.bind (·[1]?)).getD ""
      let superseded : UInt8 := if ((rows[1]?.bind (·[2]?)).getD "").isEmpty then 0 else 1
      let ownerEpoch := ((rows[1]?.bind (·[3]?)).bind String.toNat?).getD 1 |>.toUInt64
      let stateRev := ((rows[1]?.bind (·[4]?)).bind String.toNat?).getD 1 |>.toUInt32
      let curNotBefore := ((rows[1]?.bind (·[5]?)).bind String.toNat?).getD 0 |>.toUInt64
      let parkPhase : UInt8 :=
        if curStatus == "active" || curStatus == "pending" || curStatus == "interrupted" ||
           curStatus == "awaiting_user" || curStatus == "paused" ||
           curStatus == "waiting_background" || curStatus == "waiting_rate_limit" then 1
        else 6
      let effNotBefore : UInt64 := if deadlineEpoch == 0 then 1 else deadlineEpoch
      let (nextState, effs) := stepMissionSlice
        { phaseCode := parkPhase, superseded := superseded, resumeIntent := 0, ownerEpoch := ownerEpoch, notBeforeEpoch := curNotBefore, stateRevision := stateRev }
        { opCode := 3, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := 1, callerEpoch := ownerEpoch, nowEpoch := 0, reqNotBefore := effNotBefore, markSuperseded := 0 }
      if effs.isEmpty then
        return .error s!"remote_wait_rejected:{curStatus}"
      let parkedStatus := if terminalReason == "usage_limit_wait" then "waiting_rate_limit" else "interrupted"
      let parkedIntent := if parkedStatus == "waiting_rate_limit" then "1" else "0"
      let storedNotBefore := if deadlineEpoch == 0 then curNotBefore else nextState.notBeforeEpoch
      let updM ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET status=?2,terminal_reason=?3,placement_job_id=?4,scheduled_remote_job_id=?5,not_before=?6,resume_intent=?7,state_revision=?8,updated_at=?9 WHERE id=?1 AND status=?10 AND COALESCE(state_revision,1)=CAST(?11 AS INTEGER);"
        #[missionId, parkedStatus, terminalReason, failedJobId, scheduledOriginJobId, s!"{storedNotBefore}", parkedIntent, s!"{nextState.stateRevision}", updatedAt, curStatus, s!"{stateRev}"]
      if let .error ue := updM then return .error ue
      let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok crs := ch | return .error "remote_wait_changes_failed"
      if ((crs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 == 0 then
        return .error "remote_wait_cas_lost"
      let insW ← execParamQueryUnlocked st.missionsDb
        ("INSERT INTO mission_remote_waits(mission_id,node_id,failed_job_id,scheduled_origin_job_id,retries,max_retries,replays,deadline_epoch,updated_at) " ++
         "VALUES(?1,?2,?3,?4,0,?5,0,?6,?7) " ++
         "ON CONFLICT(mission_id) DO UPDATE SET node_id=excluded.node_id,failed_job_id=excluded.failed_job_id,scheduled_origin_job_id=excluded.scheduled_origin_job_id,retries=0,max_retries=excluded.max_retries,deadline_epoch=excluded.deadline_epoch,updated_at=excluded.updated_at;")
        #[missionId, nodeId, failedJobId, scheduledOriginJobId, s!"{maxRetries}", s!"{deadlineEpoch}", updatedAt]
      return insW.map (fun _ => ())

/-- Structured receipt returned by `stepRemoteMissionReplay`. -/
structure RemoteReplayReceipt where
  action               : UInt32
  verdict              : UInt32
  missionStatus        : String
  terminalReason       : String
  placementJobId       : String
  scheduledRemoteJobId : String
  failedJobId          : String
  retries              : UInt32
  replays              : UInt32
  waitActive           : Bool
  deriving Repr, DecidableEq

/-- Execute a single transactional remote wait replay step (`Orb.Kernel.remoteReplayStep` +
    `Orb.Kernel.activationRollbackAdmit` + `OrbCore.Spec.verifyRemoteReplaySupersession`):
    - Pre-flight heals a mission left in `pending` (`usage_limit_wait` / `node_maintenance_wait` /
      `remote_dispatch_failed`) with zero active runs back to `interrupted`.
    - Verifies `RemoteWait` lineage via `verifyRemoteReplaySupersession`: rejects (`superseded`)
      and clears the wait if a manual resume or live run replaced `placement_job_id`, while
      admitting consecutive pre-dispatch `remote_dispatch_failed` attempts.
    - Enforces scheduled-origin binding (`scheduled_recovery_missing_remote_job` when scheduled
      replay lacks `scheduled_remote_job_id`).
    - On transient pre-dispatch error (`dispatchOutcome = 1`, e.g. HTTP 500 `ENOSPC`), atomically
      rolls `pending -> interrupted` (`bit 9 = 512`), restores `scheduled_remote_job_id` to
      `previousOriginJob` when `hasRecoveryHandle = 0` (`bit 10 = 1024`), records the terminal
      `remote_dispatch_failed` run, and advances `mission_remote_waits.failed_job_id = candidateJobId`
      so retry #2 never hits false `409` supersession or `400` missing-job errors! -/
def stepRemoteMissionReplay
    (st : CoreStore)
    (missionId nodeId candidateJobId : String)
    (isScheduledOrigin : Bool)
    (dispatchOutcome : UInt8)
    (hasRecoveryHandle : UInt8 := 0)
    (retryFitsDeadline : UInt8 := 1)
    (nowEpoch : UInt64 := 0)
    (updatedAt : String := "") : IO (Except String RemoteReplayReceipt) :=
  withImmediateTx st.missionsDb do
    if candidateJobId.trimAscii.isEmpty then
      return .error "remote_replay_missing_candidate_job"
    if dispatchOutcome > 2 || hasRecoveryHandle > 1 || retryFitsDeadline > 1 then
      return .error "remote_replay_invalid_flags"
    let mq ← execParamQueryUnlocked st.missionsDb
      ("SELECT m.status, COALESCE(m.terminal_reason,''), COALESCE(m.placement_job_id,''), COALESCE(m.scheduled_remote_job_id,''), COALESCE(m.run_generation,1), " ++
       "(SELECT COUNT(*) FROM mission_runs r WHERE r.mission_id=m.id AND r.execution_state<>'terminal'), " ++
       "COALESCE((SELECT r2.execution_state FROM mission_runs r2 WHERE r2.mission_id=m.id ORDER BY r2.generation DESC, r2.rowid DESC LIMIT 1),''), " ++
       "COALESCE((SELECT r2.terminal_reason FROM mission_runs r2 WHERE r2.mission_id=m.id ORDER BY r2.generation DESC, r2.rowid DESC LIMIT 1),''), " ++
       "COALESCE((SELECT r2.remote_job_id FROM mission_runs r2 WHERE r2.mission_id=m.id ORDER BY r2.generation DESC, r2.rowid DESC LIMIT 1),''), " ++
       "COALESCE(m.superseded_by_mission_id,''), COALESCE(m.owner_epoch,1), COALESCE(m.state_revision,0), " ++
       "COALESCE(m.not_before,0), COALESCE(m.resume_intent,0) " ++
       "FROM missions m WHERE m.id=?1;")
      #[missionId]
    let .ok mrows := mq | return .error (match mq with | .error e => e | .ok _ => "err")
    if mrows.size ≤ 1 then
      return .error s!"mission_not_found:{missionId}"
    let mr := mrows[1]!
    let rawStatus := (mr[0]?).getD ""
    let rawReason := (mr[1]?).getD ""
    let curPlacementJob := (mr[2]?).getD ""
    let curScheduledJob := (mr[3]?).getD ""
    let curRunGen := ((mr[4]?.bind String.toNat?).getD 1).toUInt64
    let liveRunCnt := ((mr[5]?.bind String.toNat?).getD 0)
    let latestExecState := (mr[6]?).getD ""
    let latestRunReason := (mr[7]?).getD ""
    let latestRunJob := (mr[8]?).getD ""
    let supersededFlag : UInt8 := if ((mr[9]?).getD "").isEmpty then 0 else 1
    let ownerEpoch := ((mr[10]?.bind String.toNat?).getD 1).toUInt64
    let curStateRev := ((mr[11]?.bind String.toNat?).getD 0).toUInt32
    let curNotBefore := ((mr[12]?.bind String.toNat?).getD 0).toUInt64
    let curResumeIntent := ((mr[13]?.bind String.toNat?).getD 0).toUInt8

    let wq ← execParamQueryUnlocked st.missionsDb
      "SELECT node_id, failed_job_id, scheduled_origin_job_id, retries, max_retries, replays, deadline_epoch FROM mission_remote_waits WHERE mission_id=?1;"
      #[missionId]
    let .ok wrows := wq | return .error (match wq with | .error e => e | .ok _ => "err")
    if wrows.size ≤ 1 then
      return .error "remote_wait_not_armed"
    let wr := wrows[1]!
    let waitNode := (wr[0]?).getD ""
    let waitFailedJob := (wr[1]?).getD ""
    let waitOriginJob := (wr[2]?).getD ""
    let retries := ((wr[3]?.bind String.toNat?).getD 0).toUInt32
    let maxRetries := ((wr[4]?.bind String.toNat?).getD 10).toUInt32
    let replays := ((wr[5]?.bind String.toNat?).getD 0).toUInt32
    let deadlineEpoch := ((wr[6]?.bind String.toNat?).getD 0).toUInt64

    -- Pre-flight heal if a crash left this waiting mission in transitional `pending` with zero active runs
    let mut snapStatus := rawStatus
    let mut snapReason := if rawReason.isEmpty then "usage_limit_wait" else rawReason
    if snapStatus == "pending" && liveRunCnt == 0 &&
       (rawReason == "usage_limit_wait" || rawReason == "node_maintenance_wait" ||
        rawReason == "remote_dispatch_failed" || latestRunReason == "remote_dispatch_failed") then
      if Orb.Kernel.activationRollbackAdmit 0 7 0 == 1 then
        snapStatus := if snapReason == "usage_limit_wait" then "waiting_rate_limit" else "interrupted"
        if snapReason == "remote_dispatch_failed" then
          snapReason := "usage_limit_wait"
          snapStatus := "waiting_rate_limit"

    if liveRunCnt > 0 || (snapStatus != "interrupted" && snapStatus != "waiting_rate_limit") then
      let clearWord := Orb.Kernel.remoteReplayStep 0 0 1 0 0 0 1 retries maxRetries
      if (clearWord &&& 0xFF) == 1 then
        discard <| execParamQueryUnlocked st.missionsDb "DELETE FROM mission_remote_waits WHERE mission_id=?1;" #[missionId]
      return .error "scheduled_recovery_superseded"

    let nodeMatches : UInt8 := if waitNode == nodeId then 1 else 0
    let latestTerm : UInt8 := if latestExecState == "terminal" then 1 else 0
    let latestDispFailed : UInt8 := if latestRunReason == "remote_dispatch_failed" then 1 else 0
    let supOk :=
      OrbCore.Spec.verifyRemoteReplaySupersession
        1 nodeMatches latestTerm latestDispFailed
        (nonZeroJobIdHash curPlacementJob)
        (nonZeroJobIdHash waitFailedJob)
        (nonZeroJobIdHash latestRunJob)
    let exactStringLineage :=
      waitNode == nodeId && !curPlacementJob.isEmpty && !waitFailedJob.isEmpty &&
      (curPlacementJob == waitFailedJob ||
       (latestExecState == "terminal" && latestRunReason == "remote_dispatch_failed" &&
        !latestRunJob.isEmpty && latestRunJob == curPlacementJob))
    if supOk != 1 || !exactStringLineage then
      if waitNode == nodeId then
        let clearWord := Orb.Kernel.remoteReplayStep 0 0 1 0 0 0 1 retries maxRetries
        if (clearWord &&& 0xFF) == 1 then
          discard <| execParamQueryUnlocked st.missionsDb "DELETE FROM mission_remote_waits WHERE mission_id=?1;" #[missionId]
      return .error "scheduled_recovery_superseded"

    let previousOriginJob :=
      if !curScheduledJob.isEmpty then curScheduledJob else waitOriginJob
    if isScheduledOrigin && previousOriginJob.trimAscii.isEmpty then
      return .error "scheduled_recovery_missing_remote_job"

    if curRunGen == 0xFFFFFFFFFFFFFFFF then
      return .error "run_generation_overflow"
    let nextGen := curRunGen + 1
    let tentativeSchedJob := if isScheduledOrigin then candidateJobId else curScheduledJob
    let snapPhase : UInt8 := if snapStatus == "waiting_rate_limit" then 3 else 4
    let effResumeInt : UInt8 := if snapPhase == 3 then (if curResumeIntent == 0 then 1 else curResumeIntent) else curResumeIntent
    let effNowForResume : UInt64 := if nowEpoch < curNotBefore then curNotBefore else nowEpoch
    let dispatchOp : UInt8 := if snapPhase == 3 then 4 else 0

    -- Transitional pre-dispatch activation (`interrupted | waiting_rate_limit -> pending`) gated by `Orb.Lifecycle` + CAS;
    -- `run_generation` is NOT advanced before `dispatchOutcome` / `remoteReplayStep` outcome is known!
    let (preSlice, preEffs) := stepMissionSlice
      { phaseCode := snapPhase, superseded := supersededFlag, resumeIntent := effResumeInt,
        ownerEpoch := ownerEpoch, notBeforeEpoch := curNotBefore, stateRevision := curStateRev }
      { opCode := dispatchOp, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := effResumeInt,
        callerEpoch := ownerEpoch, nowEpoch := effNowForResume, reqNotBefore := curNotBefore, markSuperseded := 0 }
    if preEffs.isEmpty then
      return .error s!"remote_replay_lifecycle_rejected:{rawStatus}"
    let preRev := preSlice.stateRevision
    let preAct ← execParamQueryUnlocked st.missionsDb
      "UPDATE missions SET status='pending',placement_job_id=?2,scheduled_remote_job_id=?3,state_revision=?4,updated_at=?5 WHERE id=?1 AND status=?6 AND COALESCE(state_revision,0)=CAST(?7 AS INTEGER);"
      #[missionId, candidateJobId, tentativeSchedJob, s!"{preRev}", updatedAt, rawStatus, s!"{curStateRev}"]
    if let .error pe := preAct then return .error pe
    let preChg ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let .ok preCrs := preChg | return .error "remote_replay_changes_failed"
    if ((preCrs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 != 1 then
      return .error "remote_replay_cas_lost"

    let pastDeadline : UInt8 :=
      if deadlineEpoch > 0 && nowEpoch > deadlineEpoch then 1 else 0
    let verdict :=
      Orb.Kernel.remoteReplayStep 0 1 1 pastDeadline dispatchOutcome hasRecoveryHandle retryFitsDeadline retries maxRetries
    let action := verdict &&& 0xFF
    let mustRollbackStatus := (verdict &&& 512) != 0
    let mustRestoreOrigin := (verdict &&& 1024) != 0

    if action == 3 then
      -- `mark_replayed`: remote job started! Gate run claim via `Orb.Lifecycle.verifyRunLifecycleAdmit` and advance `run_generation` now.
      let runPhase : UInt8 := if curRunGen == 0 then 0 else 4
      let runAdmit := verifyRunLifecycleAdmit runPhase 0 supersededFlag 0 0 0 0 curRunGen nextGen ownerEpoch ownerEpoch
      if runAdmit != 1 then
        return .error "remote_replay_run_lifecycle_rejected"
      if preRev == 0xFFFFFFFF then
        return .error "remote_replay_revision_overflow"
      let finalRev := preRev + 1
      let newReplays := replays + 1
      let insRun ← insertMissionRunUnlocked st.missionsDb
        s!"remote-job:{candidateJobId}" missionId s!"{nextGen}" "running" "" candidateJobId updatedAt
      if let .error re := insRun then return .error re
      let updOk ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET status='active',terminal_reason='',not_before=0,resume_intent=0,run_generation=?2,state_revision=?3,updated_at=?4 WHERE id=?1 AND status='pending' AND COALESCE(state_revision,0)=CAST(?5 AS INTEGER);"
        #[missionId, s!"{nextGen}", s!"{finalRev}", updatedAt, s!"{preRev}"]
      if let .error ue := updOk then return .error ue
      let okChg ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok okCrs := okChg | return .error "remote_replay_changes_failed"
      if ((okCrs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 != 1 then
        return .error "remote_replay_cas_lost"
      let delW ← execParamQueryUnlocked st.missionsDb
        "DELETE FROM mission_remote_waits WHERE mission_id=?1;" #[missionId]
      if let .error de := delW then return .error de
      return .ok {
        action := action
        verdict := verdict
        missionStatus := "active"
        terminalReason := ""
        placementJobId := candidateJobId
        scheduledRemoteJobId := tentativeSchedJob
        failedJobId := candidateJobId
        retries := 0
        replays := newReplays
        waitActive := false
      }
    else if action == 4 then
      -- `retry_wait`: roll back transitional `pending -> interrupted | waiting_rate_limit` via `Orb.Lifecycle` + `activationRollbackAdmit`,
      -- keeping `missions.run_generation` unadvanced because no live run was spawned!
      let admitRb := Orb.Kernel.activationRollbackAdmit 0 (encodeRollbackStatus snapStatus) 0
      if !mustRollbackStatus || admitRb != 1 then
        return .error "remote_replay_rollback_invariant_failed"
      let rbOp : UInt8 := if snapStatus == "waiting_rate_limit" then 3 else 5
      let rbNotBefore : UInt64 := if rbOp == 3 then (if curNotBefore > nowEpoch then curNotBefore else nowEpoch + 1) else curNotBefore
      let (rbSlice, rbEffs) := stepMissionSlice
        { phaseCode := 1, superseded := supersededFlag, resumeIntent := 0,
          ownerEpoch := ownerEpoch, notBeforeEpoch := curNotBefore, stateRevision := preRev }
        { opCode := rbOp, hasEvidence := 0, hasTermReceipt := 0, reqResumeInt := 1,
          callerEpoch := ownerEpoch, nowEpoch := nowEpoch, reqNotBefore := rbNotBefore, markSuperseded := 0 }
      if rbEffs.isEmpty then
        return .error "remote_replay_rollback_lifecycle_rejected"
      let insAborted ← insertMissionRunUnlocked st.missionsDb
        s!"remote-job:{candidateJobId}" missionId s!"{curRunGen}" "terminal" "remote_dispatch_failed" candidateJobId updatedAt
      if let .error re := insAborted then return .error re
      let restoredSchedJob :=
        if isScheduledOrigin && mustRestoreOrigin then previousOriginJob else tentativeSchedJob
      let updRb ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET status=?2,terminal_reason=?3,scheduled_remote_job_id=?4,resume_intent=CASE WHEN ?2='waiting_rate_limit' THEN 1 ELSE resume_intent END,state_revision=?5,updated_at=?6 WHERE id=?1 AND status='pending' AND COALESCE(state_revision,0)=CAST(?7 AS INTEGER);"
        #[missionId, snapStatus, snapReason, restoredSchedJob, s!"{rbSlice.stateRevision}", updatedAt, s!"{preRev}"]
      if let .error ue := updRb then return .error ue
      let rbChg ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok rbCrs := rbChg | return .error "remote_replay_changes_failed"
      if ((rbCrs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 != 1 then
        return .error "remote_replay_cas_lost"
      let newRetries := retries + 1
      let updW ← execParamQueryUnlocked st.missionsDb
        "UPDATE mission_remote_waits SET failed_job_id=?2,scheduled_origin_job_id=?3,retries=?4,updated_at=?5 WHERE mission_id=?1;"
        #[missionId, candidateJobId, restoredSchedJob, s!"{newRetries}", updatedAt]
      if let .error we := updW then return .error we
      return .ok {
        action := action
        verdict := verdict
        missionStatus := snapStatus
        terminalReason := snapReason
        placementJobId := candidateJobId
        scheduledRemoteJobId := restoredSchedJob
        failedJobId := candidateJobId
        retries := newRetries
        replays := replays
        waitActive := true
      }
    else
      -- `fail_deadline (2)` or `give_up_fail (5)`: terminal failure gated by `Orb.Lifecycle` (`opCode = 7`), clear wait, record evidence
      let (failSlice, failEffs) := stepMissionSlice
        { phaseCode := 1, superseded := supersededFlag, resumeIntent := 0,
          ownerEpoch := ownerEpoch, notBeforeEpoch := curNotBefore, stateRevision := preRev }
        { opCode := 7, hasEvidence := 1, hasTermReceipt := 0, reqResumeInt := 0,
          callerEpoch := ownerEpoch, nowEpoch := nowEpoch, reqNotBefore := 0, markSuperseded := 0 }
      if failEffs.isEmpty then
        return .error "remote_replay_fail_lifecycle_rejected"
      let termReason := if action == 2 then "remote_wait_deadline_exceeded" else "remote_replay_exhausted"
      let insAborted ← insertMissionRunUnlocked st.missionsDb
        s!"remote-job:{candidateJobId}" missionId s!"{curRunGen}" "terminal" "remote_dispatch_failed" candidateJobId updatedAt
      if let .error re := insAborted then return .error re
      let restoredSchedJob :=
        if isScheduledOrigin && mustRestoreOrigin then previousOriginJob else tentativeSchedJob
      let updFail ← execParamQueryUnlocked st.missionsDb
        "UPDATE missions SET status='failed',terminal_reason=?2,scheduled_remote_job_id=?3,not_before=0,resume_intent=0,state_revision=?4,updated_at=?5 WHERE id=?1 AND status='pending' AND COALESCE(state_revision,0)=CAST(?6 AS INTEGER);"
        #[missionId, termReason, restoredSchedJob, s!"{failSlice.stateRevision}", updatedAt, s!"{preRev}"]
      if let .error ue := updFail then return .error ue
      let failChg ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
      let .ok failCrs := failChg | return .error "remote_replay_changes_failed"
      if ((failCrs[1]?.bind (·[0]?)).bind String.toNat?).getD 0 != 1 then
        return .error "remote_replay_cas_lost"
      let evJson :=
        s!"\{\"terminal_reason\":{jsonEscape termReason},\"summary\":\"Remote wait recovery exhausted or expired\",\"artifact_ref\":\"\",\"verified\":true,\"recorded_at\":{jsonEscape updatedAt}}"
      let insEv ← execParamQueryUnlocked st.missionsDb
        ("INSERT INTO mission_terminal_evidence(mission_id,terminal_reason,summary,artifact_ref,verified,evidence,recorded_at) " ++
         "VALUES(?1,?2,'Remote wait recovery exhausted or expired','',1,?3,?4) " ++
         "ON CONFLICT(mission_id) DO UPDATE SET terminal_reason=excluded.terminal_reason,summary=excluded.summary,evidence=excluded.evidence,recorded_at=excluded.recorded_at;")
        #[missionId, termReason, evJson, updatedAt]
      if let .error ee := insEv then return .error ee
      let delW ← execParamQueryUnlocked st.missionsDb
        "DELETE FROM mission_remote_waits WHERE mission_id=?1;" #[missionId]
      if let .error de := delW then return .error de
      return .ok {
        action := action
        verdict := verdict
        missionStatus := "failed"
        terminalReason := termReason
        placementJobId := candidateJobId
        scheduledRemoteJobId := restoredSchedJob
        failedJobId := candidateJobId
        retries := retries
        replays := replays
        waitActive := false
      }

/-! ## Multi-User Auth, RBAC, Mission Shares, Provider Preferences, Daily Spend & Proxy Tokens -/

structure UserRecord where
  id                  : String
  username            : String
  passwordHash        : String
  role                : String := "member"
  unixUsername?       : Option String := none
  sessionEpoch        : UInt64 := 1
  disabled            : Bool := false
  dailySpendCapCents? : Option UInt64 := none
  createdAt           : String := ""
  updatedAt           : String := ""
  deriving Repr, DecidableEq, Inhabited

structure MissionShareInfo where
  missionId : String
  userId    : String
  username  : String
  createdAt : String
  deriving Repr, DecidableEq, Inhabited

def pbkdf2IterationsDefault : UInt32 := 210000

/-- Decode an even-length hexadecimal string into a `ByteArray` (`none` on malformed chars or odd length). -/
def hexDecodeBytes? (hex : String) : Option ByteArray := Id.run do
  let cs := hex.trimAscii.toString.toList
  if cs.length % 2 != 0 then return none
  let hexNibble? (c : Char) : Option UInt8 :=
    if '0' ≤ c && c ≤ '9' then some (c.toNat - '0'.toNat).toUInt8
    else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10).toUInt8
    else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10).toUInt8
    else none
  let mut out := ByteArray.emptyWithCapacity (cs.length / 2)
  let arr := cs.toArray
  let mut i : Nat := 0
  while i + 1 < arr.size do
    match hexNibble? arr[i]!, hexNibble? arr[i + 1]! with
    | some hi, some lo => out := out.push ((hi <<< 4) ||| lo)
    | _, _ => return none
    i := i + 2
  return some out

/-- Pure-Lean PBKDF2-HMAC-SHA256 fallback (`dkLen = 32` bytes -> 64 lowercase hex chars) using `LeanSys.Auth.hmacSha256Bytes`
    when `libcrypto` is unavailable to `dlopen`. -/
private def pbkdf2Sha256FallbackBytesHex (password : String) (saltBytes : ByteArray) (iterations : UInt32) : String := Id.run do
  let iters := Nat.max 1 iterations.toNat
  let keyBytes := password.toUTF8
  let block1 := saltBytes ++ ByteArray.mk #[0, 0, 0, 1]
  let mut u := hmacSha256Bytes keyBytes block1
  let mut acc := u.data
  for _ in [1:iters] do
    u := hmacSha256Bytes keyBytes u
    let mut next : Array UInt8 := Array.mkEmpty 32
    for j in [0:32] do
      next := next.push (acc[j]! ^^^ u.get! j)
    acc := next
  return bytesToHexLower (ByteArray.mk acc)

def derivePbkdf2Sha256BytesHex (password : String) (saltBytes : ByteArray) (iterations : UInt32 := pbkdf2IterationsDefault) : IO String := do
  let raw ← pbkdf2Sha256HexRaw password saltBytes iterations
  if raw.length == 64 then
    return raw
  return pbkdf2Sha256FallbackBytesHex password saltBytes iterations

def derivePbkdf2Sha256Hex (password salt : String) (iterations : UInt32 := pbkdf2IterationsDefault) : IO String :=
  derivePbkdf2Sha256BytesHex password salt.toUTF8 iterations

def hashPasswordPbkdf2 (password : String) (iterations : UInt32 := pbkdf2IterationsDefault) : IO String := do
  let saltBytes ← match (← OrbNetLeaf.Crypto.randBytes 16) with
    | .ok b => pure b
    | .error e => throw <| IO.userError s!"CSPRNG failed to generate 16-byte PBKDF2 salt: {e}"
  let saltHex := bytesToHexLower saltBytes
  let dkHex ← derivePbkdf2Sha256Hex password saltHex iterations
  return s!"pbkdf2-sha256${iterations}${saltHex}${dkHex}"

def verifyPasswordPbkdf2 (password storedHash : String) : IO Bool := do
  match storedHash.splitOn "$" with
  | ["pbkdf2-sha256", iterStr, saltHex, expectedHex] =>
    let some iterNat := iterStr.toNat? | return false
    if iterNat == 0 || iterNat > 2000000 || saltHex.isEmpty || expectedHex.length != 64 then
      return false
    let actualHex ← derivePbkdf2Sha256Hex password saltHex iterNat.toUInt32
    return ctEqSlice (ByteSlice.ofString actualHex) (ByteSlice.ofString expectedHex.toLower)
  | _ =>
    match storedHash.splitOn ":" with
    | ["pbkdf2", iterStr, saltHex, expectedHex] =>
      let some iterNat := iterStr.toNat? | return false
      let some saltBytes := hexDecodeBytes? saltHex | return false
      if iterNat == 0 || iterNat > 2000000 || saltBytes.isEmpty || expectedHex.length != 64 then
        return false
      let actualHex ← derivePbkdf2Sha256BytesHex password saltBytes iterNat.toUInt32
      return ctEqSlice (ByteSlice.ofString actualHex) (ByteSlice.ofString expectedHex.toLower)
    | _ =>
      return false

def currentUtcDay (nowEpoch : UInt64) : String :=
  (formatEpochIso8601Utc nowEpoch).take 10 |>.toString

/-- Normalize a username into a default unprivileged Linux username (`orb-<slug>`, `<= 31` chars). -/
def defaultUnixUsernameFor (username : String) : String := Id.run do
  let mut slug := ""
  for c in username.trimAscii.toString.toLower.toList do
    if ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') || c == '_' || c == '-' then
      slug := slug.push c
  if slug.isEmpty then slug := "user"
  let cand := ("orb-" ++ slug).take 31 |>.toString
  if validUnixUsername cand then cand else "orb-member"

def validOrbUsername (raw : String) : Bool :=
  let s := raw.trimAscii.toString
  1 ≤ s.length && s.length ≤ 64 &&
  s.all (fun c => c.isAlphanum || c == '_' || c == '-' || c == '.')

private def rowToUserRecord (r : Array String) : UserRecord :=
  let unixRaw := ((r[4]?).getD "").trimAscii.toString
  let capRaw := ((r[7]?).getD "").trimAscii.toString
  {
    id                  := (r[0]?).getD ""
    username            := (r[1]?).getD ""
    passwordHash        := (r[2]?).getD ""
    role                := let rl := (r[3]?).getD "member"; if rl == "admin" then "admin" else "member"
    unixUsername?       := if unixRaw.isEmpty then none else some unixRaw
    sessionEpoch        := (((r[5]?).bind String.toNat?).getD 1).toUInt64
    disabled            := ((r[6]?).getD "0") != "0"
    dailySpendCapCents? := (capRaw.toNat?).map (·.toUInt64)
    createdAt           := (r[8]?).getD ""
    updatedAt           := (r[9]?).getD ""
  }

def getUserById? (st : CoreStore) (userId : String) : IO (Option UserRecord) := do
  if userId.trimAscii.isEmpty then return none
  match ← execParamQuery st.missionsDb
    "SELECT id,username,password_hash,role,COALESCE(unix_username,''),session_epoch,disabled,COALESCE(CAST(daily_spend_cap_cents AS TEXT),''),created_at,updated_at FROM users WHERE id=?1;"
    #[userId] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    return some (rowToUserRecord rows[1]!)

def getUserByUsername? (st : CoreStore) (username : String) : IO (Option UserRecord) := do
  let clean := username.trimAscii.toString
  if clean.isEmpty then return none
  match ← execParamQuery st.missionsDb
    "SELECT id,username,password_hash,role,COALESCE(unix_username,''),session_epoch,disabled,COALESCE(CAST(daily_spend_cap_cents AS TEXT),''),created_at,updated_at FROM users WHERE username=?1 COLLATE NOCASE;"
    #[clean] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    return some (rowToUserRecord rows[1]!)

def getBootstrapAdmin? (st : CoreStore) : IO (Option UserRecord) := do
  match ← execParamQuery st.missionsDb
    "SELECT id,username,password_hash,role,COALESCE(unix_username,''),session_epoch,disabled,COALESCE(CAST(daily_spend_cap_cents AS TEXT),''),created_at,updated_at FROM users WHERE role='admin' AND disabled=0 ORDER BY CASE WHEN LOWER(username)='admin' THEN 0 ELSE 1 END ASC, rowid ASC LIMIT 1;"
    #[] with
  | .error _ => return none
  | .ok rows =>
    if rows.size ≤ 1 then return none
    return some (rowToUserRecord rows[1]!)

/-- Whether `userId` (a stored session issuer or a mission owner) is the server owner: an enabled
    administrator, or the empty legacy owner on an instance that has no stored administrator. -/
def userIsServerOwner (st : CoreStore) (userId : String) : IO Bool := do
  if userId.isEmpty then return (← getBootstrapAdmin? st).isNone
  return ((← getUserById? st userId).map (fun u => !u.disabled && u.role == "admin")).getD false

/-- Legacy aliases are the same principal. Carry the accounting checkpoint
    with the mission so the first post-bootstrap result cannot replay history. -/
private def normalizeMissionOwner (db : SqliteDb) (prior admin : String) : IO (Except String Unit) :=
  withImmediateTx db do
    let query := execParamQueryUnlocked db
    -- Counters are unsigned decimal strings. Compare length then digits,
    -- preserving values beyond SQLite's signed 64-bit integer range.
    let moved ← query
      ("INSERT INTO agy_usage_cursor(owner,conversation,inp,outp,cached) " ++
       "SELECT ?2,conversation,inp,outp,cached FROM agy_usage_cursor WHERE owner=?1 " ++
       "ON CONFLICT(owner,conversation) DO UPDATE SET " ++
       "inp=CASE WHEN inp IS NULL OR (length(excluded.inp),excluded.inp)>(length(inp),inp) THEN excluded.inp ELSE inp END," ++
       "outp=CASE WHEN outp IS NULL OR (length(excluded.outp),excluded.outp)>(length(outp),outp) THEN excluded.outp ELSE outp END," ++
       "cached=CASE WHEN cached IS NULL OR (length(excluded.cached),excluded.cached)>(length(cached),cached) THEN excluded.cached ELSE cached END;")
      #[prior,admin]
    if let .error e := moved then return .error e
    let removed ← query "DELETE FROM agy_usage_cursor WHERE owner=?1;" #[prior]
    if let .error e := removed then return .error e
    let updated ← query "UPDATE missions SET owner_user_id=?2 WHERE COALESCE(owner_user_id,'')=?1;" #[prior,admin]
    return updated.map fun _ => ()

/-- The single-tenant owner used to authenticate with a signed legacy token whose subject
    (for example `prod`) was stored as the owner of the sessions, missions and workspaces it
    created. Once an administrator record exists that same token resolves to the administrator, but
    the stored rows still name the old subject, so the owner's own sessions stopped being the
    owner's (vault and personal memory answered "Administrator required"). Called only after such
    a token has been verified: rows stored under its subject move to the administrator. A subject
    that is, or ever names, a real user is never touched. -/
def adoptLegacyOwnerAlias (st : CoreStore) (legacySubject adminId : String) : IO Unit := do
  let subj := legacySubject.trimAscii.toString
  if subj.isEmpty || adminId.isEmpty || subj == adminId then return
  if (← getUserById? st subj).isSome then return
  discard <| execParamQuery st.projectsDb
    "CREATE INDEX IF NOT EXISTS idx_mcp_sessions_v1_owner ON mcp_sessions_v1(owner);" #[]
  match ← execParamQuery st.projectsDb "SELECT 1 FROM mcp_sessions_v1 WHERE owner=?1 LIMIT 1;" #[subj] with
  | .ok rows =>
    if rows.size > 1 then
      discard <| execParamQuery st.projectsDb "UPDATE mcp_sessions_v1 SET owner=?2 WHERE owner=?1;" #[subj, adminId]
  | .error _ => pure ()
  match ← execParamQuery st.missionsDb "SELECT 1 FROM missions WHERE owner_user_id=?1 LIMIT 1;" #[subj] with
  | .ok rows =>
    if rows.size > 1 then
      discard <| normalizeMissionOwner st.missionsDb subj adminId
      discard <| execParamQuery st.missionsDb "UPDATE workspaces SET owner_user_id=?2 WHERE owner_user_id=?1;" #[subj, adminId]
  | .error _ => pure ()

def getUserSpentTodayCents (st : CoreStore) (userId utcDay : String) : IO (UInt64 × UInt64) := do
  if userId.isEmpty then return (0, 0)
  match ← execParamQuery st.missionsDb
    "SELECT COALESCE(inference_cents,0), COALESCE(compute_cents,0) FROM user_daily_spend WHERE user_id=?1 AND utc_day=?2;"
    #[userId, utcDay] with
  | .error _ => return (0, 0)
  | .ok rows =>
    if rows.size ≤ 1 then return (0, 0)
    let inf := (((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0).toUInt64
    let cmp := (((rows[1]?.bind (·[1]?)).bind String.toNat?).getD 0).toUInt64
    return (inf, cmp)

def addUserSpendCents
    (st : CoreStore) (userId utcDay : String)
    (addInferenceCents addComputeCents : UInt64) (updatedAt : String := "") : IO (Except String Unit) := do
  if userId.isEmpty || (addInferenceCents == 0 && addComputeCents == 0) then
    return .ok ()
  let res ← execParamQuery st.missionsDb
    ("INSERT INTO user_daily_spend(user_id,utc_day,inference_cents,compute_cents,updated_at) " ++
     "VALUES(?1,?2,?3,?4,?5) " ++
     "ON CONFLICT(user_id,utc_day) DO UPDATE SET " ++
     "inference_cents=user_daily_spend.inference_cents+CAST(?3 AS INTEGER), " ++
     "compute_cents=user_daily_spend.compute_cents+CAST(?4 AS INTEGER), " ++
     "updated_at=excluded.updated_at;")
    #[userId, utcDay, s!"{addInferenceCents}", s!"{addComputeCents}", updatedAt]
  return res.map (fun _ => ())

/-- Bootstrap initial `users` from `(username, password)` env pairs and backfill `owner_user_id = ''`
    missions, `project_owners`, and `inbox_state -> user_inbox_state` to `bootstrapAdminId`. -/
def bootstrapUsersAndBackfill
    (st : CoreStore)
    (seedAdmins : Array (String × String))
    (nowAt : String) : IO (Except String String) := do
  for (rawU, rawP) in seedAdmins do
    let uname := rawU.trimAscii.toString
    if !uname.isEmpty && !rawP.isEmpty then
      if (← getUserByUsername? st uname).isNone then
        let uid ← newUuidV4
        let pwHash ← hashPasswordPbkdf2 rawP
        discard <| execParamQuery st.missionsDb
          ("INSERT OR IGNORE INTO users(id,username,password_hash,role,unix_username,session_epoch,disabled,daily_spend_cap_cents,created_at,updated_at,password_seeded) " ++
           "VALUES(?1,?2,?3,'admin',NULL,1,0,NULL,?4,?4,1);")
          #[uid, uname, pwHash, nowAt]
  let bootstrapAdminId ←
    match ← getBootstrapAdmin? st with
    | some adm => pure adm.id
    | none =>
      let uid := "usr_bootstrap_admin"
      let pwHash := "dev-mode-placeholder"
      discard <| execParamQuery st.missionsDb
        ("INSERT OR IGNORE INTO users(id,username,password_hash,role,unix_username,session_epoch,disabled,daily_spend_cap_cents,created_at,updated_at,password_seeded) " ++
         "VALUES(?1,'admin',?2,'admin',NULL,1,0,NULL,?3,?3,1);")
        #[uid, pwHash, nowAt]
      pure uid
  if let .error e ← normalizeMissionOwner st.missionsDb "" bootstrapAdminId then
    return .error e
  discard <| execParamQuery st.missionsDb
    "UPDATE workspaces SET owner_user_id=?1 WHERE COALESCE(owner_user_id,'')='';"
    #[bootstrapAdminId]
  let pSlugs ← execParamQuery st.projectsDb
    ("SELECT DISTINCT slug FROM (" ++
     "SELECT COALESCE(NULLIF(slug,''), id) AS slug FROM projects UNION " ++
     "SELECT slug FROM project_grant UNION " ++
     "SELECT project_slug AS slug FROM context_heads) WHERE slug<>'';") #[]
  if let .ok prs := pSlugs then
    for i in [1:prs.size] do
      let sl := (prs[i]![0]?).getD ""
      if !sl.isEmpty && (sl.splitOn ":").length == 1 then
        discard <| execParamQuery st.projectsDb
          "INSERT OR IGNORE INTO project_owners(slug,owner_user_id,created_at) VALUES(?1,?2,?3);"
          #[sl, bootstrapAdminId, nowAt]
  let ibRows ← execParamQuery st.askDb
    "SELECT entry_key,COALESCE(kind,''),COALESCE(payload_json,''),COALESCE(stamp,0),COALESCE(version,0),COALESCE(client_id,''),COALESCE(mutation_seq,0),COALESCE(value_json,'') FROM inbox_state;" #[]
  if let .ok irs := ibRows then
    for i in [1:irs.size] do
      let ir := irs[i]!
      let eKey := (ir[0]?).getD ""
      let rawKind := (ir[1]?).getD ""
      let rawPayload := (ir[2]?).getD ""
      let rawStamp := (ir[3]?).getD "0"
      let rawVer := (ir[4]?).getD "0"
      let rawClient := (ir[5]?).getD ""
      let rawMutSeq := (ir[6]?).getD "0"
      let valJson := (ir[7]?).getD ""
      let (effKind, effPayload, effStamp, effVer, effClient, effMutSeq) :=
        if rawPayload.isEmpty && !valJson.isEmpty then
          match OrbBin.Json.parse valJson with
          | .ok jv =>
            let k := (jv.fieldStr? "kind").getD (if rawKind.isEmpty then "seen" else rawKind)
            let st := match jv.fieldNat? "stamp" with | some n => s!"{n}" | none => rawStamp
            let vr := match jv.fieldNat? "version" with | some n => s!"{n}" | none => rawVer
            let cl := (jv.fieldStr? "client_id").getD rawClient
            let ms := match jv.fieldNat? "mutation_seq" with | some n => s!"{n}" | none => rawMutSeq
            (k, valJson, st, vr, cl, ms)
          | .error _ => (if rawKind.isEmpty then "seen" else rawKind, valJson, rawStamp, rawVer, rawClient, rawMutSeq)
        else
          (if rawKind.isEmpty then "seen" else rawKind, rawPayload, rawStamp, rawVer, rawClient, rawMutSeq)
      if !eKey.isEmpty then
        discard <| execParamQuery st.askDb
          ("INSERT OR IGNORE INTO user_inbox_state(user_id,entry_key,kind,payload_json,stamp,version,client_id,mutation_seq,updated_at) " ++
           "VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9);")
          #[bootstrapAdminId, eKey, effKind, effPayload, effStamp, effVer, effClient, effMutSeq, nowAt]
  return .ok bootstrapAdminId

/-- Admin user list (`GET /api/admin/users`): strictly omits any mission/project counts, titles, or workspaces! -/
def listUsersAdminJson (st : CoreStore) (utcDay : String) : IO (Except String String) := do
  let q ← execParamQuery st.missionsDb
    ("SELECT u.id, u.username, u.role, COALESCE(u.unix_username,''), u.disabled, " ++
     "COALESCE(CAST(u.daily_spend_cap_cents AS TEXT),''), u.created_at, " ++
     "COALESCE((SELECT d.inference_cents + d.compute_cents FROM user_daily_spend d WHERE d.user_id = u.id AND d.utc_day = ?1), 0) " ++
     "FROM users u ORDER BY u.created_at ASC, u.username ASC;")
    #[utcDay]
  match q with
  | .error e => return .error e
  | .ok rows =>
    if rows.size ≤ 1 then return .ok "[]"
    let mut items : Array String := #[]
    for i in [1:rows.size] do
      let r := rows[i]!
      let uid := (r[0]?).getD ""
      let uname := (r[1]?).getD ""
      let role := (r[2]?).getD "member"
      let unixRaw := (r[3]?).getD ""
      let unixJson := if unixRaw.isEmpty then "null" else jsonEscape unixRaw
      let dis := if ((r[4]?).getD "0") != "0" then "true" else "false"
      let capRaw := (r[5]?).getD ""
      let capJson := match capRaw.toNat? with | some c => s!"{c}" | none => "null"
      let cat := (r[6]?).getD ""
      let spent := ((r[7]?.bind String.toNat?).getD 0)
      items := items.push (
        s!"\{\"id\":{jsonEscape uid},\"username\":{jsonEscape uname},\"role\":{jsonEscape role}," ++
        s!"\"unix_username\":{unixJson},\"disabled\":{dis},\"daily_spend_cap_cents\":{capJson}," ++
        s!"\"spent_today_cents\":{spent},\"created_at\":{jsonEscape cat}}")
    return .ok ("[" ++ String.intercalate "," items.toList ++ "]")

/-- Minimal active user directory (`GET /api/users/directory`) for Share Mission picker:
    returns `[{ id, username }]` only, excluding disabled accounts and the caller. -/
def listUserDirectoryJson (st : CoreStore) (callerUserId : String) : IO (Except String String) := do
  let q ← execParamQuery st.missionsDb
    "SELECT id, username FROM users WHERE disabled=0 AND id<>?1 ORDER BY username ASC;"
    #[callerUserId]
  match q with
  | .error e => return .error e
  | .ok rows =>
    if rows.size ≤ 1 then return .ok "[]"
    let mut items : Array String := #[]
    for i in [1:rows.size] do
      let r := rows[i]!
      items := items.push s!"\{\"id\":{jsonEscape ((r[0]?).getD "")},\"username\":{jsonEscape ((r[1]?).getD "")}}"
    return .ok ("[" ++ String.intercalate "," items.toList ++ "]")

def createUserRecord
    (st : CoreStore)
    (username password role : String)
    (unixUsernameOpt : Option String)
    (dailySpendCapCentsOpt : Option UInt64)
    (nowAt : String) : IO (Except (Nat × String) UserRecord) := do
  let cleanUser := username.trimAscii.toString
  if !validOrbUsername cleanUser then
    return .error (400, "Invalid username (1..64 alphanumeric/._- characters)")
  if password.length < 8 then
    return .error (400, "Password must be at least 8 characters")
  if role != "admin" && role != "member" then
    return .error (400, "Role must be 'admin' or 'member'")
  let effUnix? : Option String :=
    match unixUsernameOpt.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
    | some ux => some ux
    | none => if role == "member" then some (defaultUnixUsernameFor cleanUser) else none
  if let some ux := effUnix? then
    if !validUnixUsername ux then
      return .error (400, s!"Invalid or reserved Linux unix_username '{ux}'")
  let uid ← newUuidV4
  let pwHash ← hashPasswordPbkdf2 password
  let txRes ← withImmediateTx st.missionsDb do
    let dupU ← execParamQueryUnlocked st.missionsDb
      "SELECT COUNT(*) FROM users WHERE username=?1 COLLATE NOCASE;" #[cleanUser]
    let .ok durs := dupU | return .error "user_dup_check_failed"
    if (((durs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0 then
      return .error "conflict:Username already exists"
    if let some ux := effUnix? then
      let dupX ← execParamQueryUnlocked st.missionsDb
        "SELECT COUNT(*) FROM users WHERE unix_username=?1;" #[ux]
      let .ok dxrs := dupX | return .error "unix_dup_check_failed"
      if (((dxrs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0 then
        return .error s!"conflict:Linux unix_username '{ux}' is already assigned"
    let unixParam := effUnix?.getD ""
    let capParam := match dailySpendCapCentsOpt with | some c => s!"{c}" | none => ""
    let ins ← execParamQueryUnlocked st.missionsDb
      ("INSERT INTO users(id,username,password_hash,role,unix_username,session_epoch,disabled,daily_spend_cap_cents,created_at,updated_at) " ++
       "VALUES(?1,?2,?3,?4,NULLIF(?5,''),1,0,NULLIF(?6,''),?7,?7);")
      #[uid, cleanUser, pwHash, role, unixParam, capParam, nowAt]
    return ins.map (fun _ => {
      id := uid
      username := cleanUser
      passwordHash := pwHash
      role := role
      unixUsername? := effUnix?
      sessionEpoch := 1
      disabled := false
      dailySpendCapCents? := dailySpendCapCentsOpt
      createdAt := nowAt
      updatedAt := nowAt
    })
  match txRes with
  | .ok rec => return .ok rec
  | .error e =>
    if e.startsWith "conflict:" then return .error (409, (e.drop 9).toString)
    else return .error (500, e)

def userHasActiveRuns (st : CoreStore) (userId : String) : IO Bool := do
  match ← execParamQuery st.missionsDb
    ("SELECT COUNT(*) FROM mission_runs r JOIN missions m ON m.id = r.mission_id " ++
     "WHERE m.owner_user_id=?1 AND r.execution_state<>'terminal';")
    #[userId] with
  | .ok rows => return (((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0
  | .error _ => return true

def updateUserRecord
    (st : CoreStore)
    (targetUserId : String)
    (newRole? : Option String)
    (newUnixUsername? : Option (Option String))
    (newDisabled? : Option Bool)
    (newDailyCap? : Option (Option UInt64))
    (nowAt : String) : IO (Except (Nat × String) UserRecord) := do
  let some cur ← getUserById? st targetUserId
    | return .error (404, "User not found")
  let effRole := newRole?.getD cur.role
  if effRole != "admin" && effRole != "member" then
    return .error (400, "Role must be 'admin' or 'member'")
  let rawUnixOpt : Option String :=
    match newUnixUsername? with
    | some v => v.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    | none => cur.unixUsername?
  let effUnix? : Option String :=
    match rawUnixOpt with
    | some ux => some ux
    | none => if effRole == "member" then some (defaultUnixUsernameFor cur.username) else none
  if let some ux := effUnix? then
    if !validUnixUsername ux then
      return .error (400, s!"Invalid or reserved Linux unix_username '{ux}'")
  if effUnix? != cur.unixUsername? then
    if ← userHasActiveRuns st targetUserId then
      return .error (409, "Cannot change unix_username while user has active running missions")
  let effDisabled := newDisabled?.getD cur.disabled
  let effCap? := match newDailyCap? with | some c => c | none => cur.dailySpendCapCents?
  let bumpEpoch := effRole != cur.role || effUnix? != cur.unixUsername? || (effDisabled && !cur.disabled)
  let nextEpoch := if bumpEpoch then cur.sessionEpoch + 1 else cur.sessionEpoch
  let txRes ← withImmediateTx st.missionsDb do
    if cur.role == "admin" && !cur.disabled && (effRole != "admin" || effDisabled) then
      let admCnt ← execParamQueryUnlocked st.missionsDb
        "SELECT COUNT(*) FROM users WHERE role='admin' AND disabled=0 AND id<>?1;" #[targetUserId]
      let .ok ars := admCnt | return .error "admin_count_failed"
      if (((ars[1]?.bind (·[0]?)).bind String.toNat?).getD 0) == 0 then
        return .error "bad:Cannot demote or disable the last active admin"
    if let some ux := effUnix? then
      let dupX ← execParamQueryUnlocked st.missionsDb
        "SELECT COUNT(*) FROM users WHERE unix_username=?1 AND id<>?2;" #[ux, targetUserId]
      let .ok dxrs := dupX | return .error "unix_dup_check_failed"
      if (((dxrs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) > 0 then
        return .error s!"conflict:Linux unix_username '{ux}' is already assigned"
    let unixParam := effUnix?.getD ""
    let capParam := match effCap? with | some c => s!"{c}" | none => ""
    let upd ← execParamQueryUnlocked st.missionsDb
      ("UPDATE users SET role=?2, unix_username=NULLIF(?3,''), session_epoch=?4, disabled=?5, " ++
       "daily_spend_cap_cents=NULLIF(?6,''), updated_at=?7 WHERE id=?1;")
      #[targetUserId, effRole, unixParam, s!"{nextEpoch}", if effDisabled then "1" else "0", capParam, nowAt]
    return upd.map (fun _ => {
      cur with
      role := effRole
      unixUsername? := effUnix?
      sessionEpoch := nextEpoch
      disabled := effDisabled
      dailySpendCapCents? := effCap?
      updatedAt := nowAt
    })
  match txRes with
  | .ok rec => return .ok rec
  | .error e =>
    if e.startsWith "bad:" then return .error (400, (e.drop 4).toString)
    else if e.startsWith "conflict:" then return .error (409, (e.drop 9).toString)
    else return .error (500, e)

def resetUserPasswordRecord
    (st : CoreStore) (targetUserId newPassword nowAt : String) : IO (Except (Nat × String) UserRecord) := do
  if newPassword.length < 8 then
    return .error (400, "Password must be at least 8 characters")
  let some cur ← getUserById? st targetUserId
    | return .error (404, "User not found")
  let pwHash ← hashPasswordPbkdf2 newPassword
  let nextEpoch := cur.sessionEpoch + 1
  let res ← execParamQuery st.missionsDb
    "UPDATE users SET password_hash=?2, session_epoch=?3, updated_at=?4, password_seeded=0 WHERE id=?1;"
    #[targetUserId, pwHash, s!"{nextEpoch}", nowAt]
  match res with
  | .ok _ => return .ok { cur with passwordHash := pwHash, sessionEpoch := nextEpoch, updatedAt := nowAt }
  | .error e => return .error (500, e)

/-! ## Dashboard refresh sessions (`docs/specs/session-refresh.md`)

A signed-in client holds a long-lived refresh credential `orb-rt-v1_<sessionId>_<secret>`
next to its 24 h access token. Core stores only the credential's SHA-256, bound to the
user and to the user's `session_epoch` at login, so a password change, reset, role change
or disable (which bump the epoch) revokes every refresh session of that user. Each use
rotates the credential; the previous one stays valid for `refreshGraceSec` so a client
that lost the response can retry, and its later reuse revokes the session. -/

/-- Lifetime of an `orb-jwt-v2` dashboard access token. -/
def accessTokenTtlSec : UInt64 := 86400
/-- Idle lifetime of a refresh session; every successful refresh renews it. -/
def refreshIdleTtlSec : UInt64 := 2592000
/-- How long the credential replaced by a rotation stays accepted. -/
def refreshGraceSec : UInt64 := 300
def refreshTokenPrefix : String := "orb-rt-v1_"

private def isLowerHex (s : String) : Bool :=
  s.toList.all fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')

/-- The session id of a well-formed refresh credential (32 + 64 lowercase hex digits). -/
def refreshSessionId? (token : String) : Option String :=
  if !token.startsWith refreshTokenPrefix then none
  else
    match (token.drop refreshTokenPrefix.length).toString.splitOn "_" with
    | [sid, secret] =>
      if sid.length == 32 && secret.length == 64 && isLowerHex sid && isLowerHex secret then some sid else none
    | _ => none

private def refreshDigest (token : String) : String :=
  bytesToHexLower (sha256Bytes token.toUTF8)

private def mintRefreshCredential (sid? : Option String := none) : IO (Except String (String × String)) := do
  let .ok idBytes ← OrbNetLeaf.Crypto.randBytes 16 | return .error "csprng_failed"
  let .ok secret ← OrbNetLeaf.Crypto.randBytes 32 | return .error "csprng_failed"
  let sid := sid?.getD (bytesToHexLower idBytes)
  return .ok (sid, s!"{refreshTokenPrefix}{sid}_{bytesToHexLower secret}")

/-- Open a refresh session for `u` at its current `session_epoch`; returns the credential
    and its expiry. `client` is a short label (`desktop`, `android`, `web`). -/
def createRefreshSession (st : CoreStore) (u : UserRecord) (client : String) (now : UInt64) :
    IO (Except String (String × UInt64)) := do
  if u.id.isEmpty then return .error "account_not_persisted"
  let .ok (sid, token) ← mintRefreshCredential | return .error "csprng_failed"
  let exp := now + refreshIdleTtlSec
  let label := (client.toList.filter (fun c => c.isAlphanum || c == '-')).take 32
  -- Drop sessions that can no longer be used; a revoked one is kept a day for diagnosis.
  discard <| execParamQuery st.missionsDb
    "DELETE FROM auth_refresh_sessions WHERE expires_at<=?1 OR (revoked_at>0 AND revoked_at+86400<=?1);" #[s!"{now}"]
  let res ← execParamQuery st.missionsDb
    ("INSERT INTO auth_refresh_sessions(id,user_id,session_epoch,token_sha256,prev_token_sha256,rotated_at," ++
     "created_at,last_used_at,expires_at,client,revoked_at) VALUES(?1,?2,?3,?4,'',0,?5,?5,?6,?7,0);")
    #[sid, u.id, s!"{u.sessionEpoch}", refreshDigest token, s!"{now}", s!"{exp}", String.ofList label]
  return res.map fun _ => (token, exp)

/-- Verify and rotate a refresh credential. `.ok (.inl (user, next, exp))` on success,
    `.ok (.inr code)` when Core refuses it for good (`refresh_invalid`, `refresh_expired`,
    `refresh_revoked`, `session_revoked`, `account_disabled`), `.error` when storage failed. -/
def rotateRefreshSession (st : CoreStore) (token : String) (now : UInt64) :
    IO (Except String (Sum (UserRecord × String × UInt64) String)) := do
  let some sid := refreshSessionId? token | return .ok (.inr "refresh_invalid")
  let .ok (_, next) ← mintRefreshCredential (some sid) | return .error "csprng_failed"
  let digest := refreshDigest token
  let same (a b : String) := !b.isEmpty && ctEqSlice (ByteSlice.ofString a) (ByteSlice.ofString b)
  let decision : Except String (Sum (String × UInt64) String) ← withImmediateTx st.missionsDb do
    let .ok rows ← execParamQueryUnlocked st.missionsDb
        ("SELECT s.user_id,s.session_epoch,s.token_sha256,s.prev_token_sha256,s.rotated_at,s.expires_at," ++
         "s.revoked_at,COALESCE(u.session_epoch,-1),COALESCE(u.disabled,0) FROM auth_refresh_sessions s " ++
         "LEFT JOIN users u ON u.id=s.user_id WHERE s.id=?1;") #[sid]
      | return .error "refresh_lookup_failed"
    let some row := rows[1]? | return .ok (Sum.inr "refresh_invalid")
    let field (i : Nat) : String := (row[i]?).getD ""
    let num (i : Nat) : UInt64 := (((row[i]?).bind String.toNat?).getD 0).toUInt64
    let isCurrent := same digest (field 2)
    let isPrevious := same digest (field 3)
    if !isCurrent && !isPrevious then return .ok (Sum.inr "refresh_invalid")
    let revoke : IO (Except String Unit) := do
      return (← execParamQueryUnlocked st.missionsDb
        "UPDATE auth_refresh_sessions SET revoked_at=?2 WHERE id=?1 AND revoked_at=0;" #[sid, s!"{now}"]).map fun _ => ()
    if num 6 != 0 then return .ok (Sum.inr "refresh_revoked")
    if now ≥ num 5 then return .ok (Sum.inr "refresh_expired")
    if isPrevious && !isCurrent && now ≥ num 4 + refreshGraceSec then
      -- A replaced credential came back after the grace window: treat it as stolen.
      let .ok () ← revoke | return .error "refresh_revoke_failed"
      return .ok (Sum.inr "refresh_revoked")
    if field 7 == "-1" || field 1 != field 7 then
      let .ok () ← revoke | return .error "refresh_revoke_failed"
      return .ok (Sum.inr "session_revoked")
    if field 8 != "0" then return .ok (Sum.inr "account_disabled")
    let exp := now + refreshIdleTtlSec
    -- Rotating the current credential makes it the previous one; a retry with the
    -- previous one inside the grace window replaces only the lost current one.
    let (prev, rotatedAt) := if isCurrent then (field 2, now) else (field 3, num 4)
    let .ok _ ← execParamQueryUnlocked st.missionsDb
        ("UPDATE auth_refresh_sessions SET token_sha256=?2,prev_token_sha256=?3,rotated_at=?4," ++
         "last_used_at=?5,expires_at=?6 WHERE id=?1;")
        #[sid, refreshDigest next, prev, s!"{rotatedAt}", s!"{now}", s!"{exp}"]
      | return .error "refresh_rotate_failed"
    return .ok (Sum.inl (field 0, exp))
  match decision with
  | .error e => return .error e
  | .ok (.inr code) => return .ok (.inr code)
  | .ok (.inl (userId, exp)) =>
    let some u ← getUserById? st userId | return .ok (.inr "session_revoked")
    if u.disabled then return .ok (.inr "account_disabled")
    return .ok (.inl (u, next, exp))

/-- Revoke the refresh session a credential (current or previous) belongs to. -/
def revokeRefreshSession (st : CoreStore) (token : String) (now : UInt64) : IO Unit := do
  let some sid := refreshSessionId? token | return
  let digest := refreshDigest token
  discard <| execParamQuery st.missionsDb
    ("UPDATE auth_refresh_sessions SET revoked_at=?3 WHERE id=?1 AND revoked_at=0 " ++
     "AND (token_sha256=?2 OR prev_token_sha256=?2);") #[sid, digest, s!"{now}"]

def deleteUserRecord
    (st : CoreStore) (callerUserId targetUserId : String) : IO (Except (Nat × String) Unit) := do
  if callerUserId == targetUserId then
    return .error (400, "Cannot delete your own account")
  let some cur ← getUserById? st targetUserId
    | return .error (404, "User not found")
  let txRes ← withImmediateTx st.missionsDb do
    if cur.role == "admin" && !cur.disabled then
      let admCnt ← execParamQueryUnlocked st.missionsDb
        "SELECT COUNT(*) FROM users WHERE role='admin' AND disabled=0 AND id<>?1;" #[targetUserId]
      let .ok ars := admCnt | return .error "admin_count_failed"
      if (((ars[1]?.bind (·[0]?)).bind String.toNat?).getD 0) == 0 then
        return .error "bad:Cannot delete the last active admin"
    discard <| execParamQueryUnlocked st.missionsDb "DELETE FROM mission_shares WHERE user_id=?1;" #[targetUserId]
    discard <| execParamQueryUnlocked st.missionsDb "UPDATE mission_proxy_tokens SET revoked=1 WHERE owner_user_id=?1;" #[targetUserId]
    discard <| execParamQueryUnlocked st.missionsDb "DELETE FROM user_provider_prefs WHERE user_id=?1;" #[targetUserId]
    let del ← execParamQueryUnlocked st.missionsDb "DELETE FROM users WHERE id=?1;" #[targetUserId]
    return del.map (fun _ => ())
  match txRes with
  | .ok () => return .ok ()
  | .error e =>
    if e.startsWith "bad:" then return .error (400, (e.drop 4).toString)
    else return .error (500, e)

/-- Determine caller's relationship to `missionId`:
    returns `(missionExists, isOwner, isSharedParticipant)`. -/
def getMissionRelationship (st : CoreStore) (missionId callerUserId : String) : IO (Bool × Bool × Bool) := do
  if missionId.isEmpty then return (false, false, false)
  let q ← execParamQuery st.missionsDb
    ("SELECT COALESCE(m.owner_user_id,''), " ++
     "CASE WHEN EXISTS (SELECT 1 FROM mission_shares s WHERE s.mission_id = m.id AND s.user_id = ?2) THEN '1' ELSE '0' END " ++
     "FROM missions m WHERE m.id = ?1;")
    #[missionId, callerUserId]
  match q with
  | .error _ => return (false, false, false)
  | .ok rows =>
    if rows.size ≤ 1 then return (false, false, false)
    let ownerId := (rows[1]![0]?).getD ""
    let isPart := ((rows[1]![1]?).getD "0") == "1"
    return (true, !callerUserId.isEmpty && ownerId == callerUserId, isPart)

def listMissionSharesJson (st : CoreStore) (missionId : String) : IO (Except String String) := do
  let q ← execParamQuery st.missionsDb
    ("SELECT s.user_id, COALESCE(u.username,''), s.role, s.created_at " ++
     "FROM mission_shares s LEFT JOIN users u ON u.id = s.user_id " ++
     "WHERE s.mission_id = ?1 ORDER BY s.created_at ASC, s.user_id ASC;")
    #[missionId]
  match q with
  | .error e => return .error e
  | .ok rows =>
    if rows.size ≤ 1 then return .ok "[]"
    let mut items : Array String := #[]
    for i in [1:rows.size] do
      let r := rows[i]!
      items := items.push (
        s!"\{\"user_id\":{jsonEscape ((r[0]?).getD "")},\"username\":{jsonEscape ((r[1]?).getD "")}," ++
        s!"\"role\":{jsonEscape ((r[2]?).getD "participant")},\"created_at\":{jsonEscape ((r[3]?).getD "")}}")
    return .ok ("[" ++ String.intercalate "," items.toList ++ "]")

def addMissionShareByUsername
    (st : CoreStore) (missionId ownerUserId targetUsername nowAt : String) : IO (Except (Nat × String) MissionShareInfo) := do
  let some targetUser ← getUserByUsername? st targetUsername
    | return .error (404, "Target user not found")
  if targetUser.disabled then
    return .error (400, "Target user account is disabled")
  if targetUser.id == ownerUserId then
    return .error (400, "Mission owner already has full access")
  let res ← execParamQuery st.missionsDb
    ("INSERT INTO mission_shares(mission_id,user_id,role,granted_by,created_at) " ++
     "VALUES(?1,?2,'participant',?3,?4) " ++
     "ON CONFLICT(mission_id,user_id) DO UPDATE SET role='participant';")
    #[missionId, targetUser.id, ownerUserId, nowAt]
  match res with
  | .ok _ =>
    return .ok { missionId := missionId, userId := targetUser.id, username := targetUser.username, createdAt := nowAt }
  | .error e => return .error (500, e)

def removeMissionShareRecord (st : CoreStore) (missionId targetUserId : String) : IO (Except String Bool) := do
  withImmediateTx st.missionsDb do
    let d ← execParamQueryUnlocked st.missionsDb
      "DELETE FROM mission_shares WHERE mission_id=?1 AND user_id=?2;" #[missionId, targetUserId]
    if let .error e := d then return .error e
    let ch ← execParamQueryUnlocked st.missionsDb "SELECT changes();" #[]
    let n := match ch with | .ok crs => (((crs[1]?.bind (·[0]?)).bind String.toNat?).getD 0) | .error _ => 0
    return .ok (n > 0)

def getUserProviderPrefs (st : CoreStore) (userId : String) : IO (Array (String × Bool)) := do
  if userId.isEmpty then return #[]
  match ← execParamQuery st.missionsDb
    "SELECT provider_id, enabled FROM user_provider_prefs WHERE user_id=?1;" #[userId] with
  | .error _ => throw (IO.userError "Provider preferences temporarily unavailable")
  | .ok rows =>
    let mut out : Array (String × Bool) := #[]
    for i in [1:rows.size] do
      let r := rows[i]!
      out := out.push ((r[0]?).getD "", ((r[1]?).getD "1") != "0")
    return out

def isUserProviderEnabled (prefs : Array (String × Bool)) (providerId : String) : Bool :=
  match prefs.find? (fun (pid, _) => pid == providerId) with
  | some (_, en) => en
  | none => true

def setUserProviderPref (st : CoreStore) (userId providerId : String) (enabled : Bool) (nowAt : String) : IO (Except String Unit) := do
  let res ← execParamQuery st.missionsDb
    ("INSERT INTO user_provider_prefs(user_id,provider_id,enabled,updated_at) VALUES(?1,?2,?3,?4) " ++
     "ON CONFLICT(user_id,provider_id) DO UPDATE SET enabled=excluded.enabled, updated_at=excluded.updated_at;")
    #[userId, providerId, if enabled then "1" else "0", nowAt]
  return res.map (fun _ => ())

/-- An empty account is a tombstone. Keep the revision so an old enrollment
    cannot become current again when the owner selects the same account. -/
def changeNativeOwnerEnrollment (st : CoreStore) (node owner account : String)
    (expected : UInt64) : IO (Except String String) := withImmediateTx st.missionsDb do
  let .ok current ← execParamQueryUnlocked st.missionsDb
      "SELECT owner_id,account_id,revision FROM native_owner_enrollments WHERE node_id=?1;"
      #[node] | return .error "enrollment_unavailable"
  let prior := current[1]?
  let revision := ((prior.bind (·[2]?)).getD "0").toNat?
  unless revision == some expected.toNat do return .error "enrollment_changed"
  unless account.isEmpty do
    let .ok rows ← execParamQueryUnlocked st.missionsDb
        ("SELECT 1 FROM ai_providers WHERE id=?1 AND created_by_user_id=?2 " ++
         "AND provider_type='antigravity' AND enabled=1;") #[account, owner]
      | return .error "enrollment_unavailable"
    if rows.size < 2 then return .error "provider_access_denied"
  if (prior.bind (·[0]?)) == some owner && (prior.bind (·[1]?)) == some account then
    return .ok (toString expected)
  let .ok _ ← execParamQueryUnlocked st.missionsDb
      ("UPDATE mission_proxy_tokens SET revoked=1 WHERE token_sha256 IN " ++
       "(SELECT g.token_sha256 FROM native_antigravity_grants g JOIN remote_node_jobs j " ++
       "ON j.job_id=g.job_id WHERE j.node_id=?1);") #[node]
    | return .error "enrollment_unavailable"
  let next := toString (expected.toNat + 1)
  let result ← execParamQueryUnlocked st.missionsDb
      ("INSERT INTO native_owner_enrollments(node_id,owner_id,account_id,revision) VALUES(?1,?2,?3,?4) " ++
       "ON CONFLICT(node_id) DO UPDATE SET owner_id=excluded.owner_id,account_id=excluded.account_id,revision=excluded.revision;")
      #[node,owner,account,next]
  return result.map fun _ => next

private def nativeMissionAccountSql :=
  "SELECT n.account_id FROM mission_proxy_tokens t JOIN native_antigravity_grants n USING(token_sha256) WHERE t.mission_id=?1 LIMIT 1;"

def nativeMissionAccount? (st : CoreStore) (mission : String) : IO (Except String (Option String)) := do
  return (← execParamQuery st.missionsDb nativeMissionAccountSql #[mission]).map fun rows => rows[1]?.bind (·[0]?)

private def issueProxyToken (st : CoreStore) (tokenPrefix mission owner : String) (expires : UInt64)
    (native? : Option (String × String × String) := none) (relayNode? : Option String := none) : IO (Except String String) := do
  let .ok rnd ← OrbNetLeaf.Crypto.randBytes 24 | return .error "csprng_failed"
  let token := tokenPrefix ++ bytesToHexLower rnd
  let digest := bytesToHexLower (sha256Bytes token.toUTF8)
  withImmediateTx st.missionsDb do
    let insert ← execParamQueryUnlocked st.missionsDb
      "INSERT INTO mission_proxy_tokens(token_sha256,mission_id,owner_user_id,expires_at_epoch,revoked) VALUES(?1,?2,?3,?4,0);"
      #[digest, mission, owner, s!"{expires}"]
    if let .error err := insert then return .error err
    if let some (job, account, model) := native? then
      let prior ← execParamQueryUnlocked st.missionsDb nativeMissionAccountSql #[mission]
      let .ok rows := prior | return .error "antigravity_binding_unavailable"
      if let some bound := rows[1]?.bind (·[0]?) then
        if bound != account then return .error "antigravity_continuity_required"
      let bindingResult ← execParamQueryUnlocked st.missionsDb
        "INSERT INTO native_antigravity_grants(token_sha256,job_id,account_id,model) VALUES(?1,?2,?3,?4);"
        #[digest, job, account, model]
      if let .error err := bindingResult then return .error err
      if let some node := relayNode? then
        -- A Core-held profile may use a shared subscription. Keep the route
        -- revision and intended workspace node immutable for this specific job.
        let shared ← execParamQueryUnlocked st.missionsDb
          ("INSERT INTO native_shared_workspace_bindings(token_sha256,node_id,route_generation,route_kind) " ++
           "SELECT ?1,?2,v.generation,CASE WHEN v.country='' THEN 'direct' ELSE 'vpn' END FROM account_vpn_routes v " ++
           "WHERE v.account_id=?3 AND (v.country='' OR v.country GLOB '[A-Z][A-Z]') AND v.generation>0 RETURNING node_id;")
          #[digest,node,account]
        let .ok placement := shared | return .error "native_workspace_binding_unavailable"
        unless placement[1]? == some #[node] do return .error "native_workspace_route_required"
        let bound ← execParamQueryUnlocked st.missionsDb
          ("INSERT INTO native_job_relay_bindings SELECT ?1,e.node_id,e.revision,v.generation " ++
           "FROM native_owner_enrollments e JOIN account_vpn_routes v ON v.account_id=e.account_id " ++
           "WHERE e.node_id=?2 AND e.owner_id=?3 AND e.account_id=?4 AND length(v.country)=2;")
          #[digest,node,owner,account]
        if let .error err := bound then return .error err
    return .ok token

private def liveProxyRunSql : String :=
  "m.status='active' AND m.superseded_by_mission_id='' AND m.owner_user_id=t.owner_user_id " ++
  "AND m.placement_job_id=j.job_id AND j.mission_id=m.id AND j.state='running' " ++
  "AND json_extract(j.payload_json,'$.proxy_token_sha256')=t.token_sha256 " ++
  "AND (SELECT COUNT(*)=1 AND MAX(r.remote_job_id)=j.job_id FROM mission_runs r " ++
  "WHERE r.mission_id=m.id AND r.generation=m.run_generation AND r.execution_state='running')"

def observeRemoteProxySql : String :=
  "INSERT INTO remote_proxy_leases(token_sha256,job_id,generation,observed_epoch) " ++
  "SELECT t.token_sha256,j.job_id,m.run_generation,CAST(?4 AS INTEGER) FROM remote_node_jobs j " ++
  "JOIN missions m ON m.id=?1 JOIN mission_proxy_tokens t ON t.mission_id=m.id " ++
  "WHERE j.job_id=?2 AND m.run_generation=CAST(?3 AS INTEGER) AND t.revoked=0 AND " ++ liveProxyRunSql ++
  " ON CONFLICT(token_sha256) DO UPDATE SET observed_epoch=excluded.observed_epoch " ++
  "WHERE job_id=excluded.job_id AND generation=excluded.generation AND observed_epoch<excluded.observed_epoch;"

/-- Work belongs to one immutable job, never to the mission's next generation.
    Heartbeats use updated_at and cannot refresh either of these clocks. -/
def noteRemoteJobWork (st : CoreStore) (mid jid : String) (now : UInt64)
    (cpuOnly : Bool := false) : IO Bool := do
  if mid.isEmpty || jid.isEmpty then return false
  let col := if cpuOnly then "last_cpu_epoch" else "last_progress_epoch"
  let .ok rows ← execParamQuery st.missionsDb
    ("UPDATE remote_node_jobs SET " ++ col ++ "=CAST(?3 AS INTEGER) " ++
     "WHERE job_id=?2 AND mission_id=?1 AND state IN ('queued','running') AND " ++ col ++ "<CAST(?3 AS INTEGER) " ++
     "AND EXISTS(SELECT 1 FROM missions m WHERE m.id=?1 AND m.status='active' " ++
     "AND m.placement_job_id=?2) RETURNING job_id;")
    #[mid, jid, toString now] | return false
  return rows.size == 2

private def resolveScopedProxyToken?
    (st : CoreStore) (tokenPrefix rawTok : String) (nowEpoch : UInt64) : IO (Option (String × String)) := do
  let clean := rawTok.trimAscii.toString
  if !clean.startsWith tokenPrefix then return none
  let tokSha := bytesToHexLower (sha256Bytes clean.toUTF8)
  let .ok rows ← execParamQuery st.missionsDb
    ("SELECT t.mission_id,t.owner_user_id,COALESCE(l.job_id,'') FROM mission_proxy_tokens t " ++
     "LEFT JOIN remote_proxy_leases l USING(token_sha256) " ++
     "WHERE t.token_sha256=?1 AND t.mission_id<>'' AND t.revoked=0 AND CASE WHEN l.job_id IS NULL " ++
     "THEN CAST(?2 AS INTEGER)<t.expires_at_epoch ELSE " ++
     "CAST(?2 AS INTEGER)>=l.observed_epoch AND CAST(?2 AS INTEGER)<l.observed_epoch+300 " ++
     "AND CAST(?2 AS INTEGER)<t.expires_at_epoch+29*86400 AND EXISTS (" ++
     "SELECT 1 FROM missions m JOIN remote_node_jobs j ON j.job_id=l.job_id " ++
     "WHERE m.id=t.mission_id AND m.run_generation=l.generation AND " ++ liveProxyRunSql ++ ") END;")
    #[tokSha, toString nowEpoch] | return none
  if let some row := rows[1]? then
    discard <| noteRemoteJobWork st (row[0]?.getD "") (row[2]?.getD "") nowEpoch
  return do
    let row ← rows[1]?
    return (← row[0]?, ← row[1]?)


def mintMissionProxyToken (st : CoreStore) (missionId ownerUserId : String) (expiresAtEpoch : UInt64) :=
  issueProxyToken st "orb-mpt-v1_" missionId ownerUserId expiresAtEpoch

def resolveMissionProxyToken? (st : CoreStore) (rawTok : String) (nowEpoch : UInt64) :=
  resolveScopedProxyToken? st "orb-mpt-v1_" rawTok nowEpoch

/-- Native jobs share the mission revocation ledger. The account and model stay on
    Core, and the first native turn binds subsequent turns to the same account. -/
def mintNativeAntigravityToken (st : CoreStore) (mission owner job account model : String) (expires : UInt64)
    (relayNode? : Option String := none) :
    IO (Except String String) := do
  if [mission, owner, job, account, model].any String.isEmpty then return .error "invalid_antigravity_grant"
  issueProxyToken st "orb-agy-v1_" mission owner expires (some (job, account, model)) relayNode?

structure NativeAntigravityGrant where
  mission : String
  owner : String
  account : String
  model : String
  deriving BEq, Repr

def resolveNativeAntigravityToken? (st : CoreStore) (token : String) (now : UInt64) :
    IO (Option NativeAntigravityGrant) := do
  unless token.startsWith "orb-agy-v1_" do return none
  let digest := bytesToHexLower (sha256Bytes token.toUTF8)
  let .ok rows ← execParamQuery st.missionsDb
      ("SELECT t.mission_id,t.owner_user_id,g.account_id,g.model FROM native_antigravity_grants g " ++
       "JOIN mission_proxy_tokens t USING(token_sha256) JOIN remote_node_jobs j ON j.job_id=g.job_id " ++
       "WHERE t.token_sha256=?1 AND t.revoked=0 AND t.expires_at_epoch>CAST(?2 AS INTEGER) " ++
       "AND NOT EXISTS(SELECT 1 FROM native_shared_workspace_bindings b WHERE b.token_sha256=t.token_sha256) " ++
       "AND j.mission_id=t.mission_id AND j.state IN ('submitting','running','queued');") #[digest,s!"{now}"] | return none
  return do
    let row ← rows[1]?
    return ⟨← row[0]?, ← row[1]?, ← row[2]?, ← row[3]?⟩

def missionProxyTokenSha256 (rawTok : String) : String :=
  let clean := rawTok.trimAscii.toString
  if clean.isEmpty then "" else bytesToHexLower (sha256Bytes clean.toUTF8)

def revokeMissionProxyTokenSha256 (st : CoreStore) (tokSha : String) : IO Unit := do
  let clean := tokSha.trimAscii.toString
  if !clean.isEmpty then
    discard <| execParamQuery st.missionsDb
      "UPDATE mission_proxy_tokens SET revoked=1 WHERE token_sha256=?1;" #[clean]

def revokeSingleMissionProxyToken (st : CoreStore) (rawTok : String) : IO Unit := do
  let clean := rawTok.trimAscii.toString
  if clean.startsWith "sha256:" then
    revokeMissionProxyTokenSha256 st (clean.drop 7).toString
  else if clean.startsWith "orb-mpt-v1_" || clean.startsWith "orb-agy-v1_" then
    revokeMissionProxyTokenSha256 st (missionProxyTokenSha256 clean)

def revokeMissionProxyTokensForMission (st : CoreStore) (missionId : String) : IO Unit := do
  discard <| execParamQuery st.missionsDb
    "UPDATE mission_proxy_tokens SET revoked=1 WHERE mission_id=?1;" #[missionId]

def fallbackProviderTypeDisplayName (pType : String) : String :=
  match pType.trimAscii.toString.toLower with
  | "anthropic" => "Anthropic"
  | "openai" => "OpenAI"
  | "google" => "Google AI"
  | "open-router" => "OpenRouter"
  | "infistar" => "Infistar"
  | "xai" => "xAI (Grok)"
  | "kimi" => "Kimi"
  | "antigravity" => "Antigravity"
  | "muse-code" => "Muse Code"
  | "mistral" => "Mistral"
  | "zai" => "Z.ai (GLM)"
  | "minimax" => "MiniMax"
  | "cerebras" => "Cerebras"
  | "groq" => "Groq"
  | "deepseek" => "DeepSeek"
  | "together" => "Together AI"
  | "perplexity" => "Perplexity"
  | "cohere" => "Cohere"
  | "github-copilot" => "GitHub Copilot"
  | "amp" => "Sourcegraph Amp"
  | "custom" => "Custom (OpenAI-compatible)"
  | _ => pType

/-- Render `AIProviderRecord` with multi-user role redaction & `user_enabled` / `effective_enabled` overlay.
    For `member`, strips `base_url`, stored account `name`, and rate-limit internals while keeping `globally_enabled`, `user_enabled`, and `effective_enabled`. -/
def renderAIProviderForCallerJson
    (p : AIProviderRecord)
    (isAdmin : Bool)
    (userEnabled : Bool := true)
    (observedKeyRpm? : Option UInt32 := none)
    (memberDisplayName? : Option String := none) : String := Id.run do
  let effEnabled := p.enabled && userEnabled
  let enStr := if p.enabled then "true" else "false"
  let userEnStr := if userEnabled then "true" else "false"
  let effEnStr := if effEnabled then "true" else "false"
  let hasKeyStr := if p.apiKey.isEmpty then "false" else "true"
  let statusStr := if effEnabled then "{\"type\":\"connected\"}" else "{\"type\":\"disabled\"}"
  let typeDisp := fallbackProviderTypeDisplayName p.providerType
  let dispName := if isAdmin then p.name else memberDisplayName?.getD typeDisp
  let modelsForCaller :=
    if isAdmin then p.customModels
    else p.customModels.map fun m => { m with rpmLimit? := none, tpmLimit? := none, maxConcurrency? := none }
  let mut kvs : Array String := #[
    s!"\"id\":{jsonEscape p.id}",
    s!"\"provider_type\":{jsonEscape p.providerType}",
    s!"\"provider_type_name\":{jsonEscape typeDisp}",
    s!"\"name\":{jsonEscape dispName}",
    s!"\"enabled\":{enStr}",
    s!"\"globally_enabled\":{enStr}",
    s!"\"user_enabled\":{userEnStr}",
    s!"\"effective_enabled\":{effEnStr}",
    s!"\"has_credentials\":{hasKeyStr}",
    s!"\"has_api_key\":{hasKeyStr}",
    "\"has_oauth\":false",
    "\"uses_oauth\":false",
    "\"auto_reset_on_limit\":false",
    s!"\"status\":{statusStr}",
    s!"\"custom_models\":{renderCustomModelsJson modelsForCaller}"
  ]
  if isAdmin then
    if !p.baseUrl.isEmpty then
      kvs := kvs.push s!"\"base_url\":{jsonEscape p.baseUrl}"
    if let some rpm := p.rpmLimit? then
      kvs := kvs.push s!"\"rpm_limit\":{rpm}"
    if let some conc := p.maxConcurrency? then
      kvs := kvs.push s!"\"max_concurrency\":{conc}"
    kvs := kvs.push s!"\"reserve_only\":{if p.reserveOnly then "true" else "false"}"
    if let some obs := observedKeyRpm? then
      kvs := kvs.push s!"\"observed_key_rpm_limit\":{obs}"
    if !p.updatedAt.isEmpty then
      kvs := kvs.push s!"\"updated_at\":{jsonEscape p.updatedAt}"
  return "{" ++ String.intercalate "," kvs.toList ++ "}"

/-- Register a live `appendMissionEvent` listener on `st` and return an idempotent unregister action. -/
def registerMissionEventListener
    (st : CoreStore)
    (cb : String → UInt64 → String → String → String → IO Unit) : IO (IO Unit) := do
  match st.eventListenersRef? with
  | none => return (pure ())
  | some ref =>
    let tok ← IO.monoNanosNow
    let uid := tok.toUInt64
    ref.modify fun xs => xs.push (uid, cb)
    return do
      ref.modify fun xs => xs.filter (fun (k, _) => k != uid)

/-- A trigger may ignore an insert without raising a SQLite error. Require
    the exact sequence before committing any prepared changes or notices. -/
private def insertPreparedEventUnlocked (db : SqliteDb) (missionId : String) (seq : UInt64)
    (kind payload createdAt : String) (clientFields? : Option (String × String) := none) :
    IO (Except String Unit) := do
  let fields := #[missionId, toString seq, kind, payload, createdAt]
  let ins ← match clientFields? with
    | none =>
      execParamQueryUnlocked db
        "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload,created_at,timestamp) VALUES(?1,?2,?2,?3,?4,?5,?5) RETURNING seq;"
        fields
    | some (eventId, content) =>
      execParamQueryUnlocked db
        "INSERT INTO mission_events(mission_id,seq,sequence,event_type,payload,created_at,timestamp,event_id,content) VALUES(?1,?2,?2,?3,?4,?5,?5,?6,?7) RETURNING seq;"
        (fields ++ #[eventId, content])
  match ins with
  | .error e => return .error e
  | .ok inserted =>
    if inserted.size != 2 || (inserted[1]?.bind (·[0]?)) != some (toString seq) then
      return .error "mission_event_insert_missing"
    return .ok ()

private def automaticSources := #["api:usage-limit-replay", "background-task", "idle-worker-watchdog",
  "transport_auto_resume", "remote-build-terminal", "task-board", "background_wake", "job", "durable_job_terminal"]

def wakeupMetadata (trigger : String) (delay : Option Nat) : JVal :=
  let presentation := if #["child_mission_terminal", "child_mission"].contains trigger then "child_settled"
    else if trigger == "time" then "automatic_reminder" else "background_wake"
  .obj #[("presentation", .str presentation), ("origin", .str trigger),
    ("delay_seconds", ((delay.map JVal.nat).getD .null))]

def stampPresentation (kind raw : String) : String := Id.run do
  if kind != "user_message" then return raw
  let doc := match OrbBin.Json.parse raw with
    | .ok value@(.obj _) => value
    | _ => JVal.obj #[("content", .str raw)]
  let metadata := match doc.field? "metadata" with
    | some value@(.obj _) => value
    | _ => JVal.obj #[]
  let field := fun name => match metadata.fieldOrNull name with
    | .null => doc.fieldOrNull name
    | value => value
  let source := (field "source").asStr?.getD "user"
  let supplied := (field "presentation").asStr?.getD ""
  let presentation :=
    if #["user", "automatic_reminder", "child_settled", "background_wake"].contains supplied then supplied
    else if #["child_mission", "child_mission_terminal", "child_settled"].contains source then "child_settled"
    else if #["wakeup", "scheduler", "automatic_reminder"].contains source then "automatic_reminder"
    else if automaticSources.contains source || field "backgroundWake" != .null ||
        field "resumePrompt" == .bool true || field "resumePrompt" == .nat 1 then "background_wake"
    else "user"
  let origin := ((metadata.fieldStr? "origin").orElse fun _ => doc.fieldStr? "origin").getD source
  let delay := (metadata.fieldNat? "delay_seconds").orElse fun _ => doc.fieldNat? "delay_seconds"
  let stamped := ((metadata.setField "presentation" (.str presentation)).setField "origin" (.str origin)).setField
    "delay_seconds" ((delay.map JVal.nat).getD .null)
  return renderCompact (doc.setField "metadata" stamped)

def stampContextVersion (kind raw : String) (seq : UInt64) : String := Id.run do
  if kind != "context" then return raw
  let .ok doc := OrbBin.Json.parse raw | return raw
  let epoch := (doc.fieldNat? "epoch").getD 0
  let revision := (doc.fieldNat? "revision").getD seq.toNat
  return renderCompact ((doc.setField "epoch" (.nat epoch)).setField "revision" (.nat revision))

/-- Prepare domain changes and their event under a single SQLite write lock.
    Only use unlocked database operations in `prepare`. Returning no payload
    rolls back the transaction and returns a previous result without notifying
    listeners twice. Client turns can commit preceding activity rows alongside
    their final event. Notifications are queued in commit order under the lock. -/
def appendPreparedMissionEvent {α : Type}
    (st : CoreStore) (missionId eventType createdAt : String)
    (prepare : IO (Except String (Option String × α)))
    (clientFields? : Option (String × String) := none)
    (preceding : Array (String × String) := #[]) :
    IO (Except String (UInt64 × String × α)) := do
  let enqueueNotice (n : PendingMissionEventNotice) : IO Bool :=
    match st.eventDispatchState? with
    | none => pure false
    | some dMu =>
      dMu.atomically do
        let s ← get
        let nextQ := s.queue.push n
        if s.draining then
          set { s with queue := nextQ, draining := true }
          return false
        else
          set { s with queue := nextQ, draining := true }
          return true
  let txRes : Except String (UInt64 × Bool × String × α) ← st.missionsDb.mu.atomically do
    if ← st.missionsDb.closedRef.get then return .error "sqlite_closed"
    match ← sqliteExecRaw st.missionsDb.handle "BEGIN IMMEDIATE;" with
    | .error e => return .error s!"tx_begin_failed:{e}"
    | .ok () =>
      let prepared ← try prepare catch _ => pure (.error "mission_event_prepare_failed")
      let (payload?, result) ← match prepared with
        | .error e =>
          discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error e
        | .ok pair => pure pair
      let some payloadJson := payload?
        | discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .ok (0, false, "", result)
      let payloadJson := stampPresentation eventType payloadJson
      let seqRes ← execParamQueryUnlocked st.missionsDb
        nextEventSeqSql #[missionId]
      let .ok srs := seqRes
        | discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error "mission_events_seq_failed"
      let mut nextSeq : UInt64 := (((srs[1]?.bind (·[0]?)).bind String.toNat?).getD 1).toUInt64
      for (kind, body) in preceding do
        if let .error e ← insertPreparedEventUnlocked st.missionsDb missionId nextSeq kind body createdAt then
          discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error e
        nextSeq := nextSeq + 1
      let payloadJson := stampContextVersion eventType payloadJson nextSeq
      let ins ← insertPreparedEventUnlocked st.missionsDb missionId nextSeq eventType payloadJson createdAt clientFields?
      match ins with
      | .error e =>
        discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
        return .error e
      | .ok _ =>
        match ← sqliteExecRaw st.missionsDb.handle "COMMIT;" with
        | .error e =>
          discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error s!"tx_commit_failed:{e}"
        | .ok () =>
          let mut shouldSpawn := false
          let mut seq := nextSeq - preceding.size.toUInt64
          for (kind, body) in preceding do
            if ← enqueueNotice ⟨missionId, seq, kind, body, createdAt⟩ then shouldSpawn := true
            seq := seq + 1
          if ← enqueueNotice ⟨missionId, nextSeq, eventType, payloadJson, createdAt⟩ then shouldSpawn := true
          return .ok (nextSeq, shouldSpawn, payloadJson, result)
  match txRes with
  | .error e => return .error e
  | .ok (committedSeq, shouldSpawn, payloadJson, result) =>
    if committedSeq == 0 then return .ok (0, "", result)
    match st.eventListenersRef?, st.eventDispatchState? with
    | some ref, some dMu =>
      if shouldSpawn then
        spawnMissionEventDrainer ref dMu
    | some ref, none =>
      let listeners ← ref.get
      let mut seq := committedSeq - preceding.size.toUInt64
      for (kind, body) in preceding do
        for (_, cb) in listeners do
          try cb missionId seq kind body createdAt catch _ => pure ()
        seq := seq + 1
      for (_, cb) in listeners do
        try cb missionId committedSeq eventType payloadJson createdAt catch _ => pure ()
    | none, _ => pure ()
    return .ok (committedSeq, payloadJson, result)

/-- Attach the exact version produced by a status transition while its write
    lock is still held. Never infer a version later from the current mission:
    an old notice could then appear to belong to a replacement turn. -/
def appendPreparedMissionStatus {α : Type} (st : CoreStore) (missionId createdAt : String)
    (prepare : IO (Except String (Option String × α))) :
    IO (Except String (UInt64 × String × α)) := do
  let versioned : IO (Except String (Option String × α)) := do
    let prepared ← prepare
    let .ok (some raw, result) := prepared | return prepared
    let .ok doc := OrbBin.Json.parse raw | return .error "invalid_status_payload"
    let some status := doc.fieldStr? "status" | return .error "missing_status"
    let .ok rows ← execParamQueryUnlocked st.missionsDb
        "SELECT run_generation,state_revision FROM missions WHERE id=?1 AND status=?2;" #[missionId, status]
      | return .error "status_version_read_failed"
    let some row := rows[1]? | return .error "status_version_mismatch"
    let some generation := row[0]?.bind String.toNat? | return .error "invalid_status_generation"
    let some revision := row[1]?.bind String.toNat? | return .error "invalid_status_revision"
    let stamped := (doc.setField "run_generation" (.nat generation)).setField "state_revision" (.nat revision)
    return .ok (some (renderCompact stamped), result)
  appendPreparedMissionEvent st missionId "mission_status_changed" createdAt versioned

/-- The final message anchors the batch so all notices follow the child commit. -/
def insertForkWithHistory (st : CoreStore) (m : MissionRecord) (historyJson : String)
    (events : Array (String × String)) (intent? : Option ForkArchiveIntent := none) :
    IO (Except String Unit) := do
  let insert : IO (Except String Unit) := do
    if let .error e ← insertNewMissionUnlocked st m historyJson then return .error e
    if let some intent := intent? then
      let args := handoffArgs m.parentMissionId m.id m.ownerUserId intent.sessionEpoch
        intent.revision intent.generation (some intent.target)
      let .ok rows ← execParamQueryUnlocked st.missionsDb handoffInsertSql
          (args ++ #[intent.id, toString intent.now, toString (intent.now + 300), "1"])
        | return .error "handoff_insert_failed"
      if rows.size != 2 then return .error "transfer_source_changed"
    return .ok ()
  let some (kind, body) := events.back?
    | return ← withImmediateTx st.missionsDb insert
  let prepare : IO (Except String (Option String × Unit)) := do
    match ← insert with
    | .error e => return .error e
    | .ok () => return .ok (some body, ())
  let result ← appendPreparedMissionEvent st m.id kind m.createdAt prepare (preceding := events.pop)
  return result.map (fun _ => ())

def appendMissionEvent
    (st : CoreStore) (missionId eventType payloadJson createdAt : String)
    (generation? : Option UInt64 := none) : IO (Except String UInt64) := do
  let prepare : IO (Except String (Option String × Unit)) := do
    if let some generation := generation? then
      match ← execParamQueryUnlocked st.missionsDb
          "SELECT 1 FROM missions WHERE id=?1 AND run_generation=CAST(?2 AS INTEGER) AND status='active';"
          #[missionId, s!"{generation}"] with
      | .error e => return .error e
      | .ok rows => if rows.size ≤ 1 then return .error "event_generation_fenced"
    return .ok (some payloadJson, ())
  return (← appendPreparedMissionEvent st missionId eventType createdAt prepare).map Prod.fst

/-- Commit one revision of a growing event: update the row `openRow?` finds, or insert one. An
    error from `openRow?` stops the write.
    Allocates the next `seq`, and dispatches `livePayloadJson` to listeners in commit order. -/
private def upsertGrowingEvent
    (st : CoreStore) (missionId eventType fullPayloadJson livePayloadJson createdAt : String)
    (openRow? : IO (Except String (Option Nat))) : IO (Except String UInt64) := do
  let enqueueNotice (n : PendingMissionEventNotice) : IO Bool :=
    match st.eventDispatchState? with
    | none => pure false
    | some dMu =>
      dMu.atomically do
        let s ← get
        let nextQ := s.queue.push n
        if s.draining then
          set { s with queue := nextQ, draining := true }
          return false
        else
          set { s with queue := nextQ, draining := true }
          return true
  let txRes : Except String (UInt64 × Bool) ← st.missionsDb.mu.atomically do
    if ← st.missionsDb.closedRef.get then return .error "sqlite_closed"
    match ← sqliteExecRaw st.missionsDb.handle "BEGIN IMMEDIATE;" with
    | .error e => return .error s!"tx_begin_failed:{e}"
    | .ok () =>
      let seqRes ← execParamQueryUnlocked st.missionsDb nextEventSeqSql #[missionId]
      let .ok srs := seqRes
        | discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error "mission_events_seq_failed"
      let nextSeq : UInt64 := (((srs[1]?.bind (·[0]?)).bind String.toNat?).getD 1).toUInt64
      let found ← openRow?
      let .ok existingId? := found
        | discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error (match found with | .error e => e | .ok _ => "open_row_failed")
      let writeRes : Except String Unit ←
        match existingId? with
        | some rowId =>
          match ← execParamQueryUnlocked st.missionsDb
              "UPDATE mission_events SET seq=CAST(?1 AS INTEGER), sequence=CAST(?1 AS INTEGER), payload=?2, created_at=?3, timestamp=?3 WHERE id=CAST(?4 AS INTEGER);"
              #[s!"{nextSeq}", fullPayloadJson, createdAt, s!"{rowId}"] with
          | .error e => pure (.error e)
          | .ok _ => pure (.ok ())
        | none =>
          insertPreparedEventUnlocked st.missionsDb missionId nextSeq eventType fullPayloadJson createdAt
      match writeRes with
      | .error e =>
        discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
        return .error e
      | .ok () =>
        match ← sqliteExecRaw st.missionsDb.handle "COMMIT;" with
        | .error e =>
          discard <| sqliteExecRaw st.missionsDb.handle "ROLLBACK;"
          return .error s!"tx_commit_failed:{e}"
        | .ok () =>
          let shouldSpawn ← enqueueNotice ⟨missionId, nextSeq, eventType, livePayloadJson, createdAt⟩
          return .ok (nextSeq, shouldSpawn)
  match txRes with
  | .error e => return .error e
  | .ok (committedSeq, shouldSpawn) =>
    match st.eventListenersRef?, st.eventDispatchState? with
    | some ref, some dMu =>
      if shouldSpawn then
        spawnMissionEventDrainer ref dMu
    | some ref, none =>
      let listeners ← ref.get
      for (_, cb) in listeners do
        try cb missionId committedSeq eventType livePayloadJson createdAt catch _ => pure ()
    | none, _ => pure ()
    return .ok committedSeq

/-- Upsert the active open `text_delta` bubble for `(missionId, codexItemId?.getD "")` in-place
    so streaming tokens update a single SQLite snapshot row instead of inserting O(N) full-text
    rows (`O(N^2)` storage). Allocates the next monotonic `seq`/`sequence`, updates the existing
    open `text_delta` row after the latest non-`text_delta` event (or inserts a new row if none
    exists for that `codex_item_id`), and dispatches `livePayloadJson` (carrying both `"content"`
    and incremental `"delta"`) to live event listeners in commit order. -/
def upsertMissionTextDelta
    (st : CoreStore) (missionId fullPayloadJson livePayloadJson createdAt : String)
    (codexItemId? : Option String := none) : IO (Except String UInt64) := do
  let codexKey := codexItemId?.getD ""
  upsertGrowingEvent st missionId "text_delta" fullPayloadJson livePayloadJson createdAt do
    let nonDeltaRes ← execParamQueryUnlocked st.missionsDb
      "SELECT COALESCE(MAX(id), 0) FROM mission_events WHERE mission_id=?1 AND event_type!='text_delta';"
      #[missionId]
    let lastNonDeltaId : Nat :=
      match nonDeltaRes with
      | .ok rows => ((rows[1]?.bind (·[0]?)).bind String.toNat?).getD 0
      | .error _ => 0
    let openRes ← execParamQueryUnlocked st.missionsDb
      ("SELECT id, COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.codex_item_id') END,'') " ++
       "FROM mission_events WHERE mission_id=?1 AND event_type='text_delta' " ++
       "AND id>CAST(?2 AS INTEGER) " ++
       "ORDER BY (CASE WHEN seq>0 THEN seq ELSE COALESCE(sequence,0) END) DESC, id DESC LIMIT 1;")
      #[missionId, s!"{lastNonDeltaId}"]
    return .ok (
      match openRes with
      | .ok rows =>
        if rows.size > 1 && (rows[1]![1]?).getD "" == codexKey then
          (rows[1]![0]?).bind String.toNat?
        else
          none
      | .error _ => none)

/-- Whether `generation` is still this mission's running turn. For use inside a transaction. -/
private def fenceGenerationUnlocked (st : CoreStore) (missionId : String) (generation? : Option UInt64) :
    IO (Except String Unit) := do
  let some generation := generation? | return .ok ()
  match ← execParamQueryUnlocked st.missionsDb
      "SELECT 1 FROM missions WHERE id=?1 AND run_generation=CAST(?2 AS INTEGER) AND status='active';"
      #[missionId, s!"{generation}"] with
  | .error e => return .error e
  | .ok rows => return if rows.size ≤ 1 then .error "event_generation_fenced" else .ok ()

/-- Store a streamed thought as one row that grows, found again by its `thought_id`. -/
def upsertMissionThought
    (st : CoreStore) (missionId thoughtId payloadJson createdAt : String)
    (generation? : Option UInt64 := none) : IO (Except String UInt64) :=
  upsertGrowingEvent st missionId "thinking" payloadJson payloadJson createdAt do
    if let .error e ← fenceGenerationUnlocked st missionId generation? then return .error e
    let .ok rows ← execParamQueryUnlocked st.missionsDb
      ("SELECT id, COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.thought_id') END,'') " ++
       "FROM mission_events WHERE mission_id=?1 AND event_type='thinking' " ++
       "ORDER BY (CASE WHEN seq>0 THEN seq ELSE COALESCE(sequence,0) END) DESC, id DESC LIMIT 1;")
      #[missionId] | return .error "thought_lookup_failed"
    let some row := rows[1]? | return .ok none
    return .ok (if row[1]? == some thoughtId then row[0]?.bind String.toNat? else none)

/-- Whether this mission's `thinking` rows without a `thought_id` are pieces of a thought. Claude
    and Pi stream thoughts, and Core stored each piece as a row until 22 December 2026. The other
    harnesses report whole thoughts, which must stay separate. -/
def storesThoughtPieces (st : CoreStore) (missionId : String) : IO Bool := do
  let .ok rows ← execParamQuery st.missionsDb "SELECT LOWER(COALESCE(backend,'')) FROM missions WHERE id=?1;" #[missionId]
    | return false
  return #["claudecode", "claude", "pi"].contains ((rows[1]?.bind (·[0]?)).getD "")

/-- Mark a stored piece of a thought, so clients join it to its neighbours. -/
def stampThoughtPiece (pieces : Bool) (evType payloadJson : String) : String := Id.run do
  if pieces && evType == "thinking" then
    if let .ok (.obj pairs) := OrbBin.Json.parse payloadJson then
      unless pairs.any (fun (k, _) => k == "thought_id") do
        return renderCompact (.obj (pairs.push ("fragment", .bool true)))
  return payloadJson

/-- Strip internal `"delta"` field from a `text_delta` payload that already carries full `"content"`,
    keeping legacy SSE and non-incremental subscribers on exact full-snapshot semantics. -/
def stripInternalDeltaFromPayload (payloadJson : String) : String := Id.run do
  if let .ok (.obj pairs) := OrbBin.Json.parse payloadJson then
    let hasContent := pairs.any (fun (k, _) => k == "content")
    let hasDelta := pairs.any (fun (k, _) => k == "delta")
    if hasContent && hasDelta then
      return renderCompact (.obj (pairs.filter (fun (k, _) => k != "delta")))
  return payloadJson

/-- Synthesize canonical `payload` JSON when reading legacy `mission_events` rows whose `payload`
    is `'{}'` or `''` and whose structured fields live in `event_id`, `tool_call_id`, `tool_name`,
    `content` (or `content_file`), and `metadata`. -/
def hydrateMissionEventPayload
    (rootDir rawPayload legacyEventId legacyCallId legacyToolName legacyContent legacyContentFile legacyMeta : String) : IO String := do
  let trimmed := rawPayload.trimAscii.toString
  if !trimmed.isEmpty && trimmed != "{}" then
    return rawPayload
  if legacyEventId.isEmpty && legacyCallId.isEmpty && legacyToolName.isEmpty &&
     legacyContent.isEmpty && legacyContentFile.isEmpty && (legacyMeta.isEmpty || legacyMeta == "{}") then
    return rawPayload
  let effContent ←
    if !legacyContent.isEmpty || legacyContentFile.isEmpty then
      pure legacyContent
    else
      let candPath :=
        if legacyContentFile.startsWith "/" then legacyContentFile
        else s!"{rootDir}/{legacyContentFile}"
      try IO.FS.readFile candPath catch _ => pure ""
  let mut pairs : Array (String × JVal) := #[]
  if !legacyEventId.isEmpty then
    pairs := pairs.push ("event_id", .str legacyEventId)
  if !legacyCallId.isEmpty then
    pairs := pairs.push ("tool_call_id", .str legacyCallId)
  if !legacyToolName.isEmpty then
    pairs := pairs.push ("tool_name", .str legacyToolName)
  pairs := pairs.push ("content", .str effContent)
  if !legacyMeta.isEmpty && legacyMeta != "{}" then
    if let .ok (.obj mp) := OrbBin.Json.parse legacyMeta then
      pairs := pairs.push ("metadata", .obj mp)
  return renderCompact (.obj pairs)

private def bytePrefix (text : String) (budget : Nat) : String := Id.run do
  let mut result := ""
  for character in text do
    if result.utf8ByteSize + character.utf8Size > budget then break
    result := result.push character
  return result

/-- Render one `mission_events` row (`id`, `mission_id`, `seq`, `event_type`, `payload`, `created_at`)
    as the `StoredEvent` JSON object expected by Desktop, iOS, and Android clients. -/
def renderStoredMissionEventJson
    (rowId : UInt64) (missionId : String) (seq : UInt64)
    (evType rawPayload createdAt : String) (maxPayload? : Option Nat := none) : String := Id.run do
  let rawPayload := stampPresentation evType rawPayload
  let mut content := rawPayload
  let mut eventIdJson := "null"
  let mut callIdJson := "null"
  let mut toolNameJson := "null"
  let message := evType == "assistant_message" || evType == "assistant_message_canonical" || evType == "user_message"
  let mut evidence := ""
  let mut extraMetaPairs : Array (String × JVal) := #[]
  if let .ok jv := OrbBin.Json.parse rawPayload then
    if let some eid := jv.fieldStr? "id" then
      eventIdJson := jsonEscape eid
    else if let some eid := jv.fieldStr? "event_id" then
      eventIdJson := jsonEscape eid
    if let some cid := (jv.fieldStr? "tool_call_id").orElse (fun _ => jv.fieldStr? "call_id") then
      callIdJson := jsonEscape cid
    if let some tnm := (jv.fieldStr? "tool_name").orElse (fun _ => jv.fieldStr? "name") then
      toolNameJson := jsonEscape tnm
    if evType == "tool_call" then
      if let some argsV := jv.field? "args" then
        content := renderCompact argsV
      else if let some c := jv.fieldStr? "content" then
        content := c
    else if evType == "tool_result" then
      if let some resV := jv.field? "result" then
        content := match resV with | .str s => s | other => renderCompact other
      else if let some c := jv.fieldStr? "content" then
        content := c
    else
      if let some c := (jv.fieldStr? "content").orElse (fun _ => jv.fieldStr? "message") then
        content := c
    if let some q := jv.fieldBool? "queued" then
      extraMetaPairs := extraMetaPairs.push ("queued", .bool q)
    if let some d := jv.fieldBool? "done" then
      extraMetaPairs := extraMetaPairs.push ("done", .bool d)
    if evType == "thinking" then
      for key in #["thought_id", "fragment", "from_sequence", "truncated"] do
        if let some value := jv.field? key then extraMetaPairs := extraMetaPairs.push (key, value)
    if let some stVal := jv.fieldStr? "status" then
      extraMetaPairs := extraMetaPairs.push ("status", .str stVal)
    if let some srcVal := jv.fieldStr? "source" then
      extraMetaPairs := extraMetaPairs.push ("source", .str srcVal)
    if let some uidVal := jv.fieldStr? "sender_user_id" then
      extraMetaPairs := extraMetaPairs.push ("sender_user_id", .str uidVal)
    if let some unmVal := jv.fieldStr? "sender_username" then
      extraMetaPairs := extraMetaPairs.push ("sender_username", .str unmVal)
    unless message do
      if let some succ := jv.fieldBool? "success" then
        extraMetaPairs := extraMetaPairs.push ("success", .bool succ)
    -- A failed turn's account reference (`RemoteDispatch.turnErrorPayload`) survives history reads.
    if evType == "error" then
      if let some codeVal := jv.fieldStr? "code" then
        extraMetaPairs := extraMetaPairs.push ("code", .str codeVal)
      if let some action@(.obj _) := jv.field? "account_action" then
        extraMetaPairs := extraMetaPairs.push ("account_action", action)
    if let some (.obj mPairs) := jv.field? "metadata" then
      extraMetaPairs := extraMetaPairs ++ mPairs
    if evType == "mission_status_changed" then
      if let some reason := jv.fieldStr? "reason" then
        extraMetaPairs := (extraMetaPairs.filter (fun (k, _) => k != "reason")).push ("reason", .str reason)
      for key in #["run_generation", "state_revision"] do
        if let some version := jv.fieldNat? key then
          extraMetaPairs := (extraMetaPairs.filter (fun (k, _) => k != key)).push (key, .nat version)
    if message then
      -- A history read must not turn a preview into a complete answer.
      -- Keep malformed and conflicting copies visible to strict readers.
      -- Older clients only consult metadata, so fill absent keys there.
      for key in #["bubble_id", "revision", "success", "partial", "truncated", "inbox_preview", "completion_evidence"] do
        if let some value := jv.field? key then
          evidence := evidence ++ "," ++ jsonEscape key ++ ":" ++ renderCompact value
          unless extraMetaPairs.any (fun (k, _) => k == key) do
            extraMetaPairs := extraMetaPairs.push (key, value)
  if let some maxP := maxPayload? then
    if maxP > 0 && (evType == "tool_call" || evType == "tool_result") && content.utf8ByteSize > maxP then
      content := bytePrefix content maxP
      if !extraMetaPairs.any (fun (k, _) => k == "truncated") then
        extraMetaPairs := extraMetaPairs.push ("truncated", .bool true)
  let metaJson := renderCompact (.obj extraMetaPairs)
  return s!"\{\"id\":{rowId},\"event_id\":{eventIdJson},\"mission_id\":{jsonEscape missionId},\"sequence\":{seq},\"event_type\":{jsonEscape evType},\"timestamp\":{jsonEscape createdAt},\"tool_call_id\":{callIdJson},\"tool_name\":{toolNameJson},\"content\":{jsonEscape content},\"metadata\":{metaJson}{evidence}}"

/-- Render one `mission_events` item as a `/api/control/sync` WebSocket frame compatible across
    Desktop (`stream.ts`), iOS (`StoredEvent.fromStreamFrame`), and Android (`OrbLiveEventReducer`). -/
def renderSyncWsEventJson
    (missionId : String) (seq : UInt64)
    (evType rawPayload createdAt : String)
    (maxPayload? : Option Nat := none)
    (inboxPush : Bool := false)
    (incrementalDelta : Bool := false) : String := Id.run do
  let rawPayload := stampContextVersion evType (stampPresentation evType rawPayload) seq
  let wireType := if inboxPush then "inbox_answer_push" else evType
  let mut kvs : Array (String × JVal) := #[
    ("type", .str wireType),
    ("event_type", .str evType),
    ("mission_id", .str missionId),
    ("sequence", .nat seq.toNat),
    ("timestamp", .str createdAt),
    ("at", .str createdAt)
  ]
  if inboxPush then
    kvs := kvs.push ("inbox_push", .bool true)
  if let .ok (.obj pairs) := OrbBin.Json.parse rawPayload then
    let mut hasId := false
    let mut hasName := false
    let mut hasToolName := false
    let mut hasContent := false
    let mut hasMode := false
    let mut deltaStr? : Option String := none
    let pairsHasContent := pairs.any (fun (k, _) => k == "content")
    let pairsDeltaStr? := (pairs.find? (fun (k, _) => k == "delta")).bind (fun (_, v) => v.asStr?)
    let emitIncrementalDelta := evType == "text_delta" && incrementalDelta && pairsDeltaStr?.isSome
    let stripInternalDelta := evType == "text_delta" && !incrementalDelta && pairsHasContent && pairsDeltaStr?.isSome
    for (k, v) in pairs do
      -- The envelope is authoritative. Duplicate keys resolve differently
      -- across parsers even if Core itself reads the first occurrence.
      if k != "type" && k != "event_type" && k != "inbox_push" && k != "id_synthetic" &&
          k != "mission_id" && k != "sequence" && k != "timestamp" && k != "at" then
        if emitIncrementalDelta && k == "content" then
          pure ()
        else if stripInternalDelta && k == "delta" then
          pure ()
        else
          if k == "id" || k == "event_id" then hasId := true
          if k == "name" then hasName := true
          if k == "tool_name" then hasToolName := true
          if k == "content" then hasContent := true
          if k == "mode" then hasMode := true
          if k == "delta" then deltaStr? := v.asStr?
          if let some maxP := maxPayload? then
            if maxP > 0 && (evType == "tool_call" || evType == "tool_result") && (k == "args" || k == "result" || k == "content") then
              let asStr := match v with | .str s => s | other => renderCompact other
              if asStr.utf8ByteSize > maxP then
                kvs := kvs.push (k, .str (bytePrefix asStr maxP))
                kvs := kvs.push ("truncated", .bool true)
              else
                kvs := kvs.push (k, v)
            else
              kvs := kvs.push (k, v)
          else
            kvs := kvs.push (k, v)
    if !hasId then
      kvs := kvs.push ("id", .str s!"seq-{seq}")
    -- Keep legacy id strings while distinguishing a genuine "seq-N" ID.
    kvs := kvs.push ("id_synthetic", .bool (!hasId))
    if evType == "text_delta" then
      if emitIncrementalDelta then
        if !hasMode then
          kvs := kvs.push ("mode", .str "delta")
      else if !stripInternalDelta then
        if let some dChunk := deltaStr? then
          if !hasContent then
            kvs := kvs.push ("content", .str dChunk)
          if !hasMode then
            kvs := kvs.push ("mode", .str "delta")
    if hasToolName && !hasName then
      if let some (_, v) := pairs.find? (fun (k, _) => k == "tool_name") then
        kvs := kvs.push ("name", v)
    else if hasName && !hasToolName then
      if let some (_, v) := pairs.find? (fun (k, _) => k == "name") then
        kvs := kvs.push ("tool_name", v)
  else
    let mut text := rawPayload
    if let some maxP := maxPayload? then
      if maxP > 0 && (evType == "tool_call" || evType == "tool_result") && text.utf8ByteSize > maxP then
        text := bytePrefix text maxP
        kvs := kvs.push ("truncated", .bool true)
    kvs := kvs.push ("id", .str s!"seq-{seq}")
    kvs := kvs.push ("id_synthetic", .bool true)
    kvs := kvs.push ("content", .str text)
  return renderCompact (.obj kvs)

/-- Page result for `GET /api/control/missions/:id/events`. -/
structure MissionEventsPage where
  eventsJson : String
  hasMore    : Bool
  nextCursor : Option UInt64
  pageMaxSeq : Option UInt64
  maxSeq     : UInt64

/-- Default spine event types when `?view=transcript` is requested without explicit `types`. -/
def transcriptSpineEventTypes : Array String :=
  #["user_message", "assistant_message", "assistant_message_canonical", "todo", "error"]

/-- Fast O(log N) sequence metadata for a mission using the existing `(mission_id, seq)`
    and `(mission_id, sequence)` indexes. Returns `(maxSeq, useIndexedSequence)` where
    `useIndexedSequence` is true iff every row of this mission has `sequence > 0` and
    `seq` never exceeds `sequence`, allowing `queryMissionEventsPage` and
    `queryMissionSyncReplayFrames` to scan `idx_events_mission` directly without a
    full-mission table scan or `TEMP B-TREE FOR ORDER BY`. -/
private def queryMissionSeqMeta (db : SqliteDb) (missionId : String) : IO (Except String (UInt64 × Bool)) := do
  let sql :=
    "SELECT " ++
    "COALESCE((SELECT MAX(seq) FROM mission_events WHERE mission_id=?1 AND seq>0), 0), " ++
    "COALESCE((SELECT MAX(sequence) FROM mission_events WHERE mission_id=?1), 0), " ++
    "EXISTS(SELECT 1 FROM mission_events WHERE mission_id=?1 AND sequence IS NULL), " ++
    "EXISTS(SELECT 1 FROM mission_events WHERE mission_id=?1 AND sequence<=0);"
  let res ← execParamQuery db sql #[missionId]
  let .ok rs := res | return .error "mission_events_max_failed"
  let r := rs[1]?.getD #[]
  let maxSeqCol : UInt64 := ((r[0]?.bind String.toNat?).getD 0).toUInt64
  let maxSequenceCol : UInt64 := ((r[1]?.bind String.toNat?).getD 0).toUInt64
  let hasNullSeq : Nat := (r[2]?.bind String.toNat?).getD 1
  let hasZeroSeq : Nat := (r[3]?.bind String.toNat?).getD 1
  let maxSeq := if maxSeqCol ≥ maxSequenceCol then maxSeqCol else maxSequenceCol
  let useIndexedSequence := hasNullSeq == 0 && hasZeroSeq == 0 && (maxSeqCol == 0 || maxSeqCol == maxSequenceCol)
  return .ok (maxSeq, useIndexedSequence)

def openHead (st : CoreStore) (mid : String) : IO (Except String (Option (Nat × Nat))) := do
  let sql := "SELECT state_revision,max(COALESCE((SELECT max(seq) FROM mission_events WHERE mission_id=?1 AND seq>0),0)," ++
    "COALESCE((SELECT max(sequence) FROM mission_events WHERE mission_id=?1),0)) FROM missions WHERE id=?1;"
  let .ok rows ← execParamQuery st.missionsDb sql #[mid] | return .error "open_head_failed"
  let some row := rows[1]? | return .ok none
  let some revision := row[0]?.bind String.toNat? | return .error "invalid_revision"
  let some head := row[1]?.bind String.toNat? | return .error "invalid_head"
  return .ok (some (revision, head))

def openContext (st : CoreStore) (mid : String) (throughSeq : UInt64) : IO (Except String JVal) := do
  let sql := s!"SELECT seq,payload FROM mission_events WHERE mission_id=?1 AND {contextFilterSql} " ++
    s!"AND seq<=CAST(?2 AS INTEGER) ORDER BY {contextOrderSql} LIMIT 1;"
  let .ok rows ← execParamQuery st.missionsDb sql #[mid, toString throughSeq] | return .error "context_failed"
  let row := rows[1]?.getD #[]
  let reading := (OrbBin.Json.parse (row[1]?.getD "{}")).toOption.getD .null
  return .ok (.obj #[("epoch", .nat ((reading.fieldNat? "epoch").getD 0)),
    ("revision", .nat ((reading.fieldNat? "revision").getD ((row[0]?.bind String.toNat?).getD 0))),
    ("used_tokens", .nat ((reading.fieldNat? "used_tokens").getD 0)),
    ("limit_tokens", .nat ((reading.fieldNat? "limit_tokens").getD 0))])

def activeBtw (st : CoreStore) (mid : String) (viewer? : Option String) : IO (Except String JVal) := do
  let sql := "WITH child AS (SELECT id,status,updated_at,opened_at FROM missions WHERE btw_parent=?1 AND " ++
    "owner_user_id=(SELECT owner_user_id FROM missions WHERE id=?1 AND (?2='1' OR owner_user_id=?3)) " ++
    "AND status NOT IN ('acknowledged','archived','deleted') ORDER BY updated_at DESC,id DESC LIMIT 1) " ++
    "SELECT id,status,updated_at,COALESCE((SELECT count(*) FROM mission_events WHERE mission_id=child.id " ++
    "AND event_type IN ('assistant_message','assistant_message_canonical') AND COALESCE(NULLIF(created_at,''),timestamp,'')>COALESCE(child.opened_at,'')),0)," ++
    "(SELECT substr(COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.content') END,content,''),1,256) " ++
    "FROM mission_events WHERE mission_id=child.id AND event_type IN ('assistant_message','assistant_message_canonical') " ++
    "ORDER BY sequence DESC LIMIT 1) FROM child;"
  let .ok rows ← execParamQuery st.missionsDb sql #[mid, if viewer?.isNone then "1" else "0", viewer?.getD ""]
    | return .error "btw_lookup_failed"
  let some row := rows[1]? | return .ok .null
  let child := row[0]?.getD ""
  let .ok (head, _) ← queryMissionSeqMeta st.missionsDb child | return .error "btw_head_failed"
  return .ok (.obj #[("mission_id", .str child), ("status", .str (row[1]?.getD "")),
    ("max_seq", .nat head.toNat), ("updated_at", .str (row[2]?.getD "")),
    ("unread_count", .nat ((row[3]?.bind String.toNat?).getD 0)), ("preview", .str (row[4]?.getD ""))])

def queryTailTurnsMinSeq? (st : CoreStore) (missionId : String) (nTurns : Nat)
    (maxTailBytes : Nat := 131072) : IO (Option UInt64) := do
  let clamped := max 1 (min 20 nTurns)
  let sources := automaticSources ++ #["child_mission", "child_mission_terminal", "child_settled",
    "wakeup", "scheduler", "automatic_reminder"]
  let field := fun (name : String) =>
    s!"COALESCE(CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload,'$.metadata.{name}'),json_extract(payload,'$.{name}')) END,CASE WHEN json_valid(metadata) THEN json_extract(metadata,'$.{name}') END,NULL)"
  let .ok (_, indexed) ← queryMissionSeqMeta st.missionsDb missionId | return none
  let eff := if indexed then "sequence" else "(CASE WHEN seq > 0 THEN seq ELSE COALESCE(sequence,0) END)"
  let sql :=
    s!"SELECT {eff} AS eff_seq " ++
    "FROM mission_events " ++
    "WHERE mission_id=?1 AND event_type='user_message' " ++
    s!"AND COALESCE({field "queued"},0) NOT IN (1,'true') AND COALESCE(" ++
    s!"CASE WHEN {field "presentation"} IN ('user','automatic_reminder','child_settled','background_wake') THEN {field "presentation"} END," ++
    s!"CASE WHEN {field "source"} IN ('{String.intercalate "','" sources.toList}') OR {field "backgroundWake"} IS NOT NULL OR {field "resumePrompt"}=1 THEN 'automatic' ELSE 'user' END)='user' " ++
    "ORDER BY eff_seq DESC, id DESC LIMIT CAST(?2 AS INTEGER);"
  let .ok rows ← execParamQuery st.missionsDb sql #[missionId, s!"{clamped + 1}"] | return none
  let human := ((rows[clamped]?.bind (·[0]?)).bind String.toNat?).getD 0
  let sizes := s!"SELECT {eff} AS pos, CASE WHEN event_type IN ('tool_call','tool_result','thinking') THEN 0 ELSE " ++
    "length(CAST(COALESCE(NULLIF(NULLIF(payload,'{}'),''),content,'') AS BLOB)) END FROM mission_events " ++
    s!"WHERE mission_id=?1 AND {eff}>=CAST(?2 AS INTEGER) AND NOT (event_type='text_delta' AND {eff}<" ++
    "COALESCE((SELECT MAX(seq) FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message' AND seq>0),0)) " ++
    "ORDER BY pos DESC,id DESC LIMIT 501;"
  let mut total := 0
  if let .ok lengths ← execParamQuery st.missionsDb sizes #[missionId, toString human] then
    for index in [1:lengths.size] do
      let row := lengths[index]!
      total := total + ((row[1]?.bind String.toNat?).getD 0)
      if total > maxTailBytes then
        let pos := (row[0]?.bind String.toNat?).getD 0
        return some (if index == 1 then pos else pos + 1).toUInt64
  return if human > 0 then some human.toUInt64 else none

/-- Query a cursor-paginated slice of `mission_events` matching `X-Orb-Events-Protocol: 1` semantics
    across both native `seq`/`payload` rows and legacy `sequence`/`content` rows.
    Pushes `typesFilter` / `view=transcript` into SQL `WHERE` *before* `LIMIT` and projects oversized
    `tool_call`/`tool_result` payloads via SQLite `SUBSTR` when `maxPayload?` is set.
    `activityTail` (the newest page of `/open`) lets only events other than thoughts count towards
    `limit`, joins stored thought pieces, and shortens older thoughts past half the byte budget. -/
def queryMissionEventsPage
    (st : CoreStore) (missionId : String)
    (sinceSeq? beforeSeq? : Option UInt64)
    (limit : Nat := 200)
    (typesFilter : Array String := #[])
    (maxPayload? : Option Nat := none)
    (view? : Option String := none)
    (minSeq? : Option UInt64 := none) (byteBudget? : Option Nat := none)
    (rawTail : Bool := false) (activityTail : Bool := false) : IO (Except String MissionEventsPage) := do
  let clampedLim := max 1 (min 500 limit)
  let fetchLim := clampedLim + 1
  let (maxSeq, useIndexedSequence) ←
    match ← queryMissionSeqMeta st.missionsDb missionId with
    | .ok pair => pure pair
    | .error e => return .error e
  if let some s := sinceSeq? then
    if s ≥ maxSeq then
      return .ok {
        eventsJson := "[]"
        hasMore := false
        nextCursor := none
        pageMaxSeq := none
        maxSeq := maxSeq
      }
  let effSeqExpr :=
    if useIndexedSequence then "sequence"
    else "(CASE WHEN COALESCE(seq,0)>0 THEN seq ELSE COALESCE(sequence,0) END)"
  let effTypes :=
    if !typesFilter.isEmpty then typesFilter
    else if view? == some "transcript" then transcriptSpineEventTypes
    else #[]
  let mut params : Array String := #[missionId]
  let payloadExpr ← do
    match maxPayload? with
    | some maxP =>
      if maxP > 0 then
        let cut := maxP + 1024
        params := params.push s!"{cut}"
        let pCut := params.size
        params := params.push s!"{maxP}"
        let pMax := params.size
        pure (
          s!"CASE WHEN event_type IN ('tool_call','tool_result') AND LENGTH(COALESCE(payload,'')) > CAST(?{pCut} AS INTEGER) AND json_valid(payload) THEN " ++
          "json_object('id',COALESCE(json_extract(payload,'$.id'),json_extract(payload,'$.event_id'))," ++
          "'tool_call_id',COALESCE(json_extract(payload,'$.tool_call_id'),json_extract(payload,'$.call_id'))," ++
          "'tool_name',COALESCE(json_extract(payload,'$.tool_name'),json_extract(payload,'$.name'))," ++
          "'success',json_extract(payload,'$.success')," ++
          s!"'content',SUBSTR(COALESCE(json_extract(payload,'$.result'),json_extract(payload,'$.args'),json_extract(payload,'$.content'),''),1,CAST(?{pMax} AS INTEGER))," ++
          "'metadata',json_object('truncated',json('true'))) " ++
          s!"WHEN event_type IN ('tool_call','tool_result') AND LENGTH(COALESCE(payload,'')) > CAST(?{pCut} AS INTEGER) THEN SUBSTR(payload,1,CAST(?{pMax} AS INTEGER)) ELSE COALESCE(payload,'') END"
        )
      else pure "COALESCE(payload,'')"
    | none => pure "COALESCE(payload,'')"
  let contentExpr ← do
    match maxPayload? with
    | some maxP =>
      if maxP > 0 then
        params := params.push s!"{maxP + 1024}"
        let pCCut := params.size
        params := params.push s!"{maxP + 1}"
        let pCMax := params.size
        pure s!"CASE WHEN event_type IN ('tool_call','tool_result') AND LENGTH(COALESCE(content,'')) > CAST(?{pCCut} AS INTEGER) THEN SUBSTR(COALESCE(content,''),1,CAST(?{pCMax} AS INTEGER)) ELSE COALESCE(content,'') END"
      else pure "COALESCE(content,'')"
    | none => pure "COALESCE(content,'')"
  let resolvedHungNodeFilter :=
    "NOT (event_type='error' AND COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.reason') END,'')='hung_node' " ++
    "AND NOT EXISTS (SELECT 1 FROM node_api_hangs h WHERE h.node_id=COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.node_id') END,'') AND h.strikes>=2))"
  -- Omit `text_delta` events already superseded by a later `assistant_message` (e.g. hundreds of
  -- cumulative `agy` deltas on settled turns), while keeping live in-flight `text_delta` events
  -- after the latest `assistant_message` and respecting explicit `types=text_delta` requests.
  let settledTextDeltaFilter :=
    if rawTail || (!effTypes.isEmpty && effTypes.contains "text_delta") then ""
    else
      s!" AND NOT (event_type='text_delta' AND {effSeqExpr} < COALESCE((SELECT MAX(seq) FROM mission_events WHERE mission_id=?1 AND event_type='assistant_message' AND seq>0), 0))"
  let mut whereSql := if rawTail then "WHERE mission_id=?1" else s!"WHERE mission_id=?1 AND {resolvedHungNodeFilter}{settledTextDeltaFilter}"
  let forwardOrder ← do
    match sinceSeq?, beforeSeq? with
    | some s, _ =>
      params := params.push s!"{s}"
      whereSql := whereSql ++ s!" AND {effSeqExpr}>CAST(?{params.size} AS INTEGER)"
      if let some upper := beforeSeq? then
        params := params.push s!"{upper}"
        whereSql := whereSql ++ s!" AND {effSeqExpr}<CAST(?{params.size} AS INTEGER)"
      pure (!rawTail)
    | none, some b =>
      params := params.push s!"{b}"
      whereSql := whereSql ++ s!" AND {effSeqExpr}<CAST(?{params.size} AS INTEGER)"
      pure false
    | none, none =>
      if let some minS := minSeq? then
        params := params.push s!"{minS}"
        whereSql := whereSql ++ s!" AND {effSeqExpr}>=CAST(?{params.size} AS INTEGER)"
      pure false
  if !effTypes.isEmpty then
    let mut tPhs : Array String := Array.mkEmpty effTypes.size
    for t in effTypes do
      params := params.push t
      tPhs := tPhs.push s!"?{params.size}"
    whereSql := whereSql ++ s!" AND event_type IN ({String.intercalate "," tPhs.toList})"
  let activityTail := activityTail && !forwardOrder
  if activityTail then
    -- The page starts at the `limit`-th newest event that is not a thought.
    let floorSql := s!"SELECT {effSeqExpr} AS eff_seq FROM mission_events {whereSql} AND event_type<>'thinking' " ++
      s!"ORDER BY eff_seq DESC, id DESC LIMIT 1 OFFSET CAST(?{params.size + 1} AS INTEGER);"
    let .ok floorRows ← execParamQuery st.missionsDb floorSql (params.push s!"{clampedLim}")
      | return .error "mission_events_floor_failed"
    if let some floor := floorRows[1]?.bind (·[0]?) then
      params := params.push floor
      whereSql := whereSql ++ s!" AND {effSeqExpr}>=CAST(?{params.size} AS INTEGER)"
  let scanCap := 5000
  let scanLim := if activityTail then scanCap + 1 else fetchLim
  let pieces ← storesThoughtPieces st missionId
  params := params.push s!"{scanLim}"
  let orderDir := if forwardOrder then "ASC" else "DESC"
  let coldTail := sinceSeq?.isNone && beforeSeq?.isNone && effTypes.isEmpty
  let (payloadCol, contentCol, overBudget) := match byteBudget? with
    | none => (payloadExpr, contentExpr, "0")
    | some cap =>
      let protectNewest := if coldTail then s!"{effSeqExpr}<>{maxSeq} AND " else ""
      let bounded := if activityTail then "'tool_call','tool_result','thinking'" else "'tool_call','tool_result'"
      let oversized := protectNewest ++ s!"event_type NOT IN ({bounded}) AND (length(CAST(payload AS BLOB))>{cap} OR length(CAST(content AS BLOB))>{cap})"
      (s!"CASE WHEN {oversized} THEN '' ELSE {payloadExpr} END",
       s!"CASE WHEN {oversized} THEN '' ELSE {contentExpr} END", oversized)
  let cols :=
    s!"id,{effSeqExpr} AS eff_seq,event_type,{payloadCol},COALESCE(NULLIF(created_at,''),timestamp,'')," ++
    s!"COALESCE(event_id,''),COALESCE(tool_call_id,''),COALESCE(tool_name,''),{contentCol},COALESCE(content_file,''),COALESCE(metadata,''),{overBudget}"
  let orderCol := if useIndexedSequence then "sequence" else "eff_seq"
  let sql := s!"SELECT {cols} FROM mission_events {whereSql} ORDER BY {orderCol} {orderDir}, id {orderDir} LIMIT CAST(?{params.size} AS INTEGER);"
  let rowsRes ← execParamQuery st.missionsDb sql params
  let .ok rs := rowsRes | return .error "mission_events_query_failed"
  let mut rawItems : Array (UInt64 × String) := #[]
  let mut used := 2
  -- `rs[0]` is the header.
  let lastRow := if activityTail then min rs.size (scanCap + 1) else rs.size
  let mut overflow : Bool := rs.size > lastRow
  let mut counted := 0
  let mut thoughtBytes := 0
  let thoughtCap := (byteBudget?.getD 131072) / 2
  let mut i := 1
  while i < lastRow do
    let r := rs[i]!
    let et := (r[2]?).getD ""
    let thought := activityTail && et == "thinking"
    if (!thought && counted == clampedLim) || r[11]? == some "1" then
      overflow := true
      break
    let rid := (((r[0]?).bind String.toNat?).getD 0).toUInt64
    let seq := (((r[1]?).bind String.toNat?).getD 0).toUInt64
    let hydrate : Array String → IO String := fun row => do
      let raw ← hydrateMissionEventPayload st.rootDir
        ((row[3]?).getD "") ((row[5]?).getD "") ((row[6]?).getD "") ((row[7]?).getD "")
        ((row[8]?).getD "") ((row[9]?).getD "") ((row[10]?).getD "")
      return stampThoughtPiece pieces et raw
    let mut pl ← hydrate r
    i := i + 1
    if thought then
      let parsed := (OrbBin.Json.parse pl).toOption.getD .null
      let mut text := (parsed.fieldStr? "content").getD ""
      let mut fields := match parsed with | .obj pairs => pairs | _ => #[]
      let mut from_ := seq
      if parsed.fieldBool? "fragment" == some true then
        -- Rows are newest first: join the pieces right before this one.
        let mut parts := #[text]
        while i < lastRow && (rs[i]![2]?) == some "thinking" do
          let piece := (OrbBin.Json.parse (← hydrate rs[i]!)).toOption.getD .null
          if piece.fieldBool? "fragment" != some true then break
          parts := parts.push ((piece.fieldStr? "content").getD "")
          from_ := ((((rs[i]![1]?).bind String.toNat?)).getD 0).toUInt64
          i := i + 1
        text := String.join parts.reverse.toList
        fields := fields.push ("from_sequence", .nat from_.toNat)
      if thoughtBytes + text.utf8ByteSize > thoughtCap && text.utf8ByteSize > 256 then
        text := bytePrefix text (max 256 (thoughtCap - thoughtBytes))
        fields := fields.push ("truncated", .bool true)
      thoughtBytes := thoughtBytes + text.utf8ByteSize
      pl := renderCompact (.obj ((fields.filter (·.1 != "content")).push ("content", .str text)))
    let ts := (r[4]?).getD ""
    let item := renderStoredMissionEventJson rid missionId seq et pl ts maxPayload?
    used := used + item.utf8ByteSize + (if rawItems.isEmpty then 0 else 1)
    if byteBudget?.any (used > ·) && !(coldTail && rawItems.isEmpty) then
      overflow := true
      break
    unless thought do counted := counted + 1
    rawItems := rawItems.push (seq, item)
  let hasMoreFromLimit := overflow
  let ordered := if forwardOrder then rawItems else rawItems.reverse
  let hasOlderBeforeMin : Bool ←
    if !hasMoreFromLimit && sinceSeq?.isNone && beforeSeq?.isNone then
      match minSeq? with
      | some minS =>
        match ← execParamQuery st.missionsDb
            s!"SELECT 1 FROM mission_events WHERE mission_id=?1 AND {resolvedHungNodeFilter}{settledTextDeltaFilter} AND {effSeqExpr}<CAST(?2 AS INTEGER) LIMIT 1;"
            #[missionId, s!"{minS}"] with
        | .ok olderRows => pure (decide (olderRows.size > 1))
        | .error _ => pure false
      | none => pure false
    else
      pure false
  let hasMore := hasMoreFromLimit || hasOlderBeforeMin
  let jsonItems := ordered.map Prod.snd
  let eventsJson := "[" ++ String.intercalate "," jsonItems.toList ++ "]"
  if ordered.isEmpty then
    return .ok {
      eventsJson := eventsJson
      hasMore := hasMore
      nextCursor := if hasMore then some (beforeSeq?.getD (maxSeq + 1)) else none
      pageMaxSeq := none
      maxSeq := maxSeq
    }
  else
    let firstSeq := ordered[0]!.1
    let lastSeq := ordered[ordered.size - 1]!.1
    let nextCur := if forwardOrder then lastSeq else firstSeq
    return .ok {
      eventsJson := eventsJson
      hasMore := hasMore
      nextCursor := some nextCur
      pageMaxSeq := some lastSeq
      maxSeq := maxSeq
    }

def gapSpine (st : CoreStore) (mid : String) (sinceSeq upper : UInt64) : IO (Except String (String × Option UInt64)) := do
  let mut cursor := sinceSeq
  let mut chunks := #[]
  let mut continuation := none
  for _ in [:4] do
    match ← queryMissionEventsPage st mid (some cursor) (some upper) 500 #[] none (some "transcript") with
    | .error err => return .error err
    | .ok page =>
      if page.eventsJson != "[]" then chunks := chunks.push ((page.eventsJson.drop 1).dropEnd 1).toString
      if !page.hasMore then
        continuation := none
        break
      let some next := page.nextCursor | return .error "missing_gap_cursor"
      if next ≤ cursor then return .error "stalled_gap_cursor"
      cursor := next
      continuation := some next
  return .ok ("[" ++ String.intercalate "," chunks.toList ++ "]", continuation)

/-- Replay `mission_events` rows strictly after `sinceSeq` (`seq > sinceSeq`) as `/api/control/sync`
    WebSocket frames (`(frames, cursorSeq, lagged)` where `lagged == true` if `> maxReplay` events were missed). -/
def queryMissionSyncReplayFrames
    (st : CoreStore) (missionId : String)
    (sinceSeq? : Option UInt64)
    (maxPayload? : Option Nat := some 4096)
    (maxReplay : Nat := 500) : IO (Except String (Array String × UInt64 × Bool)) := do
  let (maxSeq, useIndexedSequence) ←
    match ← queryMissionSeqMeta st.missionsDb missionId with
    | .ok pair => pure pair
    | .error e => return .error e
  let effSeqExpr :=
    if useIndexedSequence then "sequence"
    else "(CASE WHEN COALESCE(seq,0)>0 THEN seq ELSE COALESCE(sequence,0) END)"
  let orderCol := if useIndexedSequence then "sequence" else "eff_seq"
  match sinceSeq? with
  | none => return .ok (#[], maxSeq, false)
  | some s =>
    if s ≥ maxSeq then
      return .ok (#[], maxSeq, false)
    let fetchLim := maxReplay + 1
    let res ← execParamQuery st.missionsDb
      (s!"SELECT {effSeqExpr} AS eff_seq,event_type,COALESCE(payload,''),COALESCE(NULLIF(created_at,''),timestamp,'')," ++
       "COALESCE(event_id,''),COALESCE(tool_call_id,''),COALESCE(tool_name,''),COALESCE(content,''),COALESCE(content_file,''),COALESCE(metadata,'') " ++
       "FROM mission_events WHERE mission_id=?1 AND NOT (event_type='error' AND COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.reason') END,'')='hung_node' AND NOT EXISTS (SELECT 1 FROM node_api_hangs h WHERE h.node_id=COALESCE(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.node_id') END,'') AND h.strikes>=2)) " ++
       s!"AND {effSeqExpr}>CAST(?2 AS INTEGER) ORDER BY {orderCol} ASC, id ASC LIMIT CAST(?3 AS INTEGER);")
      #[missionId, s!"{s}", s!"{fetchLim}"]
    let .ok rs := res | return .error "mission_events_replay_failed"
    let cnt := if rs.size > 0 then rs.size - 1 else 0
    if cnt > maxReplay then
      return .ok (#[], maxSeq, true)
    let pieces ← storesThoughtPieces st missionId
    let mut frames : Array String := Array.mkEmpty cnt
    let mut lastSeq := s
    for i in [1:rs.size] do
      let r := rs[i]!
      let seq := (((r[0]?).bind String.toNat?).getD 0).toUInt64
      let et := (r[1]?).getD ""
      let pl ← hydrateMissionEventPayload st.rootDir
        ((r[2]?).getD "") ((r[4]?).getD "") ((r[5]?).getD "") ((r[6]?).getD "")
        ((r[7]?).getD "") ((r[8]?).getD "") ((r[9]?).getD "")
      let ts := (r[3]?).getD ""
      lastSeq := seq
      frames := frames.push (renderSyncWsEventJson missionId seq et (stampThoughtPiece pieces et pl) ts maxPayload? false)
    return .ok (frames, max maxSeq lastSeq, false)

/-- Fetch full untruncated `tool_call` + `tool_result` event rows for `GET /api/control/missions/:id/tool-calls/:callId`. -/
def queryMissionToolCallEventsJson (st : CoreStore) (missionId callId : String) : IO (Except String String) := do
  let needle := s!"%{callId}%"
  let effSeqExpr := "(CASE WHEN COALESCE(seq,0)>0 THEN seq ELSE COALESCE(sequence,0) END)"
  let res ← execParamQuery st.missionsDb
    (s!"SELECT id,{effSeqExpr} AS eff_seq,event_type,COALESCE(payload,''),COALESCE(NULLIF(created_at,''),timestamp,'')," ++
     "COALESCE(event_id,''),COALESCE(tool_call_id,''),COALESCE(tool_name,''),COALESCE(content,''),COALESCE(content_file,''),COALESCE(metadata,'') " ++
     "FROM mission_events WHERE mission_id=?1 AND event_type IN ('tool_call','tool_result') AND (payload LIKE ?2 OR COALESCE(tool_call_id,'')=?3) ORDER BY eff_seq ASC, id ASC;")
    #[missionId, needle, callId]
  let .ok rs := res | return .error "tool_call_events_query_failed"
  let mut out : Array String := #[]
  for i in [1:rs.size] do
    let r := rs[i]!
    let rid := (((r[0]?).bind String.toNat?).getD 0).toUInt64
    let seq := (((r[1]?).bind String.toNat?).getD 0).toUInt64
    let et := (r[2]?).getD ""
    let ts := (r[4]?).getD ""
    let legacyCid := (r[6]?).getD ""
    let pl ← hydrateMissionEventPayload st.rootDir
      ((r[3]?).getD "") ((r[5]?).getD "") legacyCid ((r[7]?).getD "")
      ((r[8]?).getD "") ((r[9]?).getD "") ((r[10]?).getD "")
    let matched :=
      if legacyCid == callId then true
      else match OrbBin.Json.parse pl with
        | .ok jv => ((jv.fieldStr? "tool_call_id").orElse (fun _ => jv.fieldStr? "call_id") |>.getD "") == callId
        | .error _ => false
    if matched then
      out := out.push (renderStoredMissionEventJson rid missionId seq et pl ts none)
  return .ok ("[" ++ String.intercalate "," out.toList ++ "]")

/-! ## `#1545` Revisioned Mission Moves, Fork-Leader Closure & Folder Cascades -/

/-- Wire item emitted in `POST /api/control/missions/move` (`moved`) and `mission_placement_changed` (`moves`). -/
structure MissionPlacementItem where
  missionId         : String
  project?          : Option String
  folder            : String
  placementRevision : UInt64
  deriving Repr, DecidableEq, Inhabited

def renderMissionPlacementItemJson (it : MissionPlacementItem) : String :=
  let projJson := match it.project? with | some p => if p.isEmpty then "null" else jsonEscape p | none => "null"
  s!"\{\"mission_id\":{jsonEscape it.missionId},\"project\":{projJson},\"folder\":{jsonEscape it.folder},\"placement_revision\":{it.placementRevision}}"

def renderMissionPlacementChangedEventJson
    (moves : Array MissionPlacementItem)
    (clientOpId? : Option UInt32 := none)
    (clientId? : Option String := none) : String := Id.run do
  let movesJson := "[" ++ String.intercalate "," (moves.map renderMissionPlacementItemJson).toList ++ "]"
  let mut kvs : Array String := #[
    "\"type\":\"mission_placement_changed\"",
    s!"\"moves\":{movesJson}"
  ]
  if let some opId := clientOpId? then
    kvs := kvs.push s!"\"client_op_id\":{opId}"
  if let some cid := clientId? then
    let clean := cid.trimAscii.toString
    if !clean.isEmpty && clean.length ≤ 128 then
      kvs := kvs.push s!"\"client_id\":{jsonEscape clean}"
  return "{" ++ String.intercalate "," kvs.toList ++ "}"

structure CheckedPlacementUpdate where
  missionId       : String
  expectedProject : String
  nextProject     : String
  nextFolder      : String
  deriving Repr, DecidableEq, Inhabited

structure ExpandedMoveMember where
  missionId      : String
  currentProject : String
  targetFolder   : String
  ownerUserId    : String
  deriving Repr, DecidableEq, Inhabited

private structure MoveCandidateRow where
  id             : String
  title          : String
  status         : String
  project        : String
  folder         : String
  parentId       : String
  createdAt      : String
  updatedAt      : String
  supersededById : String
  ownerUserId    : String
  tags           : Array String
  deriving Repr, Inhabited

private def forkSourceIdOfRow (m : MoveCandidateRow) : Option String := Id.run do
  for t in m.tags do
    if t.startsWith "fork-of:" then
      let s := (t.drop 8).trimAscii.toString
      if !s.isEmpty then return some s
  if !m.parentId.isEmpty && m.title.toLower.endsWith " · fork" then
    return some m.parentId
  return none

private def isForkOfParentRow (m : MoveCandidateRow) (parentId : String) : Bool :=
  !parentId.isEmpty && (
    m.tags.contains s!"fork-of:{parentId}" ||
    (m.parentId == parentId && m.title.toLower.endsWith " · fork"))

private def isBtwSideRow (m : MoveCandidateRow) : Bool :=
  m.tags.any (fun t => t.startsWith "btw-parent:" || t == "btw-subagent")

private def isNestedChildRow (m : MoveCandidateRow) : Bool :=
  let hasNonForkParent := !m.parentId.isEmpty && !isForkOfParentRow m m.parentId
  hasNonForkParent || isBtwSideRow m

private def isRetiredForkRow (m : MoveCandidateRow) : Bool :=
  m.status == "acknowledged" || !m.supersededById.isEmpty ||
  m.tags.any (fun t => t == "superseded" || t.startsWith "superseded-by:")

private def isWorkingForkRow (m : MoveCandidateRow) : Bool :=
  m.status == "active" || m.status == "pending" || m.status == "waiting_background"

/-- Parse ISO-8601 UTC timestamp to milliseconds (`epochSec * 1000 + millis`, or `0` on unparsable). -/
def parseIso8601Millis (s : String) : UInt64 :=
  match parseIso8601EpochU64? s with
  | none => 0
  | some sec =>
    let fracMs : UInt64 := Id.run do
      let parts := s.splitOn "."
      if parts.length < 2 then return 0
      let rhs := parts[1]!
      let digits := (rhs.takeWhile Char.isDigit).toString
      if digits.isEmpty then return 0
      let d3 := ((digits ++ "000").take 3).toString
      return (d3.toNat?.getD 0).toUInt64
    sec * 1000 + fracMs

private def loadAllMoveCandidateRows (st : CoreStore) : IO (Except String (Array MoveCandidateRow)) := do
  let q ← execParamQuery st.missionsDb
    ("SELECT id,COALESCE(title,''),status,COALESCE(project,''),COALESCE(folder,'')," ++
     "COALESCE(parent_mission_id,''),COALESCE(NULLIF(created_at,''),updated_at),updated_at," ++
     "COALESCE(superseded_by_mission_id,''),COALESCE(owner_user_id,''),COALESCE(tags,'[]') FROM missions;") #[]
  match q with
  | .error e => return .error e
  | .ok rs =>
    if rs.size ≤ 1 then return .ok #[]
    let mut out : Array MoveCandidateRow := Array.mkEmpty (rs.size - 1)
    for i in [1:rs.size] do
      let r := rs[i]!
      out := out.push {
        id             := (r[0]?).getD ""
        title          := (r[1]?).getD ""
        status         := (r[2]?).getD ""
        project        := (r[3]?).getD ""
        folder         := (r[4]?).getD ""
        parentId       := (r[5]?).getD ""
        createdAt      := (r[6]?).getD ""
        updatedAt      := (r[7]?).getD ""
        supersededById := (r[8]?).getD ""
        ownerUserId    := (r[9]?).getD ""
        tags           := parseStringJsonArray ((r[10]?).getD "[]")
      }
    return .ok out

private def sameMoveOwner (a b : String) : Bool :=
  a == b

private def expandColocatedForkGroupIfLeader
    (allRows : Array MoveCandidateRow)
    (findById : String → Option MoveCandidateRow)
    (selected : MoveCandidateRow) : Array MoveCandidateRow := Id.run do
  let targetProj := selected.project
  let targetOwner := selected.ownerUserId
  let mut root := selected
  let mut climbSeen : Array String := #[selected.id]
  let mut climbing := true
  while climbing do
    match forkSourceIdOfRow root with
    | none => climbing := false
    | some srcId =>
      if climbSeen.contains srcId then
        climbing := false
      else
        climbSeen := climbSeen.push srcId
        match findById srcId with
        | none => climbing := false
        | some src =>
          if src.project != targetProj || !sameMoveOwner src.ownerUserId targetOwner || !sameMoveOwner src.ownerUserId root.ownerUserId then
            climbing := false
          else
            root := src
  let mut group : Array MoveCandidateRow := #[root]
  let mut bfsSeen : Array String := #[root.id]
  let mut qIdx : Nat := 0
  while qIdx < group.size do
    let cur := group[qIdx]!
    qIdx := qIdx + 1
    for cand in allRows do
      if cand.project == targetProj &&
         sameMoveOwner cand.ownerUserId targetOwner &&
         sameMoveOwner cand.ownerUserId root.ownerUserId &&
         sameMoveOwner cand.ownerUserId cur.ownerUserId &&
         !bfsSeen.contains cand.id &&
         isForkOfParentRow cand cur.id then
        bfsSeen := bfsSeen.push cand.id
        group := group.push cand
  if group.size < 2 then
    return #[selected]
  let sortedGroup := group.qsort (fun a b => a.id < b.id)
  let inGroup (id : String) : Bool := sortedGroup.any (fun x => x.id == id)
  let ancestorsOf (m : MoveCandidateRow) : Array String := Id.run do
    let mut seen : Array String := #[m.id]
    let mut ancs : Array String := #[]
    let mut cur := m
    let mut keepGoing := true
    while keepGoing do
      match forkSourceIdOfRow cur with
      | none => keepGoing := false
      | some sid =>
        if !inGroup sid || seen.contains sid then
          keepGoing := false
        else
          seen := seen.push sid
          match findById sid with
          | none => keepGoing := false
          | some anc =>
            ancs := ancs.push anc.id
            cur := anc
    return ancs
  let mut effAct : Array (String × UInt64) := sortedGroup.map (fun m =>
    let u := parseIso8601Millis m.updatedAt
    let c := parseIso8601Millis m.createdAt
    (m.id, if u ≥ c then u else c))
  for m in sortedGroup do
    let created := parseIso8601Millis m.createdAt
    if created > 0 then
      let ancs := ancestorsOf m
      effAct := effAct.map (fun (aid, act) =>
        if ancs.contains aid && act ≤ created + 15000 then
          (aid, if act ≤ created then act else created)
        else
          (aid, act))
  let getEffAct (id : String) : UInt64 :=
    match effAct.find? (fun (k, _) => k == id) with
    | some (_, v) => v
    | none => 0
  let rankBetter (a b : MoveCandidateRow) : Bool :=
    let ar0 : Nat := if isRetiredForkRow a then 0 else 1
    let br0 : Nat := if isRetiredForkRow b then 0 else 1
    if ar0 != br0 then br0 < ar0
    else
      let aw : Nat := if isWorkingForkRow a then 1 else 0
      let bw : Nat := if isWorkingForkRow b then 1 else 0
      if aw != bw then bw < aw
      else
        let aa : Nat := (getEffAct a.id).toNat
        let ba : Nat := (getEffAct b.id).toNat
        if aa != ba then ba < aa
        else (ancestorsOf b).size < (ancestorsOf a).size
  let mut leader := sortedGroup[0]!
  for i in [1:sortedGroup.size] do
    let cand := sortedGroup[i]!
    if rankBetter cand leader then
      leader := cand
  if leader.id == selected.id then sortedGroup else #[selected]

/-- Compute the `#1545` move family closure (`fork-of:` leader co-located versions + launched subagent
    descendants + `/btw` side sessions + `descendant_ids` callback children), assigning `targetFolder`
    to top-level roots/forks and `""` to nested children and `/btw` sessions. -/
def planExpandedMoveFamily
    (st : CoreStore)
    (selectedIds descendantIds : Array String)
    (targetFolder : String)
    (callerUserId? : Option String := none) : IO (Except (Nat × String) (Array ExpandedMoveMember)) := do
  if selectedIds.isEmpty then
    return .error (400, "mission_ids must not be empty")
  let normFolder ←
    match normalizeMissionFolderStrict targetFolder with
    | .ok f => pure f
    | .error e => return .error (400, e)
  let allRows ←
    match ← loadAllMoveCandidateRows st with
    | .ok rs => pure rs
    | .error e => return .error (500, e)
  let findById (mid : String) : Option MoveCandidateRow :=
    allRows.find? (fun r => r.id == mid)
  let mut rootIds : Array String := #[]
  for rawMid in selectedIds do
    let mid := rawMid.trimAscii.toString
    let some sel := findById mid
      | return .error (404, s!"Mission {mid} not found")
    if let some uid := callerUserId? then
      if !sel.ownerUserId.isEmpty && sel.ownerUserId != uid then
        return .error (403, s!"Only the mission owner may move mission {mid}")
    let expanded := expandColocatedForkGroupIfLeader allRows findById sel
    for member in expanded do
      if !rootIds.contains member.id then
        rootIds := rootIds.push member.id
  let primaryOwner :=
    (rootIds.findSome? (fun id => (findById id).map (·.ownerUserId) |>.filter (!·.isEmpty))).getD ""
  let ownerAllowed (candOwner inheritedOwner : String) : Bool :=
    sameMoveOwner candOwner inheritedOwner &&
    sameMoveOwner candOwner primaryOwner &&
    match callerUserId? with
    | some uid => candOwner == uid || (candOwner.isEmpty && primaryOwner.isEmpty)
    | none => true
  let explicitDescendantAllowed (candOwner : String) : Bool :=
    ownerAllowed candOwner primaryOwner &&
    (!candOwner.isEmpty || (callerUserId?.isNone && primaryOwner.isEmpty))
  -- BFS/DFS over launched non-fork `parent_mission_id` children, `btw-parent:<cur>`, and explicit `descendantIds`
  let mut visited : Array String := rootIds
  let mut stack : Array (String × String) := rootIds.map (fun rid =>
    let rOwner := (findById rid).map (·.ownerUserId) |>.getD ""
    (rid, if !rOwner.isEmpty then rOwner else primaryOwner))
  let mut launchedIds : Array String := #[]
  while !stack.isEmpty do
    let (cur, inhOwner) := stack.back!
    stack := stack.pop
    let curOwner := (findById cur).map (·.ownerUserId) |>.getD ""
    let effOwner := if !inhOwner.isEmpty then inhOwner else curOwner
    for cand in allRows do
      if !visited.contains cand.id && ownerAllowed cand.ownerUserId effOwner then
        let isLaunchedChild := cand.parentId == cur
        let isBtwChild := cand.tags.contains s!"btw-parent:{cur}"
        if isLaunchedChild || isBtwChild then
          visited := visited.push cand.id
          launchedIds := launchedIds.push cand.id
          let nextOwner := if !cand.ownerUserId.isEmpty then cand.ownerUserId else effOwner
          stack := stack.push (cand.id, nextOwner)
  for rawDid in descendantIds do
    let did := rawDid.trimAscii.toString
    if !did.isEmpty && !visited.contains did then
      if let some dRow := findById did then
        if explicitDescendantAllowed dRow.ownerUserId then
          visited := visited.push did
          launchedIds := launchedIds.push did
          let initOwner := if !dRow.ownerUserId.isEmpty then dRow.ownerUserId else primaryOwner
          let mut cbStack : Array (String × String) := #[(did, initOwner)]
          while !cbStack.isEmpty do
            let (cur, inhOwner) := cbStack.back!
            cbStack := cbStack.pop
            let curOwner := (findById cur).map (·.ownerUserId) |>.getD ""
            let effOwner := if !inhOwner.isEmpty then inhOwner else curOwner
            for cand in allRows do
              if !visited.contains cand.id && ownerAllowed cand.ownerUserId effOwner then
                let isLaunchedChild := cand.parentId == cur
                let isBtwChild := cand.tags.contains s!"btw-parent:{cur}"
                if isLaunchedChild || isBtwChild then
                  visited := visited.push cand.id
                  launchedIds := launchedIds.push cand.id
                  let nextOwner := if !cand.ownerUserId.isEmpty then cand.ownerUserId else effOwner
                  cbStack := cbStack.push (cand.id, nextOwner)
  let topRoots := rootIds.filter (fun id =>
    !launchedIds.contains id &&
    match findById id with
    | some m => !isNestedChildRow m
    | none => false)
  let mut out : Array ExpandedMoveMember := #[]
  let mut emitted : Array String := #[]
  for rid in topRoots do
    if !emitted.contains rid then
      if let some m := findById rid then
        emitted := emitted.push rid
        out := out.push { missionId := rid, currentProject := m.project, targetFolder := normFolder, ownerUserId := m.ownerUserId }
  for rawMid in selectedIds do
    let mid := rawMid.trimAscii.toString
    if !topRoots.contains mid && !emitted.contains mid then
      if let some m := findById mid then
        emitted := emitted.push mid
        out := out.push { missionId := mid, currentProject := m.project, targetFolder := "", ownerUserId := m.ownerUserId }
  for did in launchedIds do
    if !emitted.contains did then
      if let some m := findById did then
        emitted := emitted.push did
        out := out.push { missionId := did, currentProject := m.project, targetFolder := "", ownerUserId := m.ownerUserId }
  return .ok out

/-- Atomically apply checked `(project, folder)` updates inside `BEGIN IMMEDIATE`:
    - Verifies every mission still has `COALESCE(project,'') == expectedProject` (`409` on concurrent drift).
    - Preserves `updated_at` so sidebar recency order never jumps.
    - Advances `placement_revision = COALESCE(placement_revision,0) + 1` and sets `metadata_updated_at = nowIso`
      ONLY on rows whose `(project, folder)` actually changed, returning all touched `MissionPlacementItem`s
      (including idempotent current state when already at destination so client pending ops settle cleanly!). -/
def batchSetMissionPlacementChecked
    (st : CoreStore)
    (updates : Array CheckedPlacementUpdate)
    (nowIso : String)
    (beforeCommit : IO (Except String Unit) := pure (.ok ())) : IO (Except (Nat × String) (Array MissionPlacementItem × Array MissionPlacementItem)) := do
  let txRes ← withImmediateTx st.missionsDb do
    let mut allItems : Array MissionPlacementItem := Array.mkEmpty updates.size
    let mut changedItems : Array MissionPlacementItem := #[]
    for u in updates do
      let q ← execParamQueryUnlocked st.missionsDb
        "SELECT COALESCE(project,''), COALESCE(folder,''), COALESCE(placement_revision,0), COALESCE(tags,'[]'), COALESCE(parent_mission_id,''), COALESCE(title,'') FROM missions WHERE id=?1;"
        #[u.missionId]
      let .ok rs := q | return .error "internal:placement_select_failed"
      if rs.size ≤ 1 then
        return .error s!"notfound:Mission {u.missionId} not found"
      let r := rs[1]!
      let curProj := (r[0]?).getD ""
      let curFolder := normalizeMissionFolder ((r[1]?).getD "")
      let curRev := (((r[2]?).bind String.toNat?).getD 0).toUInt64
      let rawTags := (r[3]?).getD "[]"
      let parentId := ((r[4]?).getD "").trimAscii.toString
      let curTitle := (r[5]?).getD ""
      if curProj != u.expectedProject then
        return .error "conflict:Mission placement changed concurrently; retry move"
      let nextProj := u.nextProject.trimAscii.toString
      let (cleanTagsArr, hadLegacyTag?) := stripLegacyOrbFolderTags (parseStringJsonArray rawTags)
      let expectedForkTag := s!"fork-of:{parentId}"
      let isFork := !parentId.isEmpty && (cleanTagsArr.any (· == expectedForkTag) || curTitle.toLower.endsWith " · fork")
      let isBtw := cleanTagsArr.any (fun t => t.startsWith "btw-parent:" || t == "btw-subagent")
      let isNestedChild := (!parentId.isEmpty && !isFork) || isBtw
      let nextFolder := if nextProj.isEmpty || isNestedChild then "" else normalizeMissionFolder u.nextFolder
      if curProj == nextProj && curFolder == nextFolder && hadLegacyTag?.isNone then
        let effRev := if curRev == 0 then 1 else curRev
        allItems := allItems.push {
          missionId := u.missionId
          project? := if nextProj.isEmpty then none else some nextProj
          folder := nextFolder
          placementRevision := effRev
        }
      else
        let nextRev := (if curRev == 0 then 1 else curRev) + 1
        let nextTagsJson :=
          if hadLegacyTag?.isSome then
            "[" ++ String.intercalate "," (cleanTagsArr.map jsonEscape).toList ++ "]"
          else rawTags
        let upd ← execParamQueryUnlocked st.missionsDb
          ("UPDATE missions SET project=?2, folder=?3, placement_revision=?4, metadata_updated_at=?5, tags=?6 " ++
           "WHERE id=?1;")
          #[u.missionId, nextProj, nextFolder, s!"{nextRev}", nowIso, nextTagsJson]
        if let .error e := upd then
          return .error s!"internal:{e}"
        if curProj != nextProj then
          let leaseUpd ← execParamQueryUnlocked st.missionsDb
            ("UPDATE dispatch_lease_intents SET project_slug=?2, updated_at=?3 " ++
             "WHERE mission_id=?1 AND phase IN ('preparing','active');")
            #[u.missionId, nextProj, nowIso]
          if let .error e := leaseUpd then
            return .error s!"internal:{e}"
        let item : MissionPlacementItem := {
          missionId := u.missionId
          project? := if nextProj.isEmpty then none else some nextProj
          folder := nextFolder
          placementRevision := nextRev
        }
        allItems := allItems.push item
        changedItems := changedItems.push item
    if let .error e ← beforeCommit then return .error e
    return .ok (allItems, changedItems)
  match txRes with
  | .ok pair => return .ok pair
  | .error e =>
    if e.startsWith "notfound:" then return .error (404, (e.drop 9).toString)
    else if e.startsWith "conflict:" then return .error (409, (e.drop 9).toString)
    else return .error (500, e)

/-- Rebind `mcp_sessions_v1.project_scope` and active `project_track_leases` in `projects.db` (and legacy `ask.db`)
    when project-scoped missions move across projects (preserving sticky `project_scoped != 0` confinement even when moved to unassigned `""`). -/
def rebindMovedMissionMcpSessionsChecked (st : CoreStore) (moved : Array MissionPlacementItem) (nowIso : String := "") : IO (Except String Unit) := do
  for it in moved do
    let scope := it.project?.getD ""
    let sessionRes ← execParamQuery st.projectsDb
      "UPDATE mcp_sessions_v1 SET project_scope=?2 WHERE mission_id=?1 AND COALESCE(project_scoped,0)<>0;"
      #[it.missionId, scope]
    if let .error e := sessionRes then return .error s!"projects.db MCP session rebind failed: {e}"
    let leaseRes ← execParamQuery st.projectsDb
      ("UPDATE OR REPLACE project_track_leases SET project_slug=?2, " ++
       "updated_at=CASE WHEN ?3<>'' THEN ?3 ELSE updated_at END " ++
       "WHERE mission_id=?1 AND phase IN ('preparing','active');")
      #[it.missionId, scope, nowIso]
    if let .error e := leaseRes then return .error s!"projects.db track lease rebind failed: {e}"
    -- New stores keep sessions only in projects.db; legacy ask.db may have none.
    -- Check the schema explicitly rather than swallowing an UPDATE/trigger error.
    let .ok legacyTables ← execParamQuery st.askDb
      "SELECT name FROM sqlite_master WHERE type='table' AND name='mcp_sessions_v1';" #[]
      | return .error "ask.db session schema lookup failed"
    if legacyTables.size > 1 then
      let askRes ← execParamQuery st.askDb
        "UPDATE mcp_sessions_v1 SET project_scope=?2 WHERE mission_id=?1 AND COALESCE(project_scoped,0)<>0;"
        #[it.missionId, scope]
      if let .error e := askRes then
        return .error s!"ask.db MCP session rebind failed: {e}"
  return .ok ()

def rebindMovedMissionMcpSessions (st : CoreStore) (moved : Array MissionPlacementItem) (nowIso : String := "") : IO Unit := do
  if let .error e ← rebindMovedMissionMcpSessionsChecked st moved nowIso then
    throw (IO.userError e)

/-- Cascade a project directory rename/move (`fromPrefix -> toPrefix`) across `missions.folder` +
    `missions.placement_revision`, preserving `updated_at` and returning changed `MissionPlacementItem`s. -/
def cascadeRenameMissionFolder
    (st : CoreStore) (projectSlug fromPrefix toPrefix nowIso : String) : IO (Except String (Array MissionPlacementItem)) := do
  let normFrom := normalizeMissionFolder fromPrefix
  let normTo := normalizeMissionFolder toPrefix
  if projectSlug.isEmpty || normFrom.isEmpty || normFrom == normTo then
    return .ok #[]
  withImmediateTx st.missionsDb do
    let q ← execParamQueryUnlocked st.missionsDb
      ("SELECT id, COALESCE(folder,''), COALESCE(placement_revision,0) FROM missions " ++
       "WHERE COALESCE(project,'')=?1 AND (COALESCE(folder,'')=?2 OR COALESCE(folder,'') LIKE (?2 || '/%'));")
      #[projectSlug, normFrom]
    let .ok rs := q | return .error "cascade_folder_select_failed"
    if rs.size ≤ 1 then return .ok #[]
    let mut changed : Array MissionPlacementItem := #[]
    for i in [1:rs.size] do
      let r := rs[i]!
      let mid := (r[0]?).getD ""
      let curFolder := normalizeMissionFolder ((r[1]?).getD "")
      let curRev := (((r[2]?).bind String.toNat?).getD 0).toUInt64
      if folderMatchesPrefix curFolder normFrom then
        let suffix := (curFolder.drop normFrom.length).toString
        let nextFolder :=
          if normTo.isEmpty then normalizeMissionFolder suffix
          else normalizeMissionFolder (normTo ++ suffix)
        if nextFolder != curFolder then
          let nextRev := (if curRev == 0 then 1 else curRev) + 1
          let u ← execParamQueryUnlocked st.missionsDb
            "UPDATE missions SET folder=?2, placement_revision=?3, metadata_updated_at=?4 WHERE id=?1;"
            #[mid, nextFolder, s!"{nextRev}", nowIso]
          if let .error e := u then return .error e
          changed := changed.push {
            missionId := mid
            project? := some projectSlug
            folder := nextFolder
            placementRevision := nextRev
          }
    return .ok changed

/-- The `client-device-label:` tag for a client's own name for itself
    (`docs/client-placement-device.md`): printable characters only, at most 64, trimmed;
    `none` when nothing is left. Local origins and machine transfers to a client use it. -/
def clientDeviceLabelTag? (label : String) : Option String :=
  let clean := (String.ofList ((label.toList.filter (fun c => c.toNat ≥ 0x20 && c.toNat != 0x7F)).take 64)).trimAscii.toString
  if clean.isEmpty then none else some s!"client-device-label:{clean}"

/-- The mission whose node workspace a mission uses: its own `fork-workspace:<id>` tag when it
    borrows one, else itself. A fork or a child that shares `mid`'s workspace must name this
    owner, not `mid`: after one hop `mid`'s own directory on the node was never created, so a
    chain of transfers (Codex -> Pi -> Claude Code on a node) lost the files from the second
    hop on (dev e2e, 1 Dec 2026). -/
def forkWorkspaceOwner (mid tagsJson : String) : String :=
  match (parseStringJsonArray tagsJson).findSome? (fun t =>
      if t.startsWith "fork-workspace:" then some (t.drop "fork-workspace:".length).toString.trimAscii.toString else none) with
  | some owner => if owner.isEmpty then mid else owner
  | none => mid

end OrbCore.Store
