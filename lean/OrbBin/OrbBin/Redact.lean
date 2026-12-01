/-
  OrbBin.Redact: the one secret scrubber (`0 import Lean`). Pure; matches the `scrub_secrets`
  cases of `shared/orb-spec/fixtures/usage-telemetry.json`. Used by Core's telemetry
  (`OrbCore.TelemetryAndVoice.scrubSecrets`) and for harness stderr kept in a failed turn's error
  (`OrbBin.ClaudeControl`).
-/

namespace OrbBin.Redact


private def isAlphaNum (c : Char) : Bool :=
  ('A' ≤ c && c ≤ 'Z') || ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9')

private def isWordChar (c : Char) : Bool :=
  isAlphaNum c || c == '_'

private def isTokenBodyChar (c : Char) : Bool :=
  isAlphaNum c || c == '_' || c == '-'

private def isBearerTokenChar (c : Char) : Bool :=
  isAlphaNum c || c == '.' || c == '_' || c == '~' || c == '+' || c == '/' || c == '-' || c == '='

private def charsMatchAt (cs : Array Char) (pos : Nat) (pat : List Char) : Bool :=
  match pat with
  | [] => true
  | p :: ps =>
    if pos < cs.size && cs[pos]! == p then charsMatchAt cs (pos + 1) ps else false

private def charsMatchAtCI (cs : Array Char) (pos : Nat) (patLower : List Char) : Bool :=
  match patLower with
  | [] => true
  | p :: ps =>
    if pos < cs.size && cs[pos]!.toLower == p then charsMatchAtCI cs (pos + 1) ps else false

private def takeWhileCount (cs : Array Char) (pos : Nat) (pred : Char → Bool) : Nat := Id.run do
  let mut k := 0
  while pos + k < cs.size && pred cs[pos + k]! do
    k := k + 1
  return k

/-- Scrub PEM private keys (`-----BEGIN ... PRIVATE KEY----- ... -----END ... PRIVATE KEY-----`). -/
private def scrubPemPrivateKeys (s : String) : String := Id.run do
  let cs := s.toList.toArray
  let beginPat := "-----BEGIN ".toList
  let privPat := "PRIVATE KEY-----".toList
  let endPrefix := "-----END ".toList
  let mut out : Array Char := Array.mkEmpty cs.size
  let mut i : Nat := 0
  while i < cs.size do
    if charsMatchAt cs i beginPat then
      let mut j := i + beginPat.length
      while j < cs.size && (('A' ≤ cs[j]! && cs[j]! ≤ 'Z') || cs[j]! == ' ') do
        j := j + 1
      if charsMatchAt cs j privPat then
        let mut k := j + privPat.length
        let mut closedEnd : Option Nat := none
        while k < cs.size && closedEnd.isNone do
          if charsMatchAt cs k endPrefix then
            let mut m := k + endPrefix.length
            while m < cs.size && (('A' ≤ cs[m]! && cs[m]! ≤ 'Z') || cs[m]! == ' ') do
              m := m + 1
            if charsMatchAt cs m privPat then
              closedEnd := some (m + privPat.length)
          k := k + 1
        if let some afterEnd := closedEnd then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := afterEnd
        else
          out := out.push cs[i]!
          i := i + 1
      else
        out := out.push cs[i]!
        i := i + 1
    else
      out := out.push cs[i]!
      i := i + 1
  return String.ofList out.toList

