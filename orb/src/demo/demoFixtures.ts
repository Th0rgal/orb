import type {
  AIProvider,
  AuthMeResponse,
  Mission,
  ProjectFileEntry,
  ProjectSummary,
  ProviderUsage,
  QueuedMessage,
  RemoteNodesResponse,
} from "../api";
import type { AccountHealthSnapshot, ModelChain } from "../routingApi";
import type { SideExchange } from "../sideQuestionClient";
import type { StoredEvent } from "../stream";
import type { DemoPreset } from "./demoMode";

export const DEMO_NOW_MS = Date.parse("2026-12-21T10:30:00.000Z");
export const DEMO_NOW_ISO = "2026-12-21T10:30:00.000Z";

function isoOffset(offsetMs: number): string {
  return new Date(DEMO_NOW_MS + offsetMs).toISOString();
}

export interface DemoCronEntry {
  id: string;
  mission_id: string;
  cron_expression: string;
  prompt: string;
  enabled: boolean;
  next_run_at: string;
}

export interface DemoInboxDigest {
  mission_id: string;
  summary: string;
  headline: string;
  status: string;
  updated_at: string;
}

export interface DemoPresetData {
  preset: DemoPreset;
  defaultMissionId: string;
  health: {
    status: string;
    version: string;
    build: string;
    build_time: string;
    demo: boolean;
  };
  authMe: AuthMeResponse;
  projects: ProjectSummary[];
  missions: Mission[];
  eventsByMission: Record<string, StoredEvent[]>;
  toolCallsByMission: Record<string, Record<string, StoredEvent[]>>;
  queuedByMission: Record<string, QueuedMessage[]>;
  filesByMission: Record<string, ProjectFileEntry[]>;
  filesByProject: Record<string, ProjectFileEntry[]>;
  fileContents: Record<string, string>;
  cronsByMission: Record<string, DemoCronEntry[]>;
  btwHistoryByMission: Record<string, SideExchange[]>;
  providers: AIProvider[];
  providerUsage: Record<string, ProviderUsage>;
  backendModels: Record<string, Array<{ value: string; label: string; provider?: string }>>;
  discovery: {
    providers: Array<{ id: string; name: string; models: string[]; configured: boolean }>;
  };
  modelRoutingChains: ModelChain[];
  modelRoutingHealth: AccountHealthSnapshot[];
  inboxState: Record<string, unknown>;
  inboxDigests: Record<string, DemoInboxDigest>;
  remoteNodes: RemoteNodesResponse;
  resourcesOverview: Record<string, unknown>;
}

const DEMO_AUTH_ME: AuthMeResponse = {
  auth_mode: "single_tenant",
  password_source: "none",
  dev_mode: true,
  auth_required: false,
  authenticated: true,
  user: {
    id: "user-demo-thomas",
    username: "thomas",
    role: "admin",
    unix_username: "thomas",
    daily_spend_cap_cents: 15000,
    spent_today_cents: 1840,
  },
  capabilities: {
    can_manage_users: true,
    can_use_core_target: true,
    can_manage_global_providers: true,
  },
};

const DEMO_HEALTH = {
  status: "ok",
  version: "0.13.0-demo",
  build: "demo-00000001",
  build_time: DEMO_NOW_ISO,
  demo: true,
};

const DEMO_PROJECTS: ProjectSummary[] = [
  {
    slug: "verity",
    title: "Verity",
    objective: "Formal verification of EVM & kernel contracts in Lean 4",
    status: "active",
    updated_at: isoOffset(-60_000),
    color: "violet",
    controller_mission_id: "demo-verity-001",
  },
  {
    slug: "leanui",
    title: "LeanUI",
    objective: "Native Wayland & macOS shell for Orb",
    status: "active",
    updated_at: isoOffset(-180_000),
    color: "blue",
  },
  {
    slug: "core",
    title: "Core",
    objective: "Multi-agent control plane, durable job ledger & inference router",
    status: "active",
    updated_at: isoOffset(-300_000),
    color: "emerald",
  },
  {
    slug: "paloma",
    title: "Paloma",
    objective: "Autonomous research & personal chief-of-staff workflows",
    status: "active",
    updated_at: isoOffset(-420_000),
    color: "amber",
  },
];

