import Lake
open System Lake DSL

package «orb-desktop-native» where
  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`warningAsError, true⟩]
  moreLinkArgs := #["-lwayland-client", "-lxkbcommon", "-lfreetype", "-lharfbuzz", "-lfontconfig", "-ldl"]

require «orb-spec» from ".."
require «lean-ui» from git
  "https://github.com/lfglabs-dev/lean-ui.git" @ "a842e33e50e37de1d7b939a5e8cee4bc06bd85a3" / "lean"

@[default_target]
lean_lib «OrbDesktop» where
  roots := #[`OrbDesktop.State, `OrbDesktop.Core, `OrbDesktop.Voice, `OrbDesktop.Chrome, `OrbDesktop.Screens, `OrbDesktop.TranscriptReuse, `OrbDesktop.EmbeddedSidebar, `OrbDesktop.RepaintCheck, `OrbDesktop.WpeSidebar, `OrbDesktop.WpePalette, `OrbDesktop.PageWatchdog, `OrbDesktop.WpeShell, `OrbDesktop.BenchWebView, `OrbDesktop.Main]
  precompileModules := false

/-- Proof shards and replayed-event checks. Built by `scripts/build_orb_bins.sh` with the binary. -/
lean_lib «OrbDesktopSpec» where
  roots := #[`OrbDesktop.Spec.ComposerDamage, `OrbDesktop.Spec.StreamDamage, `OrbDesktop.Spec.ChromeGeometry, `OrbDesktop.Spec.RasterParity, `OrbDesktop.Spec.InputU6, `OrbDesktop.Spec.WpeSelectionScroll]
  precompileModules := false

lean_exe «orb-desktop-native» where
  root := `OrbDesktop.Main
  supportInterpreter := false
