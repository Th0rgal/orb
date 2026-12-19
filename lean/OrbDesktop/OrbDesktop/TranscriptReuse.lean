import OrbDesktop.State

namespace OrbDesktop
open LeanUI

/-- Resources and geometry whose changes invalidate shaped transcript rows. Image payloads
remain owned by the renderer; only their upload identity is observed here. -/
structure TranscriptRenderContext where
  sessionId : UInt64 := 0
  atlasGen : UInt64 := 0
  fonts : List (Nat × USize) := []
  theme : Theme := orbDarkTheme
  scale120 : Nat := 120
  availW : SubPx := 0
  availH : SubPx := 0
  images : List (Nat × Nat × Nat) := []
  deriving DecidableEq, Inhabited

/-- Exact inputs to transcript assembly. Composer and focus paint are deliberately absent:
those are rebuilt after row reuse. Keep this projection beside the assembly contract. -/
structure TranscriptReuseKey where
  context : TranscriptRenderContext
  screen : ScreenId
  mission : Option String
  liveData : Bool
  paneW : SubPx
  turns : List String
  streamText : String
  streamActive : Bool
  scroll : ScrollPolicyState
  history : Bool × Bool × Bool
  status : Option String
  hover : Option WidgetId
  deriving DecidableEq

/-- Retained rows belong to an open live mission, including its split view. Full repaint
is a rendering choice, not a lifecycle transition. -/
def DesktopState.retainsLiveTranscript (st : DesktopState) : Bool :=
  st.liveData && st.openMission.isSome &&
    (st.screen == .missionTranscript || st.screen == .missionSplitDiff)

def transcriptReuseKey (ctx : TranscriptRenderContext) (st : DesktopState)
    (hover : Option WidgetId) : TranscriptReuseKey :=
  { context := ctx, screen := st.screen, mission := st.openMission, liveData := st.liveData
    paneW := st.transcriptPaneWidth ctx.availW
    turns := st.liveTurns, streamText := streamedText st, streamActive := st.stream.renders > 1
    scroll := st.scroll, history := (st.historyHasMore, st.historyLoading, st.historyLoadError)
    status := st.selectedCard.map (·.status), hover }

end OrbDesktop