const DEMO_PROVIDERS: AIProvider[] = [
  {
    id: "prov-anthropic-opus",
    provider_type: "anthropic",
    provider_type_name: "Anthropic",
    name: "Claude Opus 5.5",
    label: "Claude Max · Opus 5.5",
    enabled: true,
    globally_enabled: true,
    user_enabled: true,
    effective_enabled: true,
    uses_oauth: true,
    has_oauth: true,
    credential_owner: "cli_proxy",
    account_email: "thomas@orb.demo",
    priority: 1,
    status: { type: "connected" },
  },
  {
    id: "prov-openai-astra",
    provider_type: "openai",
    provider_type_name: "OpenAI",
    name: "OpenAI GPT-6.3 Astra",
    label: "ChatGPT Pro · GPT-6.3 Astra",
    enabled: true,
    globally_enabled: true,
    user_enabled: true,
    effective_enabled: true,
    uses_oauth: true,
    has_oauth: true,
    credential_owner: "cli_proxy",
    account_email: "thomas+codex@orb.demo",
    priority: 2,
    status: { type: "connected" },
  },
  {
    id: "prov-google-neon",
    provider_type: "google",
    provider_type_name: "Google",
    name: "Gemini 4 Neon",
    label: "Google AI Ultra · Gemini 4 Neon",
    enabled: true,
    globally_enabled: true,
    user_enabled: true,
    effective_enabled: true,
    uses_oauth: true,
    has_oauth: true,
    credential_owner: "sandboxed_sh",
    account_email: "thomas@google.demo",
    priority: 3,
    status: { type: "connected" },
  },
  {
    id: "prov-xai-grok",
    provider_type: "xai",
    provider_type_name: "xAI",
    name: "xAI Grok 4.7",
    label: "SuperGrok · Grok 4.7",
    enabled: true,
    globally_enabled: true,
    user_enabled: true,
    effective_enabled: true,
    uses_oauth: true,
    has_oauth: true,
    credential_owner: "cli_proxy",
    account_email: "thomas@xai.demo",
    priority: 4,
    status: { type: "connected" },
  },
  {
    id: "prov-spark-gpu",
    provider_type: "custom",
    provider_type_name: "Custom",
    name: "Spark local GPU",
    label: "Spark RTX PRO 6000 · Local vLLM",
    base_url: "https://spark.internal:8000/v1",
    custom_models: [
      {
        id: "spark/qwen3-coder-480b",
        name: "Qwen3 Coder 480B (Spark)",
        context_limit: 262144,
        output_limit: 32768,
        rpm_limit: 120,
        max_concurrency: 8,
      },
      {
        id: "spark/deepseek-r2-local",
        name: "DeepSeek R2 Local (Spark)",
        context_limit: 131072,
        output_limit: 16384,
        rpm_limit: 90,
        max_concurrency: 4,
      },
    ],
    rpm_limit: 120,
    max_concurrency: 8,
    enabled: true,
    globally_enabled: true,
    user_enabled: true,
    effective_enabled: true,
    uses_oauth: false,
    has_api_key: true,
    priority: 5,
    status: { type: "connected" },
  },
];

const DEMO_PROVIDER_USAGE: Record<string, ProviderUsage> = {
  "prov-anthropic-opus": {
    provider_type: "anthropic",
    status: "connected",
    account_email: "thomas@orb.demo",
    organization: "Verity Research",
    unified_status: "allowed",
    unified_5h_utilization: 0.34,
    unified_5h_reset: isoOffset(3 * 3600_000),
    unified_5h_status: "allowed",
    unified_7d_utilization: 0.19,
    unified_7d_reset: isoOffset(4 * 86400_000),
    unified_7d_status: "allowed",
    anthropic_model_windows: [
      { label: "Claude Opus 5.5 (5h)", used_percent: 34, reset_at: Math.floor((DEMO_NOW_MS + 3 * 3600_000) / 1000) },
      { label: "Claude Opus 5.5 (7d)", used_percent: 19, reset_at: Math.floor((DEMO_NOW_MS + 4 * 86400_000) / 1000) },
    ],
  },
  "prov-openai-astra": {
    provider_type: "openai",
    status: "connected",
    account_email: "thomas+codex@orb.demo",
    codex_plan_type: "pro",
    codex_primary_used_percent: 42,
    codex_primary_reset_at: Math.floor((DEMO_NOW_MS + 2.5 * 3600_000) / 1000),
    codex_primary_window_minutes: 300,
    codex_primary_window_label: "5h window",
    codex_secondary_used_percent: 28,
    codex_secondary_reset_at: Math.floor((DEMO_NOW_MS + 5 * 86400_000) / 1000),
    codex_secondary_window_minutes: 10080,
    codex_secondary_window_label: "7d window",
  },
  "prov-google-neon": {
    provider_type: "google",
    status: "connected",
    account_email: "thomas@google.demo",
    antigravity_plan: "Google AI Ultra",
    antigravity_windows: [
      { label: "Gemini 4 Neon", used_percent: 16, reset_at: Math.floor((DEMO_NOW_MS + 5 * 3600_000) / 1000) },
      { label: "Gemini 4 Carbon", used_percent: 9, reset_at: Math.floor((DEMO_NOW_MS + 5 * 3600_000) / 1000) },
    ],
  },
  "prov-xai-grok": {
    provider_type: "xai",
    status: "connected",
    account_email: "thomas@xai.demo",
    xai_plan: "SuperGrok",
    xai_credit_label: "SuperGrok quota",
    xai_credit_used_percent: 23,
    xai_credit_remaining_percent: 77,
    xai_credit_reset: Math.floor((DEMO_NOW_MS + 18 * 3600_000) / 1000),
    xai_credit_window_seconds: 86400,
  },
  "prov-spark-gpu": {
    provider_type: "custom",
    status: "connected",
    usage_note: "Spark local GPU · 96 GB VRAM · 41% KV cache",
    requests_limit: 120,
    requests_remaining: 104,
    requests_reset: isoOffset(60_000),
    tokens_limit: 2_000_000,
    tokens_remaining: 1_780_000,
    tokens_reset: isoOffset(60_000),
  },
};

