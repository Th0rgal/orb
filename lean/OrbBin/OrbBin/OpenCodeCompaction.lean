import OrbBin.Json
import OrbBin.Sqlite

namespace OrbBin.OpenCodeCompaction

open OrbBin.Json OrbBin.Sqlite

def pauseMessage := (include_str "../../../harness/compaction/pause.txt").trimAscii.toString

/-- Wrap an OpenCode CLI invocation, including the ACP wrapper on older fleet nodes.
    The private receipt contains only the paused root session ID. Emit a typed marker
    after the child returns, overriding OpenCode 1.x's generic terminal error. -/
def withCliPauseReceipt (cmd : String) : String :=
  "(ORB_COMPACTION_RECEIPT=$(mktemp) || exit 1; export ORB_COMPACTION_RECEIPT; " ++
  "trap 'rm -f -- \"$ORB_COMPACTION_RECEIPT\"' EXIT; (" ++ cmd ++ "); orb_rc=$?; " ++
  "if [ -s \"$ORB_COMPACTION_RECEIPT\" ]; then printf '%s\\n' '{\"type\":\"orb_compaction_pause\"}'; exit 1; fi; exit \"$orb_rc\")"

/-- ACP has an explicit prompt session ID, so a child session or stale receipt
    cannot pause a different prompt. Never emit receipt contents into the transcript. -/
def hasPauseReceipt (path : System.FilePath) (sid : String) : IO Bool := do
  if sid.isEmpty || sid.length > 128 then return false
  let .ok h ← (IO.FS.Handle.mk path .read).toBaseIO | return false
  return (← h.read 129) == sid.toUTF8

/-- Preserve ordinary summaries on expansion, bounding malformed upstream output. -/
def maxSummaryChars : Nat := 65536

/-- OpenCode 1.x ACP sends the message ID for prose and the part ID for reasoning.
    Both identities are scoped to the session before reading the assistant metadata. -/
private def lookupSummary? (path : System.FilePath) (sessionId chunkId : String) (thought : Bool) :
    IO (Option String) := do
  let db ← sqliteOpenReadOnlyRaw path.toString
  if db == 0 then return none
  try
    let query := "SELECT m.id FROM message m " ++
      (if thought then "JOIN part p ON p.message_id=m.id AND p.session_id=m.session_id WHERE p.id=?2 " else "WHERE m.id=?2 ") ++
      "AND m.session_id=?1 AND json_extract(m.data,'$.role')='assistant' " ++
      "AND (json_extract(m.data,'$.summary')=1 OR json_extract(m.data,'$.agent')='compaction')"
    let .ok rows ← sqliteQueryRowsRaw db query #[sessionId, chunkId] | return none
    return rows[1]?.bind (·[0]?)
  finally
    sqliteCloseRaw db

private def dbPath? (env : Array String) : Option System.FilePath := do
  let value := fun (k : String) =>
    (env.findRev? (·.startsWith (k ++ "="))).map (fun v => (v.drop (k.length + 1)).toString)
      |>.filter (!·.isEmpty)
  let name := (value "OPENCODE_DB").getD "opencode.db"
  if name == ":memory:" then none
  else if name.startsWith "/" then some ⟨name⟩
  else
    let root ← (value "XDG_DATA_HOME").orElse fun _ => (value "HOME").map (· ++ "/.local/share")
    return (System.FilePath.mk root) / "opencode" / name

structure Summary where
  id : String
  text : String := ""
  deriving Inhabited

/-- Cache the most recent classification, so an ordinary streaming reply reads
    OpenCode metadata once per message. Only a bounded preview enters the activity row. -/
structure LegacyReader where
  path? : Option System.FilePath
  lastKey : String := ""
  lastSummary? : Option String := none
  pending? : Option Summary := none

def LegacyReader.init (env : Array String) : LegacyReader := { path? := dbPath? env }

def LegacyReader.flush (r : LegacyReader) (onLine : String → IO Unit) (completed := true) : IO LegacyReader := do
  if let some summary := r.pending? then
    let update := JVal.obj #[("sessionUpdate", .str "compaction_update"), ("compactionId", .str summary.id),
      ("status", .str (if completed then "completed" else "cancelled")),
      ("summary", .arr #[.obj #[("type", .str "text"), ("text", .str summary.text)]])]
    onLine (renderCompact (.obj #[("jsonrpc", .str "2.0"), ("method", .str "session/update"),
      ("params", .obj #[("update", update)])]))
  return { r with pending? := none }

/-- Translate the untyped OpenCode 1.x ACP chunks before they enter the transcript or goal detector.
    OpenCode 2.x already emits typed compaction events. -/
def LegacyReader.consume (r : LegacyReader) (sessionId : String) (u : JVal) (onLine : String → IO Unit) :
    IO (LegacyReader × Bool) := do
  let kind := (u.fieldStr? "sessionUpdate").getD ""
  let thought := kind == "agent_thought_chunk"
  unless thought || kind == "agent_message_chunk" do
    if kind == "tool_call" then return (← r.flush onLine, false)
    return (r, false)
  let some chunkId := (u.fieldStr? "messageId").filter (!·.isEmpty) | return (r, false)
  let some path := r.path? | return (r, false)
  if sessionId.isEmpty then return (r, false)
  let key := s!"{sessionId}/{kind}/{chunkId}"
  let summaryId? ← if key == r.lastKey then pure r.lastSummary? else lookupSummary? path sessionId chunkId thought
  let r := { r with lastKey := key, lastSummary? := summaryId? }
  let r ← if r.pending?.isSome && r.pending?.map (·.id) != summaryId? then r.flush onLine else pure r
  let some id := summaryId? | return (r, false)
  let pending := r.pending?.getD { id }
  let text := if thought then pending.text else
    let delta := ((u.fieldOrNull "content").fieldStr? "text").getD ""
    pending.text ++ (delta.take (maxSummaryChars - pending.text.length)).toString
  return ({ r with pending? := some { id, text } }, true)

end OrbBin.OpenCodeCompaction
