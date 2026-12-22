/-
  Orb.ErrorCode: the one registry of error codes that decide whether a failed turn is transient
  (retry it) or permanent (stop and tell the user). Pure (`0 import Lean`), shared by Core's
  proxy, Core's turn settlement and the node's harness drivers; the table is mirrored, with test
  vectors, in `shared/orb-spec/fixtures/error-classes.json`. Spec: `docs/specs/typed-errors.md`.

  A code travels from where the failure is known (the proxy, a harness driver) to where it is
  classified (turn settlement) inside the harness's own error text, as the tag `[orb:<code>]`,
  because every harness reports a provider error to its driver as text. Classification reads the
  tag, the error JSON's code fields, or the HTTP status: never free-text phrases.
-/

namespace Orb.ErrorCode

/-- Why a turn failure is worth retrying. Codes match `TransientTurnFailureReason`. -/
inductive Transient where
  | streamIncomplete
  | idleTimeout
  | providerUnavailable
  | harnessExited
  deriving Repr, DecidableEq, BEq

/-- What one error code means for the turn that hit it. -/
inductive ErrorClass where
  | transient (reason : Transient)
  | permanent
  deriving Repr, DecidableEq, BEq

def Transient.reasonString : Transient → String
  | .streamIncomplete    => "stream_incomplete"
  | .idleTimeout         => "idle_timeout"
  | .providerUnavailable => "provider_unavailable"
  | .harnessExited       => "harness_exited"

/-- The tag that carries `code` inside a harness's error text. -/
def tag (code : String) : String := s!"[orb:{code}]"

/-- What a node appends to the exit error of a job whose cgroup recorded an OOM kill. Core turns
    this receipt into `harness_out_of_memory`, so both sides must use the same text. -/
def cgroupOomDetail : String := "killed by cgroup OOM limit"

/-- Every code with a decided class. A code not listed here is unknown and falls back to the
    HTTP status (`transientStatus?`). Keep in step with `error-classes.json`. -/
def registry : Array (String × ErrorClass) := #[
  -- Transient: the same request can succeed on retry.
  ("stream_incomplete",        .transient .streamIncomplete),
  ("upstream_idle_timeout",    .transient .idleTimeout),
  ("idle_timeout",             .transient .idleTimeout),
  ("server_unavailable",       .transient .providerUnavailable),
  ("provider_unavailable",     .transient .providerUnavailable),
  ("model_cooldown",           .transient .providerUnavailable),
  ("overloaded_error",         .transient .providerUnavailable),
  ("harness_exited",           .transient .harnessExited),
  ("harness_out_of_memory",    .transient .harnessExited),
  -- Permanent: configuration, access or quota; retrying cannot help.
  ("no_provider_for_model",    .permanent),
  ("skipped_configuration",    .permanent),
  ("model_not_found",          .permanent),
  ("no_user_enabled_providers", .permanent),
  ("no_cyber_access_account",  .permanent),
  ("only_reserved_accounts",   .permanent),
  ("context_length_exceeded",  .permanent),
  ("pi_output_limit",          .permanent),
  ("out_of_credit",            .permanent),
  ("client_or_auth_error",     .permanent),
  ("transport_validation",     .permanent),
  ("usage_limit_reached",      .permanent),
  ("insufficient_quota",       .permanent),
  ("rate_limited_or_quota",    .permanent),
  ("cyber_access_store_unavailable", .permanent)]

def classOf? (code : String) : Option ErrorClass :=
  (registry.find? (·.1 == code)).map (·.2)

/-- HTTP statuses that mean "the provider could not serve right now" when no code says more:
    502 (bad gateway), 503 (e.g. new-api gateways' "No available channel"), 504, and 529 (Anthropic overloaded). -/
def transientStatus? (status : Nat) : Option Transient :=
  if status == 502 || status == 503 || status == 504 || status == 529 then some .providerUnavailable else none

/-- Classify from the parts of a harness error: a known code decides; otherwise the status. -/
def classify (status? : Option Nat) (codes : List String) : Option ErrorClass :=
  match codes.findSome? classOf? with
  | some c => some c
  | none => (status?.bind transientStatus?).map .transient

end Orb.ErrorCode