const DEMO_BACKEND_MODELS: Record<string, Array<{ value: string; label: string; provider?: string }>> = {
  claudecode: [
    { value: "claude-opus-5-5", label: "Claude Opus 5.5", provider: "anthropic" },
    { value: "claude-sonnet-5-2", label: "Claude Sonnet 5.2", provider: "anthropic" },
  ],
  codex: [
    { value: "gpt-6.3-astra", label: "GPT-6.3 Astra", provider: "openai" },
    { value: "gpt-6.3-astra-fast", label: "GPT-6.3 Astra Fast", provider: "openai" },
  ],
  opencode: [
    { value: "google-ai-ultra/gemini-4-neon", label: "Gemini 4 Neon", provider: "google" },
    { value: "xai/grok-4.7", label: "xAI Grok 4.7", provider: "xai" },
    { value: "spark/qwen3-coder-480b", label: "Spark Qwen3 Coder 480B", provider: "custom" },
  ],
  pi: [
    { value: "builtin/smart", label: "Auto (Gemini 4 Neon)", provider: "google" },
    { value: "google-ai-ultra/gemini-4-neon", label: "Gemini 4 Neon", provider: "google" },
    { value: "xai/grok-4.7", label: "xAI Grok 4.7", provider: "xai" },
  ],
};

const DEMO_DISCOVERY = {
  providers: [
    { id: "anthropic", name: "Anthropic", models: ["claude-opus-5-5", "claude-sonnet-5-2"], configured: true },
    { id: "openai", name: "OpenAI", models: ["gpt-6.3-astra", "gpt-6.3-astra-fast"], configured: true },
    { id: "google", name: "Google", models: ["gemini-4-neon", "gemini-4-carbon"], configured: true },
    { id: "xai", name: "xAI", models: ["grok-4.7"], configured: true },
    { id: "custom", name: "Spark local GPU", models: ["spark/qwen3-coder-480b", "spark/deepseek-r2-local"], configured: true },
  ],
};

const DEMO_MODEL_ROUTING_CHAINS: ModelChain[] = [
  {
    id: "chain-smart-default",
    name: "Smart Default",
    is_default: true,
    strip_thinking: false,
    created_at: isoOffset(-7 * 86400_000),
    updated_at: isoOffset(-3600_000),
    entries: [
      { provider_id: "prov-anthropic-opus", model_id: "claude-opus-5-5" },
      { provider_id: "prov-openai-astra", model_id: "gpt-6.3-astra" },
      { provider_id: "prov-google-neon", model_id: "gemini-4-neon" },
    ],
  },
  {
    id: "chain-local-fast",
    name: "Local GPU + Grok",
    is_default: false,
    strip_thinking: true,
    created_at: isoOffset(-3 * 86400_000),
    updated_at: isoOffset(-1800_000),
    entries: [
      { provider_id: "prov-spark-gpu", model_id: "spark/qwen3-coder-480b" },
      { provider_id: "prov-xai-grok", model_id: "grok-4.7" },
    ],
  },
];

const DEMO_MODEL_ROUTING_HEALTH: AccountHealthSnapshot[] = [
  {
    account_id: "prov-anthropic-opus",
    provider_id: "anthropic",
    is_healthy: true,
    total_requests: 412,
    total_successes: 410,
    total_rate_limits: 1,
    total_errors: 1,
    avg_latency_ms: 820,
    total_input_tokens: 1_820_000,
    total_output_tokens: 340_000,
    account_state: "available",
  },
  {
    account_id: "prov-openai-astra",
    provider_id: "openai",
    is_healthy: true,
    total_requests: 295,
    total_successes: 294,
    total_rate_limits: 0,
    total_errors: 1,
    avg_latency_ms: 690,
    total_input_tokens: 1_190_000,
    total_output_tokens: 210_000,
    account_state: "available",
  },
  {
    account_id: "prov-google-neon",
    provider_id: "google",
    is_healthy: true,
    total_requests: 518,
    total_successes: 518,
    total_rate_limits: 0,
    total_errors: 0,
    avg_latency_ms: 510,
    total_input_tokens: 2_450_000,
    total_output_tokens: 490_000,
    account_state: "available",
  },
  {
    account_id: "prov-xai-grok",
    provider_id: "xai",
    is_healthy: true,
    total_requests: 134,
    total_successes: 134,
    total_rate_limits: 0,
    total_errors: 0,
    avg_latency_ms: 610,
    total_input_tokens: 610_000,
    total_output_tokens: 120_000,
    account_state: "available",
  },
  {
    account_id: "prov-spark-gpu",
    provider_type: "custom",
    provider_id: "custom",
    is_healthy: true,
    total_requests: 890,
    total_successes: 890,
    total_rate_limits: 0,
    total_errors: 0,
    avg_latency_ms: 190,
    total_input_tokens: 4_120_000,
    total_output_tokens: 910_000,
    account_state: "available",
  } as AccountHealthSnapshot,
];