/-- Scrub URL userinfo credentials (`://user:pass@` -> `://[REDACTED]@`). -/
private def scrubUrlCredentials (s : String) : String := Id.run do
  let cs := s.toList.toArray
  let sep := "://".toList
  let mut out : Array Char := Array.mkEmpty cs.size
  let mut i : Nat := 0
  while i < cs.size do
    if charsMatchAt cs i sep then
      let uStart := i + 3
      let uLen := takeWhileCount cs uStart (fun c => c != '/' && !c.isWhitespace && c != ':' && c != '@')
      if uLen > 0 && uStart + uLen < cs.size && cs[uStart + uLen]! == ':' then
        let pStart := uStart + uLen + 1
        let pLen := takeWhileCount cs pStart (fun c => c != '/' && !c.isWhitespace && c != '@')
        if pLen > 0 && pStart + pLen < cs.size && cs[pStart + pLen]! == '@' then
          for rc in "://[REDACTED]@".toList do out := out.push rc
          i := pStart + pLen + 1
        else
          out := out.push cs[i]!; i := i + 1
      else
        out := out.push cs[i]!; i := i + 1
    else
      out := out.push cs[i]!; i := i + 1
  return String.ofList out.toList

private def hasSecretKeyKeyword (ident : String) : Bool :=
  let low := ident.toLower
  (low.splitOn "secret").length > 1 ||
  (low.splitOn "token").length > 1 ||
  (low.splitOn "password").length > 1 ||
  (low.splitOn "passwd").length > 1 ||
  (low.splitOn "apikey").length > 1 ||
  (low.splitOn "api_key").length > 1 ||
  (low.splitOn "privatekey").length > 1 ||
  (low.splitOn "private_key").length > 1

/-- Scrub fixed-prefix tokens (OpenAI/Anthropic `sk-`/`pk-`/`rk-`, `tl_live_`, GitHub `gh*_` / `github_pat_`,
    AWS `AKIA`, Slack `xox*-`, Google `AIza`, JWT `eyJ...`, `Bearer <tok>`, and `KEY = value` pairs). -/
