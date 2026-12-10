import Lake
open System Lake DSL

package «orb-bin» where
  version := v!"1.3.0"
  leanOptions := #[
    ⟨`autoImplicit, false⟩,
    ⟨`warningAsError, true⟩
  ]

require «orb-spec» from ".."
require «lean-mesh» from "../LeanMesh"
require «orb-net-leaf» from "../OrbNetLeaf"

target orb_bin_posix_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_bin_posix.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_bin_posix.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liborb_bin_posix pkg := do
  let shimO ← orb_bin_posix_o.fetch
  let name := nameToStaticLib "orb_bin_posix"
  buildStaticLib (pkg.staticLibDir / name) #[shimO]

target orb_bin_sqlite_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_bin_sqlite.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_bin_sqlite.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liborb_bin_sqlite pkg := do
  let shimO ← orb_bin_sqlite_o.fetch
  let name := nameToStaticLib "orb_bin_sqlite"
  buildStaticLib (pkg.staticLibDir / name) #[shimO]

target orb_bin_udp_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_bin_udp.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_bin_udp.c"
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liborb_bin_udp pkg := do
  let shimO ← orb_bin_udp_o.fetch
  let name := nameToStaticLib "orb_bin_udp"
  buildStaticLib (pkg.staticLibDir / name) #[shimO]

@[default_target]
-- Files the library embeds with `include_str`. Declared as inputs inside the
-- package so turbo-lean can verify, cache and reuse the embedding modules
-- (and everything importing them) from OrbNode, OrbCore and OrbLocald.
input_dir compactionHarness where
  path := "harness/compaction"
  text := true

input_file nativeJobFile where
  path := "OrbBin/native_job_file.py"
  text := true

lean_lib «OrbBin» where
  roots := #[`OrbBin]
  precompileModules := false
  needs := #[compactionHarness, nativeJobFile]

@[default_target]
lean_exe «fido-agent-proxy» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.FidoAgentProxy
  supportInterpreter := false

@[default_target]
lean_exe «orb-privd» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.Privd
  supportInterpreter := false

@[default_target]
lean_exe «orb-sudo» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.Sudo
  supportInterpreter := false

@[default_target]
lean_exe «lean-mesh-cli» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  exeName := "lean-mesh"
  root := `OrbBin.Exe.Mesh
  supportInterpreter := false

@[default_target]
lean_exe «palomactl» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.PalomaCtl
  supportInterpreter := false

@[default_target]
lean_exe «sandboxed-mcp» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.SandboxedMcp
  supportInterpreter := false

@[default_target]
lean_exe «workspace-mcp» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.WorkspaceMcp
  supportInterpreter := false

@[default_target]
lean_exe «desktop-mcp» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.DesktopMcp
  supportInterpreter := false

@[default_target]
lean_exe «automation-manager-mcp» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.AutomationMcp
  supportInterpreter := false

@[default_target]
lean_exe «orb-bin-test» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbBin.Exe.SelfTest
  supportInterpreter := false