const DEMO_REMOTE_NODES: RemoteNodesResponse = {
  enabled: true,
  remote_launch: {
    typed: true,
    harnesses: ["claudecode", "codex", "opencode", "pi"],
    goal_harnesses: ["claudecode", "codex", "opencode"],
    proxy_url_configured: true,
  },
  managed_compute: {
    enabled: true,
    boat_enabled: true,
    default_subagent_target: "ashur",
    active_machines: 3,
    max_concurrent: 12,
  },
  nodes: [
    {
      id: "spark",
      display_name: "spark",
      base_url: "https://spark.orb.demo",
      token_env: "DEMO_SPARK_TOKEN",
      status: "online",
      labels: ["gpu", "rtx-pro-6000", "local-llm", "lean4"],
      version: "0.13.0-demo",
      capacity_total: 16,
      capacity_available: 12,
      active_jobs: 4,
      queued_jobs: 0,
      last_seen: isoOffset(-2_000),
      error: null,
      cordoned: false,
      cpu_total: 32,
      mem_total_bytes: 128 * 1024 ** 3,
      mem_available_bytes: 74 * 1024 ** 3,
      disk_total_bytes: 2 * 1024 ** 4,
      disk_available_bytes: 1.4 * 1024 ** 4,
      resource_history: [
        { time: DEMO_NOW_MS - 30_000, cpu: 36, memory: 42, gpu: 58 },
        { time: DEMO_NOW_MS - 15_000, cpu: 41, memory: 43, gpu: 63 },
        { time: DEMO_NOW_MS, cpu: 39, memory: 42, gpu: 61 },
      ],
    },
    {
      id: "ashur",
      display_name: "ashur",
      base_url: "https://ashur.orb.demo",
      token_env: "DEMO_ASHUR_TOKEN",
      status: "online",
      labels: ["lean4", "ci", "nvme", "x86_64"],
      version: "0.13.0-demo",
      capacity_total: 32,
      capacity_available: 24,
      active_jobs: 8,
      queued_jobs: 1,
      last_seen: isoOffset(-3_000),
      error: null,
      cordoned: false,
      cpu_total: 64,
      mem_total_bytes: 256 * 1024 ** 3,
      mem_available_bytes: 168 * 1024 ** 3,
      disk_total_bytes: 4 * 1024 ** 4,
      disk_available_bytes: 2.9 * 1024 ** 4,
      resource_history: [
        { time: DEMO_NOW_MS - 30_000, cpu: 54, memory: 34 },
        { time: DEMO_NOW_MS - 15_000, cpu: 58, memory: 35 },
        { time: DEMO_NOW_MS, cpu: 52, memory: 34 },
      ],
    },
    {
      id: "babylon",
      display_name: "babylon",
      base_url: "https://babylon.orb.demo",
      token_env: "DEMO_BABYLON_TOKEN",
      status: "online",
      labels: ["eu-west", "core-standby", "arm64"],
      version: "0.13.0-demo",
      capacity_total: 16,
      capacity_available: 14,
      active_jobs: 2,
      queued_jobs: 0,
      last_seen: isoOffset(-1_000),
      error: null,
      cordoned: false,
      cpu_total: 16,
      mem_total_bytes: 64 * 1024 ** 3,
      mem_available_bytes: 48 * 1024 ** 3,
      disk_total_bytes: 1024 ** 4,
      disk_available_bytes: 820 * 1024 ** 3,
      resource_history: [
        { time: DEMO_NOW_MS - 30_000, cpu: 14, memory: 24 },
        { time: DEMO_NOW_MS - 15_000, cpu: 16, memory: 25 },
        { time: DEMO_NOW_MS, cpu: 15, memory: 25 },
      ],
    },
  ],
};

const SHOWCASE_VERITY_ANSWER = `Verified the ERC-20 \`transfer\` invariant and patched the TypeScript harness to enforce strict post-condition checks.

### Lean 4 Proof (\`Verity/Contracts/ERC20.lean\`)

\`\`\`lean
theorem transfer_preserves_total_supply
    (s : LedgerState) (sender recipient : Address) (amount : Nat)
    (h_bal : amount ≤ s.balanceOf sender) :
    (s.transfer sender recipient amount).totalSupply = s.totalSupply := by
  by_cases h_eq : sender = recipient
  · subst h_eq
    simp [LedgerState.transfer, LedgerState.totalSupply]
  · simp [LedgerState.transfer, LedgerState.totalSupply, h_eq,
      Nat.sub_add_cancel h_bal]
\`\`\`

### TypeScript Harness Diff (\`packages/verity-ts/src/erc20.ts\`)

\`\`\`diff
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
\`\`\`

All 4 checks passed, including the nested subagent overflow lemma audit on \`ashur\`.`;

