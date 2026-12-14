import LeanUI.Json
import LeanUI.Defs
import OrbDesktop.EmbeddedSidebar
import OrbDesktop.WpeSidebar

/-!
# Search / Quick-Jump palette for `--leanui-wpe` (P3 of docs/ui/leanui-wpe.md)

The GTK shell's native palette (`linux_shell/gtk_leanui_palette*.c`) ported to Lean: Ctrl/Super+
Shift+F opens it over the whole window, typing queries orb-locald's `native_chrome_palette_query`
(through the page's Tauri bridge, as the sidebar's rows), the keys and the mouse select and open an
item the way `on_key_press` / `on_press` / `on_scroll` do, and it is drawn by `EmbeddedSidebar`'s
`buildPaletteChrome`, as an overlay on the window's scene.
-/
namespace OrbDesktop.WpePalette

open LeanUI

/-- Items asked of orb-locald, as `ORB_PALETTE_MAX_ITEMS`. -/
def maxItems : Nat := 24

structure Item where
  row : PaletteRow
  target : String
  deriving Repr, BEq

structure Model where
  isOpen : Bool := false
  query : String := ""
  items : Array Item := #[]
  selected : Nat := 0
  selectedAll : Bool := false
  preedit : String := ""
  imeCaret : ImeCaret := {}
  /-- Generation of the newest query sent, and of the answer shown. -/
  gen : Nat := 0
  applied : Nat := 0
  /-- Enter pressed before the answer to the newest query arrived. -/
  pendingEnter : Bool := false
  /-- Item hit regions (device pixels) and the card's, from the last paint. -/
  hits : Array (Nat × Rect) := #[]
  card : Option Rect := none
  /-- Wheel travel not yet turned into selection steps (SubPx), as `scroll_acc`. -/
  scrollAcc : Int := 0
  deriving Inhabited

/-- What a key or click asks of the window. -/
inductive Effect where
  | none
  /-- Run this page script (a query). -/
  | js (script : String)
  /-- Open an item: the sidebar's page call for `kind`/`target`. -/
  | activate (kind target : String)
  /-- Opened or closed: blur the page behind it or not, as `orb-pal-blur`. -/
  | blur (on : Bool)
  /-- Copy `text` to the clipboard (and optionally run `script`, e.g. on Cut). -/
  | copy (text : String) (script : String := "")
  /-- Paste clipboard text into the palette search field. -/
  | paste
  deriving Repr, BEq

/-- The query script: orb-locald's ranked items come back as `{command: "__leanui_palette"}`. -/
def jsQuery (m : Model) : String :=
  s!"window.__TAURI__&&window.__TAURI__.core.invoke('native_chrome_palette_query',\{query:{WpeSidebar.lit m.query},limit:{maxItems}})" ++
  s!".then(r=>window.webkit.messageHandlers.orbNative.postMessage(\{command:'__leanui_palette',result:\{gen:{m.gen},items:(r&&r.items)||[]}}))" ++
  ".catch(()=>{});'ok'"

def jsBlur (on : Bool) : String :=
  s!"document.documentElement.classList.{if on then "add" else "remove"}('orb-pal-blur');'ok'"

/-- A new query generation (`orb_pal_query`). -/
def requery (m : Model) : Model × Effect :=
  let m := { m with gen := m.gen + 1, pendingEnter := false }
  (m, .js (jsQuery m))

