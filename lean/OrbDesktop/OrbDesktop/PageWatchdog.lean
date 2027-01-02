/-!
# Page watchdog (docs/ui/page-hang-watchdog.md)

The web page reports its own stalls, but a script that never returns also stops that reporter, so
a hung page used to look like a frozen, silent window: stale sidebar, dead menu actions. The shell
asks the page to answer a ping while the window is in use and shows a native notice once a ping
goes unanswered for `hangAfterMs`. The notice goes away on its own when an answer arrives.

Pings ride on wakes the window already has (input, page frames, messages); only an unanswered
ping adds a timer, so an idle window still costs nothing. The monotonic clock does not advance
during suspend, so a laptop lid close is not a hang.
-/
namespace OrbDesktop.PageWatchdog

/-- At most one ping per `pingEveryMs` while the window is in use. -/
def pingEveryMs : Nat := 2000
/-- An unanswered ping this old means the page is not running scripts. -/
def hangAfterMs : Nat := 8000
/-- How often the shell wakes to check an unanswered ping. -/
def checkEveryMs : Nat := 1000

structure Model where
  /-- When the unanswered ping was sent, if one is out. -/
  sentMs : Option Nat := none
  lastAnswerMs : Nat := 0
  hung : Bool := false
  /-- When the notice appeared, for the log line on recovery. -/
  hungSinceMs : Nat := 0
  deriving Repr, BEq, Inhabited

/-- Page script that answers through the same channel the sidebar uses. -/
def pingJs : String :=
  "window.webkit.messageHandlers.orbNative.postMessage({command:'__leanui_pong'});'ok'"

/-- Send a ping on this wake? Only once the page has loaded and the window is in use. -/
def shouldPing (w : Model) (nowMs : Nat) (pageReady inUse : Bool) : Bool :=
  pageReady && inUse && w.sentMs.isNone && nowMs ≥ w.lastAnswerMs + pingEveryMs

def sent (w : Model) (nowMs : Nat) : Model := { w with sentMs := some nowMs }

/-- A compositor-hidden page can delay scripts. Discard its deadline without
    claiming a reply or dismissing an already displayed hang notice. -/
def cancelPing (w : Model) : Model := { w with sentMs := none }

/-- Mark the page hung once its ping is `hangAfterMs` old. -/
def check (w : Model) (nowMs : Nat) : Model :=
  match w.sentMs with
  | some t => if !w.hung && nowMs ≥ t + hangAfterMs then { w with hung := true, hungSinceMs := t } else w
  | none => w

/-- The page answered: scripts run again. -/
def answered (_ : Model) (nowMs : Nat) : Model := { lastAnswerMs := nowMs }

/-- A (re)loaded page drops scripts queued for the old one, so an outstanding ping is void. -/
def pageLoaded (_ : Model) (nowMs : Nat) : Model := { lastAnswerMs := nowMs }

/-- The window must wake to check an unanswered ping. -/
def needsTimer (w : Model) : Bool := w.sentMs.isSome

/-- Notice card and its Restart button, in logical pixels, centred at the top of the web pane. -/
def noticeW : Int := 380
def noticeH : Int := 44
def noticeRect (paneX paneW : Int) : Int × Int × Int × Int :=
  (paneX + max 8 ((paneW - noticeW) / 2), 12, min noticeW (max 0 (paneW - 16)), noticeH)
def buttonRect (paneX paneW : Int) : Int × Int × Int × Int :=
  let (x, y, w, h) := noticeRect paneX paneW
  (x + w - 108, y + 8, 98, h - 16)
def inRect (r : Int × Int × Int × Int) (px py : Int) : Bool :=
  let (x, y, w, h) := r
  px ≥ x && px < x + w && py ≥ y && py < y + h

/-- Replays the 10 Dec 2026 freeze: a ping sent during use, then no answer. -/
def selfTest : IO Unit := do
  let check' (c : Bool) (msg : String) : IO Unit := unless c do throw (IO.userError s!"page watchdog: {msg}")
  let w0 : Model := {}
  let paused := cancelPing (sent w0 5000)
  check' (!needsTimer paused && !(check paused 60000).hung && shouldPing paused 60000 true true)
    "repaint suspension cancels the deadline and permits a fresh ping"
  let hungBeforeHide := check (sent w0 5000) 14000
  check' ((cancelPing hungBeforeHide).hung && (cancelPing hungBeforeHide).lastAnswerMs == 0)
    "repaint suspension is not a reply"
  check' (!shouldPing w0 5000 false true) "no ping before the page has loaded"
  check' (!shouldPing w0 5000 true false) "no ping while the window is not in use"
  check' (shouldPing w0 5000 true true) "ping once loaded and in use"
  let w1 := sent w0 5000
  check' (!shouldPing w1 9000 true true) "one ping at a time"
  check' (needsTimer w1) "an unanswered ping wakes the window"
  check' (!(check w1 (5000 + hangAfterMs - 1)).hung) "a slow page is not hung yet"
  let w2 := check w1 (5000 + hangAfterMs)
  check' w2.hung "an unanswered ping marks the page hung"
  check' (check w2 60000 == w2) "checking again changes nothing"
  let w3 := answered w2 70000
  check' (!w3.hung && !needsTimer w3) "an answer clears the notice and the timer"
  check' (!shouldPing w3 71000 true true) "pings are spaced"
  check' (shouldPing w3 72000 true true) "pings resume after the interval"
  check' (!(pageLoaded w1 6000).sentMs.isSome) "a page load voids the outstanding ping"
  check' (!needsTimer w0) "an idle window has no timer"
  -- Pane at x 220, 800 wide: card 430..810, button 702..800 × 20..48.
  check' (noticeRect 220 800 == (430, 12, 380, 44)) "the card is centred in the web pane"
  check' (inRect (buttonRect 220 800) 750 30) "the Restart button is hit inside its card"
  check' (!inRect (buttonRect 220 800) 600 30) "the card's text is not the button"
  check' (!inRect (buttonRect 220 800) 100 30) "the sidebar is outside the button"

end OrbDesktop.PageWatchdog
