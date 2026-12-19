/-
  OrbCore.ErrorClass: read the typed error code out of a harness's error text, and put it there.
  The registry itself is `Orb.ErrorCode`; the spec is `docs/specs/typed-errors.md`; the shared
  test vectors are `shared/orb-spec/fixtures/error-classes.json`.
-/
import Orb.ErrorCode
import OrbBin.Json

namespace OrbCore.ErrorClass

open OrbBin.Json
open Orb.ErrorCode

/-- Codes carried by `[orb:<code>]` tags, in order of appearance. -/
def taggedCodes (raw : String) : List String :=
  match raw.splitOn "[orb:" with
  | _ :: rest => rest.filterMap fun seg =>
      match seg.splitOn "]" with
      | code :: _ :: _ => if code.isEmpty || code.any Char.isWhitespace then none else some code
      | _ => none
  | [] => []

/-- The code fields of a provider or Orb error body, most specific first:
    `{"error":{"code","type"}}` (OpenAI / Anthropic / new-api), `{"error":"<code>"}` (Orb's own
    exhaustion bodies), a top-level `code` (Orb mission error events), or a bare JSON string. -/
def jsonCodes (v : JVal) : List String :=
  let err := v.fieldOrNull "error"
  ([err.fieldStr? "code", err.asStr?, err.fieldStr? "type", v.fieldStr? "code", v.asStr?].filterMap id).filter
    (!·.isEmpty)

/-- Words a harness may print before the HTTP status (`API Error: 503 …`, `unexpected status 503 …`). -/
private def statusLead : List String := ["api", "error", "error:", "unexpected", "status", "http"]

/-- The HTTP status at the head of a harness error (`"<status> <body>"`, the OpenAI SDK format, or
    after one of `statusLead`), and the text after it. -/
def statusSplit (raw : String) : Option Nat × String :=
  let toks := (raw.trimAscii.toString.splitOn " ").filter (!·.isEmpty)
  let rec go (seen : List String) : List String → Option Nat × String
    | [] => (none, raw)
    | t :: rest =>
      let t' := if t.endsWith ":" then (t.dropEnd 1).toString else t
      if t'.length == 3 && t'.all Char.isDigit then
        match t'.toNat? with
        | some n => if 400 ≤ n && n ≤ 599 then (some n, " ".intercalate rest) else (none, raw)
        | none => (none, raw)
      else if statusLead.contains t.toLower && seen.length < 3 then go (t :: seen) rest
      else (none, raw)
  go [] toks

/-- The JSON value in a harness error: the outermost `{…}` object, else (after a status) a bare
    JSON string such as `"server_unavailable"`. -/
def jsonPart? (raw afterStatus : String) : Option JVal :=
  match raw.splitOn "{" with
  | _ :: rest@(_ :: _) =>
    let fromBrace := "{" ++ "{".intercalate rest
    let upToLast := "}".intercalate (fromBrace.splitOn "}").dropLast ++ "}"
    (parse upToLast).toOption
  | _ =>
    let t := afterStatus.trimAscii.toString
    if t.startsWith "\"" then (parse t).toOption else none

/-- Explicit denials take precedence over a stale transport error. The
two native messages have no structured code. They can only stop a turn,
never authorize a retry or a change of identity. -/
def interventionReason? (raw : String) : Option String := Id.run do
  let (_, rest) := statusSplit raw
  let codes := taggedCodes raw ++ ((jsonPart? raw rest).map jsonCodes).getD []
  if codes.contains "no_cyber_access_account" || codes.contains "content_policy_violation" ||
      raw.contains "This content was flagged for possible cybersecurity risk." then
    return some "remote_provider_policy"
  if codes.contains "authentication_error" || codes.contains "invalid_api_key" ||
      raw.contains "this session was not authenticated with one of your authorized hardware keys" then
    return some "remote_auth_required"
  if codes.contains "out_of_credit" || codes.contains "budget_exhausted" then
    return some "provider_budget_exhausted"
  return none

/-- The class of a harness's error text, or `none` when it carries no code or status we know. -/
def classifyText? (raw : String) : Option ErrorClass :=
  if raw.trimAscii.toString.isEmpty then none
  else
    let (status?, rest) := statusSplit raw
    let codes := taggedCodes raw ++ ((jsonPart? raw rest).map jsonCodes).getD []
    classify status? codes

/-- `error.message` of an error body with `[orb:<code>]` put first, for a body whose code is in the
    registry, so a harness that prints only the message (OpenAI SDK, Anthropic SDK) keeps the code.
    First, not last: harness drivers cut error text to 1000 characters.
    `none` leaves the body as it is: not JSON, no registered code, no message string, or already tagged. -/
def tagErrorBody? (body : String) : Option String :=
  match (parse body).toOption with
  | some v@(.obj kvs) =>
    match (jsonCodes v).find? (fun c => (classOf? c).isSome), v.fieldOrNull "error" with
    | some code, err@(.obj ekvs) =>
      match err.fieldStr? "message" with
      | some msg =>
        if (msg.splitOn "[orb:").length > 1 then none
        else
          let ekvs' := ekvs.map fun (k, x) => if k == "message" then (k, .str s!"{tag code} {msg}") else (k, x)
          some (renderCompact (.obj (kvs.map fun (k, x) => if k == "error" then (k, .obj ekvs') else (k, x))))
      | none => none
    | _, _ => none
  | _ => none

end OrbCore.ErrorClass
