import Lake
open System Lake DSL

package «orb-node» where
  version := v!"1.3.0"
  leanOptions := #[
    ⟨`autoImplicit, false⟩,
    ⟨`warningAsError, true⟩
  ]

require «orb-spec» from ".."
require «orb-net-leaf» from "../OrbNetLeaf"
require «orb-bin» from "../OrbBin"

target orb_node_posix_o pkg : FilePath := do
  let oFile := pkg.buildDir / "c" / "orb_node_posix.o"
  let srcJob ← inputTextFile <| pkg.dir / "c" / "orb_node_posix.c"
  let readyJob ← inputTextFile <| pkg.dir / "c" / "spawn_ready.h"
  let srcJob := srcJob.zipWith (fun src _ => src) readyJob
  let waitJob ← inputTextFile <| pkg.dir / "c" / "socket_wait.h"
  let srcJob := srcJob.zipWith (fun src _ => src) waitJob
  let identityJob ← inputTextFile <| pkg.dir / "c" / "development_identity.h"
  let srcJob := srcJob.zipWith (fun src _ => src) identityJob
  let leanIncludeDir ← getLeanIncludeDir
  buildO oFile srcJob #["-I", leanIncludeDir.toString] #["-std=gnu11", "-O3", "-fPIC", "-Wall", "-Wextra", "-Werror"] ((← IO.getEnv "LEAN_CC").getD "cc")

extern_lib liborb_node_posix pkg := do
  let shimO ← orb_node_posix_o.fetch
  let name := nameToStaticLib "orb_node_posix"
  buildStaticLib (pkg.staticLibDir / name) #[shimO]

@[default_target]
lean_lib «OrbNode» where
  roots := #[`OrbNode]
  precompileModules := false

@[default_target]
lean_exe «orb-node» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  exeName := "sandboxed-node"
  root := `OrbNode.CliMain
  supportInterpreter := false

-- Lake selects the last matching library. Only the test driver gets -O0.
-- Its imports still use the same optimized objects as sandboxed-node.
lean_lib «OrbNodeTests» where
  roots := #[]
  globs := #[.one `OrbNode.SelfTest]
  moreLeancArgs := #["-O0"]

@[default_target]
lean_exe «orb-node-test» where
  moreLeancArgs := #["-O0"]
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbNode.SelfTest
  supportInterpreter := false

lean_exe «orb-node-spawn-cleanup-test» where
  moreLinkArgs := if System.Platform.isOSX then #["-lssl", "-lcrypto"] else #["-lssl", "-lcrypto", "-lutil", "-ldl"]
  root := `OrbNode.SpawnCleanupTest
  supportInterpreter := false