function buildShowcaseData(): DemoPresetData {
  const verityMission: Mission = {
    id: "demo-verity-001",
    title: "Verify ERC-20 transfer invariants",
    status: "awaiting_user",
    project: "verity",
    backend: "claudecode",
    model_override: "claude-opus-5-5",
    remote_node_id: "ashur",
    working_directory: "/workspace/verity",
    history: [
      { id: "u-1", role: "user", content: "Prove that ERC-20 transfer preserves totalSupply in Lean 4 and fix the TypeScript reference check." },
      { id: "a-1", role: "assistant", content: SHOWCASE_VERITY_ANSWER },
    ],
    live_children_count: 0,
    run_generation: 2,
    state_revision: 12,
    created_at: isoOffset(-600_000),
    updated_at: isoOffset(-20_000),
    last_output_at: isoOffset(-20_000),
    first_viewed_at: isoOffset(-15_000),
  };

  const veritySubagent: Mission = {
    id: "demo-verity-001-sub",
    parent_mission_id: "demo-verity-001",
    title: "Audit overflow guard lemma",
    status: "completed",
    project: "verity",
    backend: "codex",
    model_override: "gpt-6.3-astra",
    remote_node_id: "ashur",
    working_directory: "/workspace/verity",
    history: [
      { id: "sub-u-1", role: "user", content: "Check whether sender == recipient causes double-credit in LedgerState.transfer." },
      { id: "sub-a-1", role: "assistant", content: "Confirmed: self-transfer short-circuits cleanly and preserves totalSupply without overflow." },
    ],
    run_generation: 1,
    state_revision: 4,
    created_at: isoOffset(-540_000),
    updated_at: isoOffset(-510_000),
    last_output_at: isoOffset(-510_000),
  };

  const leanuiMission: Mission = {
    id: "demo-leanui-001",
    title: "HiDPI fractional zoom scroll sync",
    status: "awaiting_user",
    project: "leanui",
    backend: "claudecode",
    model_override: "claude-opus-5-5",
    remote_node_id: "spark",
    working_directory: "/workspace/leanui",
    history: [
      { id: "lu-1", role: "user", content: "Verify scrollTop alignment under 1.6x Wayland scale factor." },
      { id: "la-1", role: "assistant", content: "Subpixel remainder accumulator keeps paint layer and hit-testing aligned across 1.25x, 1.5x, and 1.6x." },
    ],
    run_generation: 1,
    state_revision: 6,
    created_at: isoOffset(-1_200_000),
    updated_at: isoOffset(-180_000),
    last_output_at: isoOffset(-180_000),
  };

  const coreApprovalMission: Mission = {
    id: "demo-core-approval",
    title: "Deploy inference router canary to babylon",
    status: "waiting_for_input",
    project: "core",
    backend: "opencode",
    model_override: "google-ai-ultra/gemini-4-neon",
    remote_node_id: "babylon",
    working_directory: "/workspace/core",
    history: [
      { id: "cu-1", role: "user", content: "Prepare canary rollout of model-routing v2 on babylon and ask before promoting." },
    ],
    run_generation: 1,
    state_revision: 5,
    created_at: isoOffset(-900_000),
    updated_at: isoOffset(-45_000),
    last_output_at: isoOffset(-45_000),
  };

  const palomaMission: Mission = {
    id: "demo-paloma-001",
    title: "Weekly fleet & quota digest",
    status: "completed",
    project: "paloma",
    backend: "pi",
    model_override: "google-ai-ultra/gemini-4-neon",
    working_directory: "/workspace/paloma",
    history: [
      { id: "pu-1", role: "user", content: "Summarize quota utilization across Claude, Codex, Gemini, Grok, and Spark." },
      { id: "pa-1", role: "assistant", content: "All 5 providers are healthy. Spark local GPU handled 39% of total tokens with 190ms median latency." },
    ],
    run_generation: 1,
    state_revision: 3,
    created_at: isoOffset(-1_800_000),
    updated_at: isoOffset(-360_000),
    last_output_at: isoOffset(-360_000),
  };

  // 4 tool calls spanning 8.2s -> "Worked — 4 tools · 8.2s"
  const verityEvents: StoredEvent[] = [
    {
      id: 1001,
      mission_id: "demo-verity-001",
      sequence: 1,
      event_type: "user_message",
      timestamp: isoOffset(-60_000),
      event_id: "ev-verity-u1",
      content: "Prove that ERC-20 transfer preserves totalSupply in Lean 4 and fix the TypeScript reference check.",
    },
    {
      id: 1002,
      mission_id: "demo-verity-001",
      sequence: 2,
      event_type: "tool_call",
      timestamp: isoOffset(-58_200),
      tool_call_id: "tc-verity-1",
      tool_name: "read_file",
      content: JSON.stringify({ path: "Verity/Contracts/ERC20.lean", start_line: 1, end_line: 120 }),
    },
    {
      id: 1003,
      mission_id: "demo-verity-001",
      sequence: 3,
      event_type: "tool_result",
      timestamp: isoOffset(-56_400),
      tool_call_id: "tc-verity-1",
      tool_name: "read_file",
      content: JSON.stringify({ lines: 118, status: "ok" }),
    },
    {
      id: 1004,
      mission_id: "demo-verity-001",
      sequence: 4,
      event_type: "tool_call",
      timestamp: isoOffset(-56_200),
      tool_call_id: "tc-verity-2",
      tool_name: "grep_search",
      content: JSON.stringify({ query: "applyTransfer", path: "packages/verity-ts/src" }),
    },
    {
      id: 1005,
      mission_id: "demo-verity-001",
      sequence: 5,
      event_type: "tool_result",
      timestamp: isoOffset(-54_800),
      tool_call_id: "tc-verity-2",
      tool_name: "grep_search",
      content: JSON.stringify({ matches: ["packages/verity-ts/src/erc20.ts:42"] }),
    },
    {
      id: 1006,
      mission_id: "demo-verity-001",
      sequence: 6,
      event_type: "tool_call",
      timestamp: isoOffset(-54_500),
      tool_call_id: "tc-verity-3",
      tool_name: "invoke_subagent",
      content: JSON.stringify({
        role: "Overflow Auditor",
        child_mission_id: "demo-verity-001-sub",
        prompt: "Audit self-transfer overflow guard lemma in LedgerState.transfer",
      }),
    },
    {
      id: 1007,
      mission_id: "demo-verity-001",
      sequence: 7,
      event_type: "tool_result",
      timestamp: isoOffset(-52_100),
      tool_call_id: "tc-verity-3",
      tool_name: "invoke_subagent",
      content: JSON.stringify({
        mission_id: "demo-verity-001-sub",
        status: "completed",
        summary: "Self-transfer short-circuit verified; no double-credit possible.",
      }),
    },
    {
      id: 1008,
      mission_id: "demo-verity-001",
      sequence: 8,
      event_type: "tool_call",
      timestamp: isoOffset(-52_000),
      tool_call_id: "tc-verity-4",
      tool_name: "run_command",
      content: JSON.stringify({ command: "lake build Verity.Contracts.ERC20 && pnpm test" }),
    },
    {
      id: 1009,
      mission_id: "demo-verity-001",
      sequence: 9,
      event_type: "tool_result",
      timestamp: isoOffset(-50_000),
      tool_call_id: "tc-verity-4",
      tool_name: "run_command",
      content: JSON.stringify({ exit_code: 0, output: "Build completed successfully (0 warnings). 24 tests passed." }),
    },
    {
      id: 1010,
      mission_id: "demo-verity-001",
      sequence: 10,
      event_type: "assistant_message",
      timestamp: isoOffset(-50_000),
      event_id: "ev-verity-a1",
      content: SHOWCASE_VERITY_ANSWER,
      metadata: { success: true, duration_ms: 8200 },
    },
  ];

  const coreApprovalEvents: StoredEvent[] = [
    {
      id: 2001,
      mission_id: "demo-core-approval",
      sequence: 1,
      event_type: "user_message",
      timestamp: isoOffset(-120_000),
      event_id: "ev-core-u1",
      content: "Prepare canary rollout of model-routing v2 on babylon and ask before promoting.",
    },
    {
      id: 2002,
      mission_id: "demo-core-approval",
      sequence: 2,
      event_type: "tool_call",
      timestamp: isoOffset(-45_000),
      tool_call_id: "tc-approval-babylon-1",
      tool_name: "request_user_decision",
      content: JSON.stringify({
        question: "Promote model-routing v2 canary on babylon to 100% traffic?",
        options: [
          { label: "Approve rollout", action: "accept" },
          { label: "Hold canary", action: "reject" },
        ],
        detail: "Canary error rate: 0.00% over 1,420 requests (p95 latency -18%).",
      }),
    },
  ];

  const subEvents: StoredEvent[] = [
    {
      id: 3001,
      mission_id: "demo-verity-001-sub",
      sequence: 1,
      event_type: "user_message",
      timestamp: isoOffset(-540_000),
      content: "Check whether sender == recipient causes double-credit in LedgerState.transfer.",
    },
    {
      id: 3002,
      mission_id: "demo-verity-001-sub",
      sequence: 2,
      event_type: "assistant_message",
      timestamp: isoOffset(-510_000),
      content: "Confirmed: self-transfer short-circuits cleanly and preserves totalSupply without overflow.",
      metadata: { success: true },
    },
  ];

  const leanuiEvents: StoredEvent[] = [
    {
      id: 4001,
      mission_id: "demo-leanui-001",
      sequence: 1,
      event_type: "user_message",
      timestamp: isoOffset(-240_000),
      content: "Verify scrollTop alignment under 1.6x Wayland scale factor.",
    },
    {
      id: 4002,
      mission_id: "demo-leanui-001",
      sequence: 2,
      event_type: "assistant_message",
      timestamp: isoOffset(-180_000),
      content: "Subpixel remainder accumulator keeps paint layer and hit-testing aligned across 1.25x, 1.5x, and 1.6x.",
      metadata: { success: true },
    },
  ];

  const palomaEvents: StoredEvent[] = [
    {
      id: 5001,
      mission_id: "demo-paloma-001",
      sequence: 1,
      event_type: "user_message",
      timestamp: isoOffset(-420_000),
      content: "Summarize quota utilization across Claude, Codex, Gemini, Grok, and Spark.",
    },
    {
      id: 5002,
      mission_id: "demo-paloma-001",
      sequence: 2,
      event_type: "assistant_message",
      timestamp: isoOffset(-360_000),
      content: "All 5 providers are healthy. Spark local GPU handled 39% of total tokens with 190ms median latency.",
      metadata: { success: true },
    },
  ];

  return {
    preset: "showcase",
    defaultMissionId: "demo-verity-001",
    health: DEMO_HEALTH,
    authMe: DEMO_AUTH_ME,
    projects: DEMO_PROJECTS.map((p) => ({ ...p })),
    missions: [verityMission, veritySubagent, leanuiMission, coreApprovalMission, palomaMission],
    eventsByMission: {
      "demo-verity-001": verityEvents,
      "demo-verity-001-sub": subEvents,
      "demo-leanui-001": leanuiEvents,
      "demo-core-approval": coreApprovalEvents,
      "demo-paloma-001": palomaEvents,
    },
    toolCallsByMission: {
      "demo-verity-001": {
        "tc-verity-1": [verityEvents[1], verityEvents[2]],
        "tc-verity-2": [verityEvents[3], verityEvents[4]],
        "tc-verity-3": [verityEvents[5], verityEvents[6]],
        "tc-verity-4": [verityEvents[7], verityEvents[8]],
      },
    },
    queuedByMission: {
      "demo-verity-001": [
        {
          id: "q-verity-followup-1",
          mission_id: "demo-verity-001",
          content: "Also check mint/burn totalSupply conservation and add a regression test.",
          inflight: false,
          revision: 1,
        },
      ],
    },
    filesByMission: {
      "demo-verity-001": [
        { name: "Verity/Contracts/ERC20.lean", kind: "file", size: 4280, modified: isoOffset(-50_000) },
        { name: "packages/verity-ts/src/erc20.ts", kind: "file", size: 2140, modified: isoOffset(-50_000) },
      ],
    },
    filesByProject: {
      verity: [
        { name: "Verity", kind: "dir" },
        { name: "lakefile.lean", kind: "file", size: 842, modified: isoOffset(-3600_000) },
        { name: "README.md", kind: "file", size: 2048, modified: isoOffset(-7200_000) },
      ],
      leanui: [{ name: "src", kind: "dir" }],
      core: [{ name: "src", kind: "dir" }],
      paloma: [{ name: "briefings", kind: "dir" }],
    },
    fileContents: {
      "Verity/Contracts/ERC20.lean": "theorem transfer_preserves_total_supply : True := trivial\n",
      "packages/verity-ts/src/erc20.ts": "export function applyTransfer() { return true; }\n",
      "lakefile.lean": "import Lake\nopen Lake DSL\npackage verity\n",
    },
    cronsByMission: {
      "demo-verity-001": [
        {
          id: "cron-verity-nightly",
          mission_id: "demo-verity-001",
          cron_expression: "0 3 * * *",
          prompt: "Run full lake build and check invariant regressions.",
          enabled: true,
          next_run_at: isoOffset(16 * 3600_000),
        },
      ],
    },
    btwHistoryByMission: {
      "demo-verity-001": [
        {
          id: "btw-verity-1",
          question: "Does Nat.sub underflow in Lean 4 if amount > balance?",
          answer:
            "In Lean 4, `Nat.sub` truncates at `0` (`a - b = 0` when `b ≥ a`), which is why the precondition `h_bal : amount ≤ s.balanceOf sender` is required before rewriting with `Nat.sub_add_cancel h_bal`.",
          at: isoOffset(-25_000),
          userEventId: "btw-u-1",
        },
      ],
    },
    providers: DEMO_PROVIDERS.map((p) => ({ ...p })),
    providerUsage: { ...DEMO_PROVIDER_USAGE },
    backendModels: DEMO_BACKEND_MODELS,
    discovery: DEMO_DISCOVERY,
    modelRoutingChains: DEMO_MODEL_ROUTING_CHAINS,
    modelRoutingHealth: DEMO_MODEL_ROUTING_HEALTH,
    inboxState: {
      preferences: {
        inboxEnabled: true,
        aiSummary: true,
        includeAutonomous: true,
        model: "builtin/smart",
      },
      _versions: { preferences: 1 },
    },
    inboxDigests: {
      "demo-core-approval": {
        mission_id: "demo-core-approval",
        headline: "Canary ready for promotion on babylon",
        summary: "model-routing v2 ran 1,420 requests with 0% errors and -18% p95 latency. Awaiting approval to promote to 100%.",
        status: "waiting_for_input",
        updated_at: isoOffset(-45_000),
      },
      "demo-verity-001": {
        mission_id: "demo-verity-001",
        headline: "ERC-20 transfer proof & TS diff ready",
        summary: "Lean 4 invariant proved and TypeScript harness patched; 1 queued follow-up waiting.",
        status: "awaiting_user",
        updated_at: isoOffset(-20_000),
      },
    },
    remoteNodes: DEMO_REMOTE_NODES,
    resourcesOverview: {
      active_missions: 2,
      total_tokens_24h: 11_480_000,
      estimated_cost_usd_24h: 18.4,
      nodes_online: 3,
      nodes_total: 3,
    },
  };
}

