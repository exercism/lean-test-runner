import LeanTest
import Lockbox

open LeanTest

def lockboxTests : TestSuite :=
  (TestSuite.empty "Lockbox")
  |>.addTest "Ada holds a key" (do
      return assertEqual true ((fun (_ : Lockbox.HasKey .ada) => true) Lockbox.ada_has_key)) (taskId := some 1)
  |>.addTest "Ada opened the box" (do
      return assertEqual true ((fun (_ : Lockbox.Opened .ada) => true) Lockbox.ada_opened)) (taskId := some 2)
  |>.addTest "the opener opened the box" (do
      return assertEqual true ((fun (_ : Lockbox.Opened Lockbox.opener) => true) Lockbox.opener_opened)) (taskId := some 3)

def main : IO UInt32 := do
  runTestSuitesWithExitCode [lockboxTests]
