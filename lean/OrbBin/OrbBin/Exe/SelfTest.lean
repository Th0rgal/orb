import OrbBin.GitWorkspaceTest
import OrbBin.SelfTest
def main : IO UInt32 := do
  OrbBin.GitWorkspaceTest.testDiffOfUnusualNames
  OrbBin.SelfTest.runAllTests
