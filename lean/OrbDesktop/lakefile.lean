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

target lean_ui_wayland_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_wayland.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_wayland.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_text_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_text.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_text.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  -- FreeType and HarfBuzz keep their headers in a subdirectory; Nix sets
  -- LEANUI_TEXT_CFLAGS to its store paths, other hosts use the system ones.
  let textFlags : Array String :=
    match (← IO.getEnv "LEANUI_TEXT_CFLAGS") with
    | some f => ((f.splitOn " ").filter (· ≠ "")).toArray
    | none => #["-I/usr/include/freetype2", "-I/usr/include/harfbuzz"]
  buildO oFile srcJob (#["-I", leanIncludeDir.toString, "-I", cDir.toString] ++ textFlags) #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_vulkan_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_vulkan.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_vulkan.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-ffp-contract=off", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_vk_bridge_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_vk_bridge.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_vk_bridge.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_sidebar_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_sidebar.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_sidebar.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_webview_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_webview.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_webview.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_webview_ipc_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_webview_ipc.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_webview_ipc.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

target lean_ui_webview_spawn_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "lean_ui_webview_spawn.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "lean_ui_webview_spawn.c"
  let leanIncludeDir ← getLeanIncludeDir
  let cDir := pkg.dir / "c"
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", cDir.toString] #["-std=gnu11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liblean_ui_c pkg := do
  let wlO ← lean_ui_wayland_o.fetch
  let txO ← lean_ui_text_o.fetch
  let vkO ← lean_ui_vulkan_o.fetch
  let vkBridgeO ← lean_ui_vk_bridge_o.fetch
  let sidebarO ← lean_ui_sidebar_o.fetch
  let webviewO ← lean_ui_webview_o.fetch
  let webviewIpcO ← lean_ui_webview_ipc_o.fetch
  let webviewSpawnO ← lean_ui_webview_spawn_o.fetch
  buildStaticLib (pkg.staticLibDir / nameToStaticLib "lean_ui_c") #[wlO, txO, vkO, vkBridgeO, sidebarO, webviewO, webviewIpcO, webviewSpawnO]

lean_exe «orb-desktop-native» where
  root := `OrbDesktop.Main
  supportInterpreter := false
