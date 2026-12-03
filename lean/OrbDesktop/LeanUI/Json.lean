/-!
# A small JSON value, parser and printer for LeanUI

`Lean.Data.Json` would do, but importing any module of the `Lean` package makes the compiled
`main` initialize the whole Lean library at startup: about 45 MB more RSS for every mode of
`orb-desktop-native`, over the desktop's memory budget (LeanUI parity). This covers what the web
view bridge needs: RFC 8259 values (numbers as an integer mantissa and a decimal exponent), with
`\uXXXX` escapes and surrogate pairs, and the accessors `Lean.Json` offers under the same names.
-/
namespace LeanUI

/-- `mantissa / 10 ^ exponent`. -/
structure JsonNumber where
  mantissa : Int
  exponent : Nat := 0
  deriving BEq, Repr, Inhabited

instance : ToString JsonNumber where
  toString n :=
    if n.exponent == 0 then toString n.mantissa else
      let sign := if n.mantissa < 0 then "-" else ""
      let digits := toString n.mantissa.natAbs
      let digits := String.ofList (List.replicate (n.exponent + 1 - min (n.exponent + 1) digits.length) '0') ++ digits
      let cut := digits.length - n.exponent
      sign ++ (digits.take cut).toString ++ "." ++ (digits.drop cut).toString

inductive Json where
  | null
  | bool (b : Bool)
  | num (n : JsonNumber)
  | str (s : String)
  | arr (xs : Array Json)
  | obj (kvs : Array (String × Json))
  deriving BEq, Repr, Inhabited

namespace Json

def mkObj (kvs : List (String × Json)) : Json := .obj kvs.toArray

def isNull : Json → Bool
  | .null => true
  | _ => false

def getObjVal? (j : Json) (k : String) : Except String Json :=
  match j with
  | .obj kvs => match kvs.find? (·.1 == k) with
    | some (_, v) => .ok v
    | none => .error s!"no field {k}"
  | _ => .error "not an object"

def getStr? : Json → Except String String
  | .str s => .ok s
  | _ => .error "not a string"

