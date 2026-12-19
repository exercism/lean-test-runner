namespace Lockbox

inductive Clerk where
  | ada
  | bo
  deriving Repr, BEq

/-- `HasKey c` says that clerk `c` holds a key. -/
axiom HasKey : Clerk → Prop

/-- `Opened c` says that clerk `c` opened the box. -/
axiom Opened : Clerk → Prop

/-- The key ring is Ada's. -/
axiom keyRing : HasKey .ada

/-- Whoever holds a key opened the box. -/
axiom keyOpens : ∀ c, HasKey c → Opened c

end Lockbox
