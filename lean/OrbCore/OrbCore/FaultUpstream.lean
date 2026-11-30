/-
  OrbCore.FaultUpstream: a fake inference provider that fails on purpose, for dev and tests only.

  Core serves it under `/__fault/v1/*` only when `ORB_FAULT_UPSTREAM_KEY` is set (never on prod),
  and only to a caller presenting that key as its Bearer token: register it as a custom provider
  with base URL `http://127.0.0.1:<port>/__fault/v1` and that key. It speaks OpenAI Chat
  Completions, OpenAI Responses and Anthropic Messages, streamed or not. The model id chooses the
  behaviour (`docs/specs/fault-upstream.md`):

  - `fault-ok`              a normal short reply
  - `fault-503`             `503` with a new-api style body (no Orb code), every call
  - `fault-503x<n>`         `503` for the first `n` calls of that model, then a normal reply
  - `fault-cut`             a streamed reply cut after its first text, without a finish
  - `fault-stall-<ms>`      nothing for `<ms>` (≤ 600000) before a normal reply
  - `fault-late429-<ms>`    nothing for `<ms>`, then `429` with `Retry-After`

  Any `<provider>/` prefix on the model id is ignored.
-/
import OrbBin.Json

namespace OrbCore.FaultUpstream

open OrbBin.Json

inductive Mode where
  | ok
  | fail503 (firstCalls : Option Nat)
  | cut
  | stall (ms : Nat)
  | late429 (ms : Nat)
  deriving Repr, DecidableEq, BEq

inductive Protocol where
  | chat
  | messages
  | responses
  deriving Repr, DecidableEq, BEq

/-- What Core sends back: wait `delayMs`, then the head, then `pieces` (one chunk each when
    `streamed`, else joined as the body). `complete = false` ends the connection without the
    stream's terminating chunk, as a cut upstream would. -/
structure Reply where
  status      : Nat
  contentType : String := "application/json"
  headers     : Array (String × String) := #[]
  delayMs     : Nat := 0
  streamed    : Bool := false
  pieces      : Array String := #[]
  complete    : Bool := true
  deriving Repr

def maxDelayMs : Nat := 600000

def replyText : String := "Orb fault upstream: ok."

/-- The model id without any `<provider>/` prefix. -/
def bareModel (model : String) : String :=
  ((model.splitOn "/").getLast?).getD model

def parseMode? (model : String) : Option Mode :=
  match (bareModel model).splitOn "-" with
  | ["fault", "ok"] => some .ok
  | ["fault", "503"] => some (.fail503 none)
  | ["fault", "cut"] => some .cut
  | ["fault", "stall", ms] => ms.toNat?.map fun n => Mode.stall (min n maxDelayMs)
  | ["fault", "late429", ms] => ms.toNat?.map fun n => Mode.late429 (min n maxDelayMs)
  | ["fault", m] =>
    if m.startsWith "503x" then ((m.drop 4).toString.toNat?).map fun n => Mode.fail503 (some n) else none
  | _ => none

def protocol? (path : String) : Option Protocol :=
  if path.endsWith "/chat/completions" then some .chat
  else if path.endsWith "/messages" then some .messages
  else if path.endsWith "/responses" then some .responses
  else none

private def sse (event? : Option String) (data : JVal) : String :=
  (match event? with | some e => s!"event: {e}\n" | none => "") ++ s!"data: {renderCompact data}\n\n"

private def ssev (event : String) (data : JVal) : String := sse (some event) data

private def usageChat : JVal :=
  .obj #[("prompt_tokens", .nat 1), ("completion_tokens", .nat 4), ("total_tokens", .nat 5)]