/-- Values a field can be read as (`Lean.Json.getObjValAs?`'s targets used here). -/
class FromJson (α : Type) where
  fromJson? : Json → Except String α

instance : FromJson Json := ⟨.ok⟩
instance : FromJson String := ⟨getStr?⟩
instance : FromJson Bool := ⟨fun | .bool b => .ok b | _ => .error "not a boolean"⟩
instance : FromJson Int := ⟨fun
  | .num n => if n.exponent == 0 then .ok n.mantissa else .error "not an integer"
  | _ => .error "not a number"⟩
instance : FromJson Nat := ⟨fun
  | .num n => if n.exponent == 0 && n.mantissa ≥ 0 then .ok n.mantissa.toNat else .error "not a natural"
  | _ => .error "not a number"⟩
instance : FromJson (Array Json) := ⟨fun | .arr xs => .ok xs | _ => .error "not an array"⟩

def getObjValAs? (j : Json) (α : Type) [FromJson α] (k : String) : Except String α :=
  j.getObjVal? k >>= FromJson.fromJson?

/-- A JSON string literal (also a valid JavaScript one): quotes, backslashes, control characters
    and the line separators U+2028/U+2029 escaped. -/
def quote (s : String) : String :=
  let hex4 (n : Nat) : String := let d := Nat.toDigits 16 n; String.ofList (List.replicate (4 - d.length) '0' ++ d)
  "\"" ++ s.foldl (fun acc c =>
    match c with
    | '"' => acc ++ "\\\""
    | '\\' => acc ++ "\\\\"
    | '\n' => acc ++ "\\n"
    | '\r' => acc ++ "\\r"
    | '\t' => acc ++ "\\t"
    | c => if c.toNat < 0x20 || c.toNat == 0x2028 || c.toNat == 0x2029 then acc ++ "\\u" ++ hex4 c.toNat
           else acc.push c) "" ++ "\""

partial def compress : Json → String
  | .null => "null"
  | .bool b => if b then "true" else "false"
  | .num n => toString n
  | .str s => quote s
  | .arr xs => "[" ++ ",".intercalate (xs.map compress).toList ++ "]"
  | .obj kvs => "{" ++ ",".intercalate (kvs.map fun (k, v) => quote k ++ ":" ++ compress v).toList ++ "}"

/-! ### Parser -/

private abbrev P := StateT (List Char) (Except String)

private def peek? : P (Option Char) := return (← get).head?

private def next : P Char := do
  match ← get with
  | c :: cs => set cs; return c
  | [] => throw "unexpected end of JSON"

private partial def ws : P Unit := do
  if let some c := ← peek? then
    if c == ' ' || c == '\n' || c == '\r' || c == '\t' then discard next; ws

private def expect (s : String) : P Unit :=
  s.toList.forM fun c => do if (← next) != c then throw s!"expected {s}"

private def hexDigit (c : Char) : Except String Nat :=
  if '0' ≤ c && c ≤ '9' then .ok (c.toNat - '0'.toNat)
  else if 'a' ≤ c && c ≤ 'f' then .ok (c.toNat - 'a'.toNat + 10)
  else if 'A' ≤ c && c ≤ 'F' then .ok (c.toNat - 'A'.toNat + 10)
  else .error "bad \\u escape"

private def hex4 : P Nat := do
  let mut n := 0
  for _ in [0:4] do n := n * 16 + (← liftExcept (hexDigit (← next)))
  return n
where liftExcept {α} (e : Except String α) : P α := match e with | .ok a => pure a | .error m => throw m

private partial def stringBody (acc : String) : P String := do
  match ← next with
  | '"' => return acc
  | '\\' =>
    match ← next with
    | '"' => stringBody (acc.push '"')
    | '\\' => stringBody (acc.push '\\')
    | '/' => stringBody (acc.push '/')
    | 'b' => stringBody (acc.push (Char.ofNat 8))
    | 'f' => stringBody (acc.push (Char.ofNat 12))
    | 'n' => stringBody (acc.push '\n')
    | 'r' => stringBody (acc.push '\r')
    | 't' => stringBody (acc.push '\t')
    | 'u' =>
      let hi ← hex4
      if 0xD800 ≤ hi && hi < 0xDC00 then
        -- A surrogate pair: the low half must follow as another \u escape.
        expect "\\u"
        let lo ← hex4
        if !(0xDC00 ≤ lo && lo < 0xE000) then throw "unpaired surrogate"
        stringBody (acc.push (Char.ofNat (0x10000 + (hi - 0xD800) * 0x400 + (lo - 0xDC00))))
      else if 0xDC00 ≤ hi && hi < 0xE000 then throw "unpaired surrogate"
      else stringBody (acc.push (Char.ofNat hi))
    | c => throw s!"bad escape \\{c}"
  | c => if c.toNat < 0x20 then throw "control character in string" else stringBody (acc.push c)

private partial def digits (acc : List Char) : P (List Char) := do
  match ← peek? with
  | some c => if c.isDigit then discard next; digits (c :: acc) else return acc.reverse
  | none => return acc.reverse

/-- Largest decimal shift accepted: a value like `1e99999999999` would otherwise ask for a power
    of ten no machine holds (`Lean.Data.Json` rejects it too). Far beyond anything the UI sends. -/
def maxDecimalShift : Nat := 400

private def number : P JsonNumber := do
  let neg := (← peek?) == some '-'
  if neg then discard next
  let int ← digits []
  -- RFC 8259: `0` or a non-zero digit followed by digits; a fraction and an exponent need digits.
  if int.isEmpty || (int.length > 1 && int.head? == some '0') then throw "bad number"
  let frac ← if (← peek?) == some '.' then do
      discard next
      let f ← digits []
      if f.isEmpty then throw "bad fraction"
      pure f
    else pure []
  let mut exp : Int := 0
  if (← peek?) == some 'e' || (← peek?) == some 'E' then
    discard next
    let eneg := (← peek?) == some '-'
    if eneg || (← peek?) == some '+' then discard next
    let e ← digits []
    if e.isEmpty || e.length > 6 then throw "bad exponent"
    let ev : Int := (String.ofList e).toNat!
    exp := if eneg then -ev else ev
  if int.length + frac.length > maxDecimalShift then throw "number too long"
  let m : Int := (String.ofList (int ++ frac)).toNat!
  let m := if neg then -m else m
  -- value = m * 10^(exp - frac.length)
  let shift := exp - frac.length
  if shift.natAbs > maxDecimalShift then throw "number out of range"
  return if shift ≥ 0 then { mantissa := m * 10 ^ shift.toNat } else { mantissa := m, exponent := (-shift).toNat }

/-- Deepest nesting accepted, so a hostile message cannot exhaust the stack. -/
def maxDepth : Nat := 128

private partial def value (depth : Nat := 0) : P Json := do
  if depth > maxDepth then throw "JSON nested too deeply"
  ws
  match ← peek? with
  | some '{' =>
    discard next; ws
    if (← peek?) == some '}' then discard next; return .obj #[]
    let mut kvs : Array (String × Json) := #[]
    repeat
      ws; expect "\""
      let k ← stringBody ""
      ws; expect ":"
      let v ← value (depth + 1)
      kvs := kvs.push (k, v)
      ws
      match ← next with
      | ',' => continue
      | '}' => break
      | _ => throw "expected , or }"
    return .obj kvs
  | some '[' =>
    discard next; ws
    if (← peek?) == some ']' then discard next; return .arr #[]
    let mut xs : Array Json := #[]
    repeat
      xs := xs.push (← value (depth + 1))
      ws
      match ← next with
      | ',' => continue
      | ']' => break
      | _ => throw "expected , or ]"
    return .arr xs
  | some '"' => discard next; return .str (← stringBody "")
  | some 't' => expect "true"; return .bool true
  | some 'f' => expect "false"; return .bool false
  | some 'n' => expect "null"; return .null
  | some _ => return .num (← number)
  | none => throw "empty JSON"

def parse (s : String) : Except String Json := do
  let (j, rest) ← (do let j ← value; ws; return j).run s.toList
  if !rest.isEmpty then throw "trailing characters after JSON"
  return j

end Json

/-- Round trips and edge cases of the parser and printer. -/
def jsonSelfTest : IO Unit := do
  let check (c : Bool) (m : String) : IO Unit := unless c do throw (IO.userError s!"json: {m}")
  let src := "{\"a\": [1, -2.50, 3e2, 1.5E-3, true, null], \"s\": \"q\\\" \\\\ \\n \\u00e9 \\ud83d\\ude00\", \"o\": {}}"
  let .ok j := Json.parse src | throw (IO.userError "json: parse")
  check ((j.getObjValAs? String "s").toOption == some "q\" \\ \n é 😀") "string escapes and surrogate pair"
  check ((j.getObjVal? "a").toOption.map Json.compress == some "[1,-2.50,300,0.0015,true,null]") "numbers"
  check ((Json.parse (j.compress)).toOption == some j) "round trip"
  check (Json.quote "a\u2028b\x01" == "\"a\\u2028b\\u0001\"") "JS-safe quoting"
  check ((Json.parse "{\"a\":1} x").toOption.isNone && (Json.parse "\"\\ud800\"").toOption.isNone) "rejects bad input"
  -- RFC 8259 numbers only, bounded, and bounded nesting.
  for bad in ["01", "-01", "1.", "1.e2", "-", "1e", "+1", "1e99999999999", "1e401", "[1,]", "{\"a\":1,}"] do
    check (Json.parse bad).toOption.isNone s!"rejects {bad}"
  check ((Json.parse "[0, -0, 0.5, 1e400, 25e-1]").toOption.map Json.compress == some ("[0,0,0.5,1" ++ String.ofList (List.replicate 400 '0') ++ ",2.5]")) "valid numbers"
  check (Json.parse (String.ofList (List.replicate 200 '[') ++ String.ofList (List.replicate 200 ']'))).toOption.isNone "nesting bound"
  check (Json.parse (String.ofList (List.replicate 100 '[') ++ String.ofList (List.replicate 100 ']'))).toOption.isSome "moderate nesting"

end LeanUI
