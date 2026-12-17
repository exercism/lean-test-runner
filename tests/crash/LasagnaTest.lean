import LeanTest
import Lasagna

open LeanTest

-- The second test overflows the stack, which stops the process it runs in.
-- It is reported as an error, and the test after it still runs.

def lasagnaTests : TestSuite :=
  (TestSuite.empty "Lasagna")
  |>.addTest "Expected oven time in minutes" (do
      return assertEqual 40 Lasagna.expectedMinutesInOven) (taskId := some 1)
  |>.addTest "Remaining oven time in minutes" (do
      return assertEqual 10 (Lasagna.remainingMinutesInOven 30)) (taskId := some 2)
  |>.addTest "Preparation time in minutes" (do
      return assertEqual 4 (Lasagna.preparationTimeInMinutes 2)) (taskId := some 3)

def main : IO UInt32 := do
  runTestSuitesWithExitCode [lasagnaTests]