// Deterministic 1x1 PNG data URL for queued image attachment regression testing
const STRESS_TINY_PNG_DATA_URL =
  "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

function buildStressData(): DemoPresetData {
  const base = buildShowcaseData();

  // Build a long scrollable transcript (60 turns = 120+ events) + duplicate errors for error dedup
  const longEvents: StoredEvent[] = [];
  let seq = 1;
  let idCounter = 10_000;
  for (let turn = 1; turn <= 40; turn++) {
    const baseOffset = -(45 - turn) * 30_000;
    longEvents.push({
      id: idCounter++,
      mission_id: "demo-stress-scroll",
      sequence: seq++,
      event_type: "user_message",
      timestamp: isoOffset(baseOffset),
      event_id: `ev-stress-u-${turn}`,
      content: `Scroll-lock stress turn #${turn}: verify transcript viewport stays anchored when reading older output.`,
    });
    longEvents.push({
      id: idCounter++,
      mission_id: "demo-stress-scroll",
      sequence: seq++,
      event_type: "assistant_message",
      timestamp: isoOffset(baseOffset + 4_000),
      event_id: `ev-stress-a-${turn}`,
      content: `Turn #${turn} result: verified invariant batch ${turn}/40.\n\n\`\`\`ts\nexport const checkpoint_${turn} = { turn: ${turn}, ok: true, latencyMs: ${120 + (turn % 7) * 11} };\n\`\`\``,
      metadata: { success: true },
    });
  }

  // Error dedup scenario: two identical consecutive error events
  longEvents.push({
    id: idCounter++,
    mission_id: "demo-stress-scroll",
    sequence: seq++,
    event_type: "error",
    timestamp: isoOffset(-15_000),
    event_id: "ev-stress-err-1",
    content: "Upstream rate limit exceeded (429) on provider prov-openai-astra — retrying with fallback chain.",
  });
  longEvents.push({
    id: idCounter++,
    mission_id: "demo-stress-scroll",
    sequence: seq++,
    event_type: "error",
    timestamp: isoOffset(-14_500),
    event_id: "ev-stress-err-2",
    content: "Upstream rate limit exceeded (429) on provider prov-openai-astra — retrying with fallback chain.",
  });

  // Long scrollable /btw thread (20 exchanges)
  const longBtw: SideExchange[] = [];
  for (let i = 1; i <= 20; i++) {
    longBtw.push({
      id: `btw-stress-${i}`,
      question: `Side check #${i}: does scroll-lock hold while streaming deltas arrive?`,
      answer: `Side answer #${i}: yes — the side panel maintains its own scroll container and preserves scrollTop when the user scrolls above the bottom threshold.`,
      at: isoOffset(-(25 - i) * 10_000),
      userEventId: `btw-stress-u-${i}`,
    });
  }

  const stressScrollMission: Mission = {
    id: "demo-stress-scroll",
    title: "Stress: Scroll-lock, Error Dedup & Queued Image",
    status: "running",
    project: "verity",
    backend: "claudecode",
    model_override: "claude-opus-5-5",
    remote_node_id: "spark",
    working_directory: "/workspace/verity",
    history: [
      { id: "su-1", role: "user", content: "Run 40-turn scroll-lock & error-dedup stress harness." },
      { id: "sa-1", role: "assistant", content: "Streaming rapid deltas while verifying queued image attachment edit." },
    ],
    execution: { state: "running", generation: 3 },
    run_generation: 3,
    state_revision: 48,
    created_at: isoOffset(-1_800_000),
    updated_at: isoOffset(-2_000),
    last_output_at: isoOffset(-2_000),
  };

  return {
    ...base,
    preset: "stress",
    defaultMissionId: "demo-stress-scroll",
    missions: [stressScrollMission, ...base.missions],
    eventsByMission: {
      ...base.eventsByMission,
      "demo-stress-scroll": longEvents,
    },
    queuedByMission: {
      ...base.queuedByMission,
      "demo-stress-scroll": [
        {
          id: "q-stress-img-1",
          mission_id: "demo-stress-scroll",
          content: `Inspect the attached screenshot diff and verify pixel bounds.\n\n![stress-capture.png](${STRESS_TINY_PNG_DATA_URL})`,
          inflight: false,
          revision: 1,
        },
      ],
    },
    btwHistoryByMission: {
      ...base.btwHistoryByMission,
      "demo-stress-scroll": longBtw,
    },
  };
}

export function createDemoFixtures(preset: DemoPreset): DemoPresetData {
  return preset === "stress" ? buildStressData() : buildShowcaseData();
}
