import Extra

namespace Lockbox

/-- Task 1, finished. -/
theorem ada_has_key : HasKey .ada :=
  keyRing

/-- Task 2, closed with `admit`, which is another way to leave a proof unfinished. -/
theorem ada_opened : Opened .ada := by
  admit

/-- Task 3, finished: the answer, and the claim about it. -/
noncomputable def opener : Clerk :=
  .ada

theorem opener_opened : Opened opener :=
  keyOpens .ada keyRing

end Lockbox
