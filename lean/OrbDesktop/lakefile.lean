import Lake
open System Lake DSL

package «orb-desktop-native» where
  leanOptions := #[⟨`autoImplicit, false⟩, ⟨`warningAsError, true⟩]
  moreLinkArgs := #["-lwayland-client", "-lxkbcommon", "-lfreetype", "-lharfbuzz", "-lfontconfig", "-ldl"]

require «orb-spec» from ".."

lean_lib «LeanUI» where
  roots := #[`LeanUI, `LeanUI.Swapchain, `OrbDesktop.State, `OrbDesktop.Core, `OrbDesktop.Voice, `OrbDesktop.Chrome, `OrbDesktop.Screens]
  precompileModules := false

/-- Proof shards and replayed-event checks. Built by `scripts/build_orb_bins.sh` with the binary. -/
lean_lib «LeanUISpec» where
  roots := #[`LeanUI.Spec.LayoutSpec, `LeanUI.Spec.DamageSpec, `LeanUI.Spec.SceneDamageSpec, `LeanUI.Spec.FocusSpec, `LeanUI.Spec.AtlasSpec, `LeanUI.Spec.SwapchainSpec, `LeanUI.Spec.MutantSuite, `OrbDesktop.Spec.ComposerDamage, `OrbDesktop.Spec.StreamDamage, `OrbDesktop.Spec.ChromeGeometry, `OrbDesktop.Spec.RasterParity, `OrbDesktop.Spec.InputU6]
  precompileModules := false

lean_lib «LeanUIRuntime» where
  roots := #[`LeanUI.FFI, `LeanUI.Json, `LeanUI.WebView, `LeanUI.Wayland, `LeanUI.Text, `LeanUI.Shaders, `LeanUI.VulkanStructs, `LeanUI.VulkanDevice, `LeanUI.VulkanSwapchain, `LeanUI.VulkanPipeline, `LeanUI.Vulkan, `LeanUI.Runtime, `LeanUI.Canary, `OrbDesktop.EmbeddedSidebar, `OrbDesktop.Core, `OrbDesktop.RepaintCheck, `OrbDesktop.WpeSidebar, `OrbDesktop.WpePalette, `OrbDesktop.WpeShell, `OrbDesktop.BenchWebView, `OrbDesktop.Main]
  precompileModules := false

-- C11 leaf shims in `c/`. Inlined inside `extern_lib` (no top-level `target` blocks) so
-- `turbo-lean` untrusted static Lake config validation accepts prebuilt `liblean_ui_c.a`.
extern_lib liblean_ui_c pkg := do
  let cDir := pkg.dir / "c"
  let leanIncludeDir ← getLeanIncludeDir
  let cc := (← IO.getEnv "LEAN_CC").getD "cc"
  let baseInc := #["-I", leanIncludeDir.toString, "-I", cDir.toString]
  let cFlags := #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"]
  let wlO ← buildO (pkg.buildDir / "c" / "lean_ui_wayland.o") (← inputTextFile <| cDir / "lean_ui_wayland.c") baseInc cFlags cc
  -- FreeType and HarfBuzz keep their headers in a subdirectory; Nix sets
  -- LEANUI_TEXT_CFLAGS to its store paths, other hosts use the system ones.
  let textFlags : Array String :=
    match (← IO.getEnv "LEANUI_TEXT_CFLAGS") with
    | some f => ((f.splitOn " ").filter (· ≠ "")).toArray
    | none => #["-I/usr/include/freetype2", "-I/usr/include/harfbuzz"]
  let txO ← buildO (pkg.buildDir / "c" / "lean_ui_text.o") (← inputTextFile <| cDir / "lean_ui_text.c") (baseInc ++ textFlags) cFlags cc
  -- The CPU rasterizer helpers must round exactly like the shader: no fused multiply-add.
  let vkO ← buildO (pkg.buildDir / "c" / "lean_ui_vulkan.o") (← inputTextFile <| cDir / "lean_ui_vulkan.c") baseInc #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-ffp-contract=off", "-fPIC"] cc
  let vkBridgeO ← buildO (pkg.buildDir / "c" / "lean_ui_vk_bridge.o") (← inputTextFile <| cDir / "lean_ui_vk_bridge.c") baseInc cFlags cc
  let webviewO ← buildO (pkg.buildDir / "c" / "lean_ui_webview.o") (← inputTextFile <| cDir / "lean_ui_webview.c") baseInc cFlags cc
  let webviewIpcO ← buildO (pkg.buildDir / "c" / "lean_ui_webview_ipc.o") (← inputTextFile <| cDir / "lean_ui_webview_ipc.c") baseInc cFlags cc
  let webviewSpawnO ← buildO (pkg.buildDir / "c" / "lean_ui_webview_spawn.o") (← inputTextFile <| cDir / "lean_ui_webview_spawn.c") baseInc cFlags cc
  buildStaticLib (pkg.staticLibDir / nameToStaticLib "lean_ui_c") #[wlO, txO, vkO, vkBridgeO, webviewO, webviewIpcO, webviewSpawnO]

lean_exe «orb-desktop-native» where
  root := `OrbDesktop.Main
  supportInterpreter := false
