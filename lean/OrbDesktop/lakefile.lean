import Lake
open System Lake DSL

package «orb-desktop-native» where
  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`warningAsError, true⟩]
  moreLinkArgs := #["-lwayland-client", "-lxkbcommon", "-lfreetype", "-lharfbuzz", "-lfontconfig", "-ldl"]

require «orb-spec» from ".."
require «lean-ui» from git
  "https://github.com/Th0rgal/lean-ui.git" @ "6bddb6de86c825559de4679a2ca01a2ca634107d" / "lean"

@[default_target]
lean_lib «OrbDesktop» where
  roots := #[`OrbDesktop.State, `OrbDesktop.Core, `OrbDesktop.Voice, `OrbDesktop.Chrome, `OrbDesktop.Screens, `OrbDesktop.EmbeddedSidebar, `OrbDesktop.RepaintCheck, `OrbDesktop.WpeSidebar, `OrbDesktop.WpePalette, `OrbDesktop.PageWatchdog, `OrbDesktop.WpeShell, `OrbDesktop.BenchWebView, `OrbDesktop.Main]
  precompileModules := false

/-- Proof shards and replayed-event checks. Built by `scripts/build_orb_bins.sh` with the binary. -/
lean_lib «OrbDesktopSpec» where
  roots := #[`OrbDesktop.Spec.ComposerDamage, `OrbDesktop.Spec.StreamDamage, `OrbDesktop.Spec.ChromeGeometry, `OrbDesktop.Spec.RasterParity, `OrbDesktop.Spec.InputU6, `OrbDesktop.Spec.WpeSelectionScroll]
  precompileModules := false

lean_exe «orb-desktop-native» where
  root := `OrbDesktop.Main
  supportInterpreter := false