private def chatChunk (model : String) (delta : JVal) (finish : JVal) (usage? : Option JVal := none) : JVal :=
  .obj (#[("id", .str "chatcmpl-fault"), ("object", .str "chat.completion.chunk"), ("created", .nat 0),
    ("model", .str model),
    ("choices", .arr #[.obj #[("index", .nat 0), ("delta", delta), ("finish_reason", finish)]])] ++
    (match usage? with | some u => #[("usage", u)] | none => #[]))

private def anthropicMessage (model : String) (content : Array JVal) (stop : JVal) : JVal :=
  .obj #[("id", .str "msg_fault"), ("type", .str "message"), ("role", .str "assistant"), ("model", .str model),
    ("content", .arr content), ("stop_reason", stop), ("stop_sequence", .null),
    ("usage", .obj #[("input_tokens", .nat 1), ("output_tokens", .nat 4)])]

private def textBlock (t : String) : JVal := .obj #[("type", .str "text"), ("text", .str t)]

private def outputText (t : String) : JVal :=
  .obj #[("type", .str "output_text"), ("text", .str t), ("annotations", .arr #[])]

private def responsesItem (status : String) (content : Array JVal) : JVal :=
  .obj #[("id", .str "msg_fault"), ("type", .str "message"), ("role", .str "assistant"),
    ("status", .str status), ("content", .arr content)]

private def responsesObj (model status : String) (output : Array JVal) : JVal :=
  .obj #[("id", .str "resp_fault"), ("object", .str "response"), ("status", .str status), ("model", .str model),
    ("output", .arr output),
    ("usage", .obj #[("input_tokens", .nat 1), ("output_tokens", .nat 4), ("total_tokens", .nat 5)])]

/-- The opening frames of a streamed reply, through the first text. `fault-cut` stops here. -/
def streamHead (p : Protocol) (model : String) : Array String :=
  let t := replyText
  match p with
  | .chat => #[sse none (chatChunk model (.obj #[("role", .str "assistant"), ("content", .str t)]) .null)]
  | .messages => #[
      ssev "message_start" (.obj #[("type", .str "message_start"), ("message", anthropicMessage model #[] .null)]),
      ssev "content_block_start" (.obj #[("type", .str "content_block_start"), ("index", .nat 0), ("content_block", textBlock "")]),
      ssev "content_block_delta" (.obj #[("type", .str "content_block_delta"), ("index", .nat 0),
        ("delta", .obj #[("type", .str "text_delta"), ("text", .str t)])])]
  | .responses => #[
      ssev "response.created" (.obj #[("type", .str "response.created"), ("response", responsesObj model "in_progress" #[])]),
      ssev "response.output_item.added" (.obj #[("type", .str "response.output_item.added"), ("output_index", .nat 0),
        ("item", responsesItem "in_progress" #[])]),
      ssev "response.content_part.added" (.obj #[("type", .str "response.content_part.added"), ("item_id", .str "msg_fault"),
        ("output_index", .nat 0), ("content_index", .nat 0), ("part", outputText "")]),
      ssev "response.output_text.delta" (.obj #[("type", .str "response.output_text.delta"), ("item_id", .str "msg_fault"),
        ("output_index", .nat 0), ("content_index", .nat 0), ("delta", .str t)])]

/-- The closing frames of a streamed reply. -/
def streamTail (p : Protocol) (model : String) : Array String :=
  let t := replyText
  match p with
  | .chat => #[sse none (chatChunk model (.obj #[]) (.str "stop") (some usageChat)), "data: [DONE]\n\n"]
  | .messages => #[
      ssev "content_block_stop" (.obj #[("type", .str "content_block_stop"), ("index", .nat 0)]),
      ssev "message_delta" (.obj #[("type", .str "message_delta"),
        ("delta", .obj #[("stop_reason", .str "end_turn"), ("stop_sequence", .null)]),
        ("usage", .obj #[("output_tokens", .nat 4)])]),
      ssev "message_stop" (.obj #[("type", .str "message_stop")])]
  | .responses =>
    let done := responsesItem "completed" #[outputText t]
    #[ssev "response.output_text.done" (.obj #[("type", .str "response.output_text.done"), ("item_id", .str "msg_fault"),
        ("output_index", .nat 0), ("content_index", .nat 0), ("text", .str t)]),
      ssev "response.content_part.done" (.obj #[("type", .str "response.content_part.done"), ("item_id", .str "msg_fault"),
        ("output_index", .nat 0), ("content_index", .nat 0), ("part", outputText t)]),
      ssev "response.output_item.done" (.obj #[("type", .str "response.output_item.done"), ("output_index", .nat 0), ("item", done)]),
      ssev "response.completed" (.obj #[("type", .str "response.completed"), ("response", responsesObj model "completed" #[done])])]

def completeBody (p : Protocol) (model : String) : String :=
  let t := replyText
  renderCompact <| match p with
  | .chat => .obj #[("id", .str "chatcmpl-fault"), ("object", .str "chat.completion"), ("created", .nat 0), ("model", .str model),
      ("choices", .arr #[.obj #[("index", .nat 0), ("message", .obj #[("role", .str "assistant"), ("content", .str t)]),
        ("finish_reason", .str "stop")]]), ("usage", usageChat)]
  | .messages => anthropicMessage model #[textBlock t] (.str "end_turn")
  | .responses => responsesObj model "completed" #[responsesItem "completed" #[outputText t]]

private def okReply (p : Protocol) (model : String) (stream : Bool) (delayMs : Nat := 0) : Reply :=
  if stream then
    { status := 200, contentType := "text/event-stream", delayMs, streamed := true,
      pieces := streamHead p model ++ streamTail p model }
  else { status := 200, delayMs, pieces := #[completeBody p model] }

/-- A new-api / one-api style outage: no Orb code, so only the status says "transient". -/
def unavailableBody : String :=
  renderCompact (.obj #[("error", .obj #[("message", .str "Orb fault upstream: injected 503 (no available channel)"),
    ("type", .str "fault_injected"), ("code", .str "")])])

def rateLimitBody : String :=
  renderCompact (.obj #[("error", .obj #[("message", .str "Orb fault upstream: injected rate limit"),
    ("type", .str "rate_limit_error"), ("code", .str "rate_limit_exceeded")])])

/-- The reply to one request. `callIndex` counts earlier calls for the same model (from 0). -/
def reply (path : String) (body : String) (callIndex : Nat) : Reply :=
  let req := (parse body).toOption.getD .null
  let model := (req.fieldStr? "model").getD ""
  let stream := (req.fieldBool? "stream").getD false
  match protocol? path, parseMode? model with
  | none, _ => { status := 404, pieces := #["{\"error\":{\"message\":\"unknown fault upstream path\",\"type\":\"not_found\"}}"] }
  | _, none => { status := 404, pieces := #[renderCompact (.obj #[("error", .obj #[
      ("message", .str s!"unknown fault model '{model}'"), ("type", .str "invalid_request_error"), ("code", .str "model_not_found")])])] }
  | some p, some mode =>
    match mode with
    | .ok => okReply p model stream
    | .fail503 none => { status := 503, pieces := #[unavailableBody] }
    | .fail503 (some n) => if callIndex < n then { status := 503, pieces := #[unavailableBody] } else okReply p model stream
    | .cut => { status := 200, contentType := "text/event-stream", streamed := true, pieces := streamHead p model, complete := false }
    | .stall ms => okReply p model stream ms
    | .late429 ms => { status := 429, delayMs := ms, headers := #[("Retry-After", "30")], pieces := #[rateLimitBody] }

/-- `GET /__fault/v1/models`: the fault models, for harnesses that list models first. -/
def modelsBody : String :=
  renderCompact (.obj #[("object", .str "list"), ("data", .arr (#["fault-ok", "fault-503", "fault-503x1", "fault-cut",
    "fault-stall-5000", "fault-late429-5000"].map fun id =>
      JVal.obj #[("id", .str id), ("object", .str "model"), ("owned_by", .str "orb-fault")]))])

end OrbCore.FaultUpstream