def openPalette (m : Model) : Model × Effect :=
  let (m, q) := requery { m with isOpen := true, query := "", preedit := "", imeCaret := {}, items := #[], selected := 0, selectedAll := false,
                                 hits := #[], card := none }
  (m, q)

def close (m : Model) : Model :=
  { m with isOpen := false, preedit := "", imeCaret := {}, items := #[], pendingEnter := false, selectedAll := false, hits := #[], card := none,
           gen := m.gen + 1, applied := m.gen + 1 }

def activate (m : Model) (i : Nat) : Model × Effect :=
  match m.items[i]? with
  | some it => if it.target.isEmpty then (close m, .blur false) else (close m, .activate it.row.kind it.target)
  | none => (m, .none)

def onIme (m : Model) (before after : Nat) (commit pre : String) (cb ce : Int) : Model × Effect × Bool :=
  if !m.isOpen then (m, .none, false) else
  let clean := String.ofList (commit.toList.filter fun c => c.toNat ≥ 0x20 && c.toNat != 0x7f)
  let base := if m.selectedAll && !clean.isEmpty then "" else if m.selectedAll || before + after == 0 then m.query else
    (deleteImeSurrounding m.query m.query.length before after).text
  let query := if clean.isEmpty then base else ((base ++ clean).take 256).toString
  let caret := ImeCaret.fromBytes pre cb ce
  let next := { m with query, selectedAll := m.selectedAll && clean.isEmpty, preedit := pre, imeCaret := caret }
  let (next, effect) := if query != m.query then requery next else (next, .none)
  (next, effect, query != m.query || next.selectedAll != m.selectedAll || m.preedit != pre || m.imeCaret != caret)

def onText (m : Model) (text : String) : Model × Effect :=
  let (next, effect, _) := onIme m 0 0 text "" 0 0
  (next, effect)

/-- `orb_leanui_palette_key` for a key press (LeanUI mods: shift 1, ctrl 2, alt 4, logo 8). Returns
    whether the palette took the key; while open it takes every key. Characters arrive separately
    as text (`onText`). -/
def onKey (m : Model) (sym mods : UInt32) (isRepeat : Bool := false) : Model × Effect × Bool := Id.run do
  let shift := mods &&& 1 != 0
  let primary := (mods &&& 2 != 0 || mods &&& 8 != 0) && mods &&& 4 == 0
  let exclusivePrimary := primary && !shift
  let lower := if 0x41 ≤ sym && sym ≤ 0x5a then sym + 0x20 else sym
  if primary && shift && lower == 0x66 then  -- f
    -- Held down, the shortcut repeats: only its first press toggles.
    if isRepeat then return (m, .none, m.isOpen)
    if m.isOpen then return (close m, .blur false, true)
    let (m, q) := openPalette m
    return (m, q, true)  -- the window adds the blur
  if !m.isOpen then return (m, .none, false)
  if !m.preedit.isEmpty && (sym == 0xff1b || sym == 0xff08) then
    return ({ m with preedit := "", imeCaret := {} }, .none, true)
  let count := m.items.size
  match sym with
  | 0xff1b => return (close m, .blur false, true)  -- Escape
  | 0xff0d | 0xff8d =>  -- Return, KP_Enter
    if m.applied != m.gen then return ({ m with pendingEnter := true }, .none, true)
    let (m, e) := activate m m.selected
    return (m, e, true)
  | 0xff52 | 0xff97 | 0xff54 | 0xff99 =>  -- Up, KP_Up, Down, KP_Down
    let up := sym == 0xff52 || sym == 0xff97
    let sel := if count == 0 then m.selected else (m.selected + (if up then count - 1 else 1)) % count
    return ({ m with selected := sel, pendingEnter := false }, .none, true)
  | 0xff50 | 0xff57 =>  -- Home, End
    let sel := if count == 0 then m.selected else if sym == 0xff50 then 0 else count - 1
    return ({ m with selected := sel, pendingEnter := false }, .none, true)
  | 0xff51 | 0xff53 => return ({ m with selectedAll := false }, .none, true)  -- Left, Right
  | _ => pure ()
  if exclusivePrimary && lower == 0x61 then  -- a
    return ({ m with selectedAll := !m.query.isEmpty }, .none, true)
  if exclusivePrimary && lower == 0x63 then  -- c
    return (m, if m.query.isEmpty then .none else .copy m.query, true)
  if exclusivePrimary && lower == 0x78 then  -- x
    if m.query.isEmpty then return (m, .none, true)
    let old := m.query
    let (m', qEff) := requery { m with query := "", selectedAll := false }
    let script := match qEff with | .js s => s | _ => ""
    return (m', .copy old script, true)
  if exclusivePrimary && lower == 0x76 then  -- v
    return (m, .paste, true)
  if sym == 0xff08 || (m.selectedAll && sym == 0xffff) || (exclusivePrimary && lower == 0x75) then  -- BackSpace, Delete, u
    let q := if primary || m.selectedAll then "" else String.ofList (m.query.toList.dropLast)
    let (m, e) := requery { m with query := q, selectedAll := false }
    return (m, e, true)
  return (m, .none, true)

/-- `on_press`: an item opens; outside the card closes. Device pixels. -/
def onPress (m : Model) (x y : Int) : Model × Effect :=
  match m.hits.find? (fun (_, r) => r.contains x y) with
  | some (i, _) => activate m i
  | none => if m.card.any (·.contains x y) then (m, .none) else (close m, .blur false)

/-- Wheel travel per selection step: one notch (10 px, in LeanUI's SubPx of 1/64 px). -/
def scrollStep : Int := 640

/-- `on_scroll`: wheel travel accumulates and moves the selection one item per notch, clamped;
    small touchpad deltas add up instead of each moving a row. -/
def onScroll (m : Model) (dy : Int) : Model :=
  if m.items.isEmpty || dy == 0 then m else
    let acc := m.scrollAcc + dy
    let steps := acc.tdiv scrollStep  -- toward zero, as `(int)scroll_acc`
    if steps == 0 then { m with scrollAcc := acc } else
      let next : Int := (m.selected : Int) + steps
      { m with selected := (max 0 (min next ((m.items.size : Int) - 1))).toNat, pendingEnter := false,
               scrollAcc := acc - steps * scrollStep }

/-- The answer to a query: shown only for the newest generation. Returns the model and whether a
    pending Enter now opens the first item. -/
def applyResult (m : Model) (result : Json) : Model × Effect := Id.run do
  let gen := (result.getObjValAs? Nat "gen").toOption.getD 0
  if !m.isOpen || gen != m.gen then return (m, .none)
  let arr := (result.getObjValAs? (Array Json) "items").toOption.getD #[]
  let str (j : Json) (k : String) : String := (j.getObjValAs? String k).toOption.getD ""
  let items := (arr.extract 0 maxItems).mapIdx fun i j =>
    { row := { widgetId := i, itemId := str j "id", kind := str j "kind", title := str j "title",
               subtitle := str j "subtitle", status := str j "status", shortcut := str j "shortcut",
               color := str j "color" },
      target := str j "target" : Item }
  let m := { m with items, applied := gen, selected := 0 }
  if m.pendingEnter && !items.isEmpty then return activate m 0
  return (m, .none)

/-- The paint request for a window of `w`×`h` logical pixels. -/
def request (m : Model) (w h : Nat) (light : Bool) : PaletteRequest :=
  { width := w, height := h, scale := 1, light, selectedIdx := m.selected, query := m.query,
    items := (m.items.map (·.row)).toList, selectedAll := m.selectedAll, preedit := m.preedit, imeCaret := m.imeCaret }

/-- Records the item and card hit regions of a painted palette scene (device pixels). -/
def applyHits (m : Model) (scene : SceneOutput) : Model :=
  let hits := scene.hitRegionsDev.filterMap fun (id, r) =>
    if id < paletteCardHitId && id < m.items.size then some (id, r) else none
  let card := (scene.hitRegionsDev.find? (·.1 == paletteCardHitId)).map (·.2)
  { m with hits := hits.toArray, card }

/-- Keys, clicks, the wheel and answers behave as the GTK palette's. -/
def selfTest : IO Unit := do
  let check (c : Bool) (msg : String) : IO Unit := unless c do throw (IO.userError s!"wpe palette: {msg}")
  let (m, e, took) := onKey {} 0x46 (1 ||| 2)  -- Ctrl+Shift+F
  check (took && m.isOpen && m.gen == 1) "Ctrl+Shift+F opens"
  check (match e with | .js s => (s.splitOn "native_chrome_palette_query").length == 2 | _ => false) "opening queries"
  let (mr, _, _) := onKey m 0x46 (1 ||| 2) (isRepeat := true)
  check (mr.isOpen && mr.gen == m.gen) "a repeated shortcut does not toggle"
  let (_, _, tookPlain) := onKey {} 0x66 0
  check (!tookPlain) "closed, keys go to the page"
  let (m, _, tookN) := onKey m 0x6e 0  -- n: the key is taken, its character comes as text
  check (tookN && m.query.isEmpty) "a character key alone does not type"
  let (m, _) := onText m "n"
  let (m, _) := onText m "你"  -- any layout or IME: the runtime's UTF-8
  let (m, _) := onText m "\x07"  -- control characters are dropped
  check (m.query == "n你" && m.gen == 3) s!"typing appends ({m.query})"
  let (m, _, _) := onKey m 0xff08 0
  check (m.query == "n" && m.gen == 4) "BackSpace drops one character"
  let (m, _, _) := onKey m 0xff0d 0
  check m.pendingEnter "Enter before the answer waits for it"
  let res := Json.mkObj [("gen", .num ⟨4, 0⟩), ("items", .arr #[
    Json.mkObj [("id", .str "m:1"), ("kind", .str "mission"), ("title", .str "One"), ("target", .str "m:1")],
    Json.mkObj [("id", .str "nav:inbox"), ("kind", .str "nav"), ("title", .str "Inbox"), ("target", .str "inbox")]])]
  let (stale, se) := applyResult m (Json.mkObj [("gen", .num ⟨3, 0⟩), ("items", .arr #[])])
  check (se == .none && stale.items.isEmpty) "an older answer is ignored"
  let (m2, e2) := applyResult m res
  check (e2 == .activate "mission" "m:1" && !m2.isOpen) "the pending Enter opens the first item"
  let (m3, _) := applyResult { m with pendingEnter := false } res
  let (m3, _, _) := onKey m3 0xff54 0
  check (m3.selected == 1) "Down moves"
  let (m3, _, _) := onKey m3 0xff54 0
  check (m3.selected == 0) "Down wraps"
  let (m3, _, _) := onKey m3 0xff52 0
  check (m3.selected == 1) "Up wraps"
  check ((onScroll m3 (-scrollStep)).selected == 0 && (onScroll m3 scrollStep).selected == 1) "the wheel clamps"
  check ((onScroll (onScroll m3 (-320)) (-320)).selected == 0 && (onScroll m3 (-320)).selected == 1)
    "small wheel deltas accumulate"
  let (m4, _, _) := onKey m3 0x61 2  -- Ctrl+A
  check m4.selectedAll "Ctrl+A selects the query"
  let (_, ec, _) := onKey m4 0x63 2  -- Ctrl+C
  check (ec == .copy "n") "Ctrl+C copies the query"
  let (mx, ex, _) := onKey m4 0x78 8  -- Super+X
  check (mx.query.isEmpty && !mx.selectedAll && match ex with | .copy "n" s => !s.isEmpty | _ => false)
    "Super+X cuts the query and requeries"
  let (_, ev, _) := onKey mx 0x76 2  -- Ctrl+V
  check (ev == .paste) "Ctrl+V requests clipboard paste"
  let (m4, _) := onText m4 "x"  -- typing replaces it
  check (m4.query == "x" && !m4.selectedAll) "typing replaces a selected query"
  let hm : Model := { m3 with hits := #[(0, ⟨10, 10, 100, 20⟩), (1, ⟨10, 30, 100, 20⟩)], card := some ⟨0, 0, 200, 100⟩ }
  check ((onPress hm 20 35).2 == .activate "nav" "inbox") "clicking an item opens it"
  check ((onPress hm 150 80).1.isOpen) "clicking the card stays open"
  check (!(onPress hm 300 300).1.isOpen) "clicking outside closes"
  let (m5, e5, _) := onKey m3 0xff1b 0
  check (!m5.isOpen && e5 == .blur false) "Escape closes"
  let mp : Model := { m3 with preedit := "'" }
  let (mpCancel, _, _) := onKey mp 0xff1b 0
  check (mpCancel.isOpen && mpCancel.preedit.isEmpty && mpCancel.query == m3.query) "Escape cancels active dead-key preedit before closing"
  let (mpCommit, _) := onText mp "é"
  check (mpCommit.preedit.isEmpty && mpCommit.query == m3.query ++ "é") "committing accent clears preedit and appends"

end OrbDesktop.WpePalette
