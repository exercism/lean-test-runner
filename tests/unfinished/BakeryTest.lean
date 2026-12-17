import LeanTest
import Bakery

open LeanTest

-- A concept exercise in which only tasks 1 and 4 are finished.
-- The tests of those tasks pass, and each of the other tests fails for its own reason.

def bakeryTests : TestSuite :=
  (TestSuite.empty "Bakery")
  |>.addTest "flour for three loaves" (do
      return assertEqual 1500 (Bakery.flourFor 3)) (taskId := some 1)
  |>.addTest "baking time for three loaves" (do
      return assertEqual 75 (Bakery.bakingMinutes 3)) (taskId := some 2)
  |>.addTest "a loaf as text" (do
      return assertEqual "a loaf of 500 g" (toString (Bakery.Loaf.mk 500))) (taskId := some 3)
  |>.addTest "an order of two loaves" (do
      return assertEqual "2 loaves need 1000 g of flour" (Bakery.order 2)) (taskId := some 4)
  |>.addTest "more loaves never need less flour" (do
      return assertEqual true ((fun (_ : ∀ n : Nat, Bakery.flourFor n ≤ Bakery.flourFor (n + 2)) => true) Bakery.flourFor_two_steps)) (taskId := some 5)

def main : IO UInt32 := do
  runTestSuitesWithExitCode [bakeryTests]
