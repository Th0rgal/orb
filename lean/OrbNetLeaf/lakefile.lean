import Lake
open System Lake DSL

package «orb-net-leaf» where
  version := v!"0.1.0"
  leanOptions := #[
    ⟨`autoImplicit, false⟩,
    ⟨`warningAsError, true⟩
  ]

require «lean-sys» from git
  "https://github.com/lfglabs-dev/lean-sys.git" @ "09a718d9358fd8ee6ecd39b891464867589c160f"

target orb_net_leaf_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_net_leaf.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_net_leaf.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", (pkg.dir / "c").toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

target orb_net_leaf_signature_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_net_leaf_signature.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_net_leaf_signature.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

target orb_net_leaf_pty_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_net_leaf_pty.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_net_leaf_pty.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

target orb_net_leaf_wake_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_net_leaf_wake.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_net_leaf_wake.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString, "-I", (pkg.dir / "c").toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liborb_net_leaf_shim pkg := do
  let shimO ← orb_net_leaf_o.fetch
  let signatureO ← orb_net_leaf_signature_o.fetch
  let ptyO ← orb_net_leaf_pty_o.fetch
  let wakeO ← orb_net_leaf_wake_o.fetch
  let name := nameToStaticLib "orb_net_leaf_shim"
  buildStaticLib (pkg.staticLibDir / name) #[shimO, signatureO, ptyO, wakeO]

@[default_target]
lean_lib «OrbNetLeaf» where
  roots := #[`OrbNetLeaf]
  precompileModules := false

@[default_target]
lean_exe «orb-net-leaf-test» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbNetLeaf.SelfTest
  supportInterpreter := false