def scrubSecrets (raw : String) : String := Id.run do
  let s1 := scrubUrlCredentials (scrubPemPrivateKeys raw)
  let cs := s1.toList.toArray
  let mut out : Array Char := Array.mkEmpty cs.size
  let mut i : Nat := 0
  while i < cs.size do
    let atWordBoundary := i == 0 || !isWordChar cs[i - 1]!
    if atWordBoundary then
      -- 1. JWT: eyJ<8+>.<8+>.<8+>
      if charsMatchAt cs i ['e', 'y', 'J'] then
        let l1 := takeWhileCount cs (i + 3) isTokenBodyChar
        let p1 := i + 3 + l1
        if 3 + l1 ≥ 8 && p1 < cs.size && cs[p1]! == '.' then
          let l2 := takeWhileCount cs (p1 + 1) isTokenBodyChar
          let p2 := p1 + 1 + l2
          if l2 ≥ 8 && p2 < cs.size && cs[p2]! == '.' then
            let l3 := takeWhileCount cs (p2 + 1) isTokenBodyChar
            if l3 ≥ 8 then
              for rc in "[REDACTED]".toList do out := out.push rc
              i := p2 + 1 + l3
              continue
      -- 2. sk- / pk- / rk-
      if charsMatchAt cs i ['s', 'k', '-'] || charsMatchAt cs i ['p', 'k', '-'] || charsMatchAt cs i ['r', 'k', '-'] then
        let l := takeWhileCount cs (i + 3) isTokenBodyChar
        if l ≥ 16 then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 3 + l
          continue
      -- 3. tl_live_ / tl_test_
      if charsMatchAt cs i "tl_live_".toList || charsMatchAt cs i "tl_test_".toList then
        let l := takeWhileCount cs (i + 8) isAlphaNum
        if l ≥ 8 then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 8 + l
          continue
      -- 4. ghp_ / gho_ / ghu_ / ghs_ / ghr_
      if i + 4 < cs.size && cs[i]! == 'g' && cs[i + 1]! == 'h' &&
         (cs[i + 2]! == 'p' || cs[i + 2]! == 'o' || cs[i + 2]! == 'u' || cs[i + 2]! == 's' || cs[i + 2]! == 'r') &&
         cs[i + 3]! == '_' then
        let l := takeWhileCount cs (i + 4) isAlphaNum
        if l ≥ 20 then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 4 + l
          continue
      -- 5. github_pat_
      if charsMatchAt cs i "github_pat_".toList then
        let l := takeWhileCount cs (i + 11) (fun c => isAlphaNum c || c == '_')
        if l ≥ 20 then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 11 + l
          continue
      -- 6. AKIA[0-9A-Z]{16}\b
      if charsMatchAt cs i "AKIA".toList then
        let l := takeWhileCount cs (i + 4) (fun c => ('A' ≤ c && c ≤ 'Z') || ('0' ≤ c && c ≤ '9'))
        if l == 16 && (i + 20 ≥ cs.size || !isWordChar cs[i + 20]!) then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 20
          continue
      -- 7. xox[abpr]-
      if i + 5 < cs.size && cs[i]! == 'x' && cs[i + 1]! == 'o' && cs[i + 2]! == 'x' &&
         (cs[i + 3]! == 'a' || cs[i + 3]! == 'b' || cs[i + 3]! == 'p' || cs[i + 3]! == 'r') &&
         cs[i + 4]! == '-' then
        let l := takeWhileCount cs (i + 5) (fun c => isAlphaNum c || c == '-')
        if l ≥ 10 then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 5 + l
          continue
      -- 8. AIza[0-9A-Za-z_-]{35}
      if charsMatchAt cs i "AIza".toList then
        let l := takeWhileCount cs (i + 4) isTokenBodyChar
        if l ≥ 35 then
          for rc in "[REDACTED]".toList do out := out.push rc
          i := i + 4 + 35
          continue
      -- 9. Bearer <tok>
      if charsMatchAtCI cs i "bearer".toList && i + 6 < cs.size && cs[i + 6]!.isWhitespace then
        let wsLen := takeWhileCount cs (i + 6) Char.isWhitespace
        let tokStart := i + 6 + wsLen
        let tokLen := takeWhileCount cs tokStart isBearerTokenChar
        if tokLen ≥ 16 then
          for k in [i : tokStart] do out := out.push cs[k]!
          for rc in "[REDACTED]".toList do out := out.push rc
          i := tokStart + tokLen
          continue
      -- 10. KEY['"]?\s*[:=]\s*['"]?<val{4,}>
      let kLen := takeWhileCount cs i isTokenBodyChar
      if kLen > 0 then
        let keyIdent := String.ofList (cs.extract i (i + kLen)).toList
        if hasSecretKeyKeyword keyIdent then
          let mut p := i + kLen
          if p < cs.size && (cs[p]! == '\'' || cs[p]! == '"') then p := p + 1
          p := p + takeWhileCount cs p Char.isWhitespace
          if p < cs.size && (cs[p]! == ':' || cs[p]! == '=') then
            p := p + 1
            p := p + takeWhileCount cs p Char.isWhitespace
            if p < cs.size && (cs[p]! == '\'' || cs[p]! == '"') then p := p + 1
            let vLen := takeWhileCount cs p (fun c => !c.isWhitespace && c != '\'' && c != '"')
            if vLen ≥ 4 then
              for k in [i : p] do out := out.push cs[k]!
              for rc in "[REDACTED]".toList do out := out.push rc
              i := p + vLen
              continue
    out := out.push cs[i]!
    i := i + 1
  return String.ofList out.toList


/-- The last `maxChars` characters of a harness's stderr, secrets scrubbed, starting at a line
    boundary when one falls inside the window; `""` for blank output. -/
def stderrTail (raw : String) (maxChars : Nat := 600) : String :=
  let t := (scrubSecrets raw).trimAscii.toString
  if t.length ≤ maxChars then t
  else
    let w := (t.drop (t.length - maxChars)).toString
    match w.splitOn "\n" with
    | _ :: rest@(_ :: _) => "…" ++ "\n".intercalate rest
    | _ => "…" ++ w

end OrbBin.Redact
