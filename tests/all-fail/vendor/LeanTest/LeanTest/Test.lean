/-
Test case and test suite management.
-/

import LeanTest.Assertions
import LeanTest.Json
import LeanTest.SourceParser

namespace LeanTest

/-- A single test case -/
structure TestCase where
  description : String
  /-- The test is delayed: none of its code runs before `test ()` is called. -/
  test : Unit → IO AssertionResult
  taskId : Option Nat := none -- set for concept exercises
  deriving Inhabited

/-- A collection of tests (test suite) -/
structure TestSuite where
  name : String
  tests : List TestCase
  deriving Inhabited

namespace TestSuite

/-- Create an empty test suite -/
def empty (name : String) : TestSuite :=
  { name := name, tests := [] }

/-- Add a delayed test to the suite -/
def addLazyTest (suite : TestSuite) (description : String) (test : Unit → IO AssertionResult)
    (taskId : Option Nat := none) : TestSuite :=
  { suite with tests := suite.tests ++ [{ description := description, test := test, taskId := taskId }] }

/-- Add a test to the suite.

    A test such as `(do return assertEqual expected (f x))` would compute `f x` while the suite is
    being built, so one unfinished function would stop the program before any test has run.
    `macro_inline` copies the test into the function below before it is compiled, which delays
    the test until it is its turn to run. -/
@[macro_inline]
def addTest (suite : TestSuite) (description : String) (test : IO AssertionResult)
    (taskId : Option Nat := none) : TestSuite :=
  suite.addLazyTest description (fun _ => test) taskId

end TestSuite

/-- Per-test outcome, matching the v3 interface's `pass` / `fail` / `error`. -/
inductive TestStatus where
  | pass
  | fail
  | error
  deriving Repr, BEq

def TestStatus.toReportString : TestStatus → String
  | .pass => "pass"
  | .fail => "fail"
  | .error => "error"

/-- Result of running a test -/
structure TestResult where
  description : String
  status : TestStatus
  message : Option String -- `none` when `status = .pass`
  taskId : Option Nat
  deriving Repr

/-- Test statistics -/
structure TestStats where
  total : Nat := 0
  passed : Nat := 0
  failed : Nat := 0
  errored : Nat := 0

namespace TestStats

def empty : TestStats := {}

def addResult (stats : TestStats) (status : TestStatus) : TestStats :=
  { stats with
    total := stats.total + 1
    passed := stats.passed + (if status == .pass then 1 else 0)
    failed := stats.failed + (if status == .fail then 1 else 0)
    errored := stats.errored + (if status == .error then 1 else 0) }

end TestStats

/-- ANSI color codes for terminal output -/
def greenColor : String := "\x1b[32m"
def redColor : String := "\x1b[31m"
def yellowColor : String := "\x1b[33m"
def resetColor : String := "\x1b[0m"
def boldColor : String := "\x1b[1m"

/-- What the run knows about the test file and the solution. -/
structure RunContext where
  /-- The source of each test, by description (empty when the test file is not known). -/
  testCode : List (String × String) := []
  /-- Names used in the test file whose declarations still depend on `sorry`. -/
  unfinished : List String := []

/-- The names used in the test file whose declarations still depend on `sorry`, separated by
    spaces. A test that uses one of them is reported as failed. The first process works the names
    out (see "Declarations that depend on `sorry`" below) and hands them to its workers here. -/
def unfinishedVar : String := "LEANTEST_UNFINISHED"

/-- Set by `lake test`, and by the test runner: the path of the `lean` program. -/
def leanVar : String := "LEAN"

/-- Set in a worker process: the position of the first test it runs. -/
def workerFromVar : String := "LEANTEST_WORKER_FROM"

/-- Set in a worker process: the file to which it reports each finished test. -/
def workerLogVar : String := "LEANTEST_WORKER_LOG"

/-- Set to run every test in this process, without a worker process. -/
def noWorkerVar : String := "LEANTEST_NO_WORKER"

private def isNameChar (c : Char) : Bool :=
  c.isAlphanum || c == '_' || c == '\'' || c == '!' || c == '?'

private def startsWithChars : List Char → List Char → Bool
  | _, [] => true
  | [], _ :: _ => false
  | x :: xs, p :: ps => x == p && startsWithChars xs ps

/-- Whether `code` uses the name `name` itself, and not only a longer name that contains it. -/
def mentionsName (code : String) (name : String) : Bool :=
  go ' ' code.toList
where
  go (previous : Char) : List Char → Bool
    | [] => false
    | c :: rest =>
      (!(isNameChar previous || previous == '.')
        && startsWithChars (c :: rest) name.toList
        && endsName ((c :: rest).drop name.length))
      || go c rest
  endsName : List Char → Bool
    | [] => true
    | '.' :: c :: _ => !(c.isAlpha || c == '_')
    | c :: _ => !isNameChar c

/-!
## Declarations that depend on `sorry`

A proof is not part of the compiled program, so the test of a theorem cannot notice that its proof
is still `sorry`. A function whose `sorry` is on a path that no test takes is missed in the same
way. Lean itself knows: `#print axioms name` lists `sorryAx` for every declaration that depends on
a `sorry`, also through a lemma or a helper. So before the tests run, the first process asks Lean
about the names that the test file uses, and a test that uses an unfinished one fails without being
run.

Lean is the judge, not the text of the solution: `admit` and `stop` are other ways to write
`sorry`, and a search for the word would miss them. So Lean is asked whenever the `LEAN` variable
names it. `lake test` always sets the variable. The test runner sets it only for a solution that
the compiler reported as unfinished, so a finished solution pays nothing for it there.
Without the variable, Lean is asked only while a file of the solution has the word `sorry`.

Under `lake test` and on the test runner the same code runs, so both give the same results.
-/

private partial def skipBlockComment : Nat → List Char → List Char
  | 0, rest => rest
  | _, [] => []
  | depth, '/' :: '-' :: rest => skipBlockComment (depth + 1) rest
  | depth, '-' :: '/' :: rest => skipBlockComment (depth - 1) rest
  | depth, _ :: rest => skipBlockComment depth rest

private partial def skipStringLiteral : List Char → List Char
  | [] => []
  | '\\' :: _ :: rest => skipStringLiteral rest
  | '"' :: rest => rest
  | _ :: rest => skipStringLiteral rest

/-- The source without its comments and string literals. -/
private partial def codeOnly (source : List Char) (code : Array Char := #[]) : List Char :=
  match source with
  | [] => code.toList
  | '-' :: '-' :: rest => codeOnly (rest.dropWhile (· != '\n')) (code.push ' ')
  | '/' :: '-' :: rest => codeOnly (skipBlockComment 1 rest) (code.push ' ')
  | '\'' :: '"' :: '\'' :: rest => codeOnly rest (code.push ' ')
  | '"' :: rest => codeOnly (skipStringLiteral rest) (code.push ' ')
  | c :: rest => codeOnly rest (code.push c)

/-- Whether the code of a Lean source still has a `sorry`, outside comments and string literals. -/
def usesSorry (source : String) : Bool :=
  mentionsName (String.ofList (codeOnly source.toList)) "sorry"

/-- The names of the Lean files in the current directory, split into the test files and the
    files of the solution. `lake test` and the test runner both run the tests from the folder
    that holds them. -/
private def sourceFiles : IO (List String × List String) := do
  try
    let mut names : Array String := #[]
    for entry in (← System.FilePath.readDir ".") do
      let name := entry.fileName
      if name.endsWith ".lean" && name != "lakefile.lean" then
        names := names.push name
    return (names.qsort (· < ·)).toList.partition (·.endsWith "Test.lean")
  catch _ =>
    return ([], [])

/-- The Lean files in the current directory, other than test files, whose code still has a `sorry`. -/
def filesWithSorry : IO (List String) := do
  let (_, solutionFiles) ← sourceFiles
  solutionFiles.filterM fun name => do
    try
      return usesSorry (← IO.FS.readFile name)
    catch _ =>
      return false

/-- The source of each Lean file in the current directory, other than test files. -/
private def solutionSources : IO (List String) := do
  let (_, solutionFiles) ← sourceFiles
  solutionFiles.mapM fun (name : String) => do
    try IO.FS.readFile name
    catch _ => pure ""

private def isNameStart (c : Char) : Bool :=
  c.isAlpha || c == '_'

/-- Read one dotted name, such as `Lasagna.plan.minutes`, from the front of `chars`.
    Returns its parts and what follows it. -/
private partial def readDottedName (chars : List Char) (parts : Array String := #[]) :
    Array String × List Char :=
  match chars with
  | c :: _ =>
    if isNameStart c then
      let part := chars.takeWhile isNameChar
      let rest := chars.drop part.length
      let parts := parts.push (String.ofList part)
      match rest with
      | '.' :: d :: _ => if isNameStart d then readDottedName (rest.drop 1) parts else (parts, rest)
      | _ => (parts, rest)
    else (parts, chars)
  | [] => (parts, chars)

private partial def collectDottedNames (roots : List String) (previous : Char) (chars : List Char)
    (found : Array String) : Array String :=
  match chars with
  | [] => found
  | c :: rest =>
    if isNameStart c && !(isNameChar previous || previous == '.') then
      -- `readDottedName` takes at least `c`, and what it took ends with a character of a name.
      let (parts, after) := readDottedName chars
      let name := String.intercalate "." parts.toList
      let found :=
        if parts.size ≥ 2 && roots.contains parts[0]! && !found.contains name then found.push name
        else found
      collectDottedNames roots c after found
    else collectDottedNames roots c rest found

/-- The dotted names in `code` whose first part is one of `roots`, without repeats. -/
def dottedNames (code : String) (roots : List String) : List String :=
  (collectDottedNames roots ' ' (codeOnly code.toList) #[]).toList

/-- The first part of the name of each `namespace` that a source opens. -/
def namespaceRoots (source : String) : List String :=
  (source.splitOn "\n").filterMap fun line =>
    let chars := line.toList.dropWhile (· == ' ')
    if startsWithChars chars "namespace ".toList then
      let name := (chars.drop "namespace ".length).dropWhile (· == ' ')
      let root := name.takeWhile isNameChar
      if root.isEmpty then none else some (String.ofList root)
    else none

/-- `Lasagna.plan.minutes` gives `Lasagna.plan` and `Lasagna.plan.minutes`: the name may be a field
    of a shorter name that is a declaration. -/
private def namePrefixes (name : String) : List String :=
  let parts := name.splitOn "."
  (List.range parts.length).filterMap fun i =>
    if i ≥ 1 then some (String.intercalate "." (parts.take (i + 1))) else none

/-- What `#print axioms` said about each name in `output`: whether its declaration depends on
    `sorry`. A name that is not a declaration gets an error instead, and is left out.
    A message reads `'Name' depends on axioms: [sorryAx]`, and a long list of axioms continues on
    the next lines, which are indented. -/
private def axiomVerdicts (output : String) : List (String × Bool) :=
  let step (verdicts : List (String × Bool)) (line : String) : List (String × Bool) :=
    match line.toList with
    | '\'' :: rest =>
      let name := String.ofList (rest.takeWhile (· != '\''))
      (name, mentionsName line "sorryAx") :: verdicts
    | ' ' :: _ =>
      match verdicts with
      | (name, depends) :: others => (name, depends || mentionsName line "sorryAx") :: others
      | [] => verdicts
    | _ => verdicts
  (output.splitOn "\n").foldl step []

/-- Where `lake build` puts the compiled modules of a package, from the folder of the package. -/
private def lakeLibDir : System.FilePath := ".lake" / "build" / "lib" / "lean"

/-- Run Lean on `source`, and return what it printed. -/
private def runLean (source : String) : IO String := do
  let (handle, path) ← IO.FS.createTempFile
  let removeFile : IO Unit := do
    try IO.FS.removeFile path
    catch _ => pure ()
  try
    handle.putStr source
    handle.flush
    let lean := (← IO.getEnv leanVar).getD "lean"
    -- `lake test` and the test runner set `LEAN_PATH`. A test program that is started by hand
    -- finds the solution where lake built it.
    let env :=
      if (← IO.getEnv "LEAN_PATH").isNone && (← System.FilePath.pathExists lakeLibDir) then
        #[("LEAN_PATH", some lakeLibDir.toString)]
      else #[]
    let output ← IO.Process.output { cmd := lean, args := #[path.toString], env := env }
    removeFile
    return output.stdout
  catch e =>
    removeFile
    throw e

/-- The names used in `testSource` whose declarations in the solution still depend on `sorry`.
    Asks Lean with `#print axioms`. Returns no name when Lean could not be asked: the summary
    still reports the `sorry` then (see "`sorry` left in the solution" below). -/
def findUnfinished (testSource : String) (solutionSources : List String) : IO (List String) := do
  let roots := (solutionSources.flatMap namespaceRoots).eraseDups
  let names := dottedNames testSource roots
  if names.isEmpty then
    return []
  let candidates := (names.flatMap namePrefixes).eraseDups
  let imports := (testSource.splitOn "\n").filter fun line =>
    let chars := line.toList.dropWhile (· == ' ')
    startsWithChars chars "import ".toList && !mentionsName line "LeanTest"
  let query := String.intercalate "\n" (imports ++ candidates.map (s!"#print axioms {·}")) ++ "\n"
  let verdicts := axiomVerdicts (← try runLean query catch _ => pure "")
  -- A name is unfinished if its longest prefix that is a declaration depends on `sorry`.
  return names.filter fun name =>
    ((namePrefixes name).reverse.findSome? (fun candidate => verdicts.lookup candidate)).getD false

namespace RunContext

/-- The test file: the one named by `EXERCISM_TEST_FILE`, or else the only `…Test.lean` in the
    current directory. -/
private def testFile : IO (Option String) := do
  match (← IO.getEnv "EXERCISM_TEST_FILE") with
  | some path => return some path
  | none =>
    match (← sourceFiles).1 with
    | [name] => return some name
    | _ => return none

/-- The source of each test in the test file, by description. -/
def loadTestCode : IO (List (String × String)) := do
  match (← testFile) with
  | none => return []
  | some path => try return SourceParser.extractTestBodies (← IO.FS.readFile path) catch _ => return []

/-- Read the test file, and find the names it uses that still depend on `sorry`.
    A worker process is handed the names in `LEANTEST_UNFINISHED`. -/
def load : IO RunContext := do
  let testSource ←
    match (← testFile) with
    | none => pure ""
    | some path => try IO.FS.readFile path catch _ => pure ""
  let testCode := SourceParser.extractTestBodies testSource
  match (← IO.getEnv unfinishedVar) with
  | some names => return { testCode := testCode, unfinished := (names.splitOn " ").filter (· != "") }
  | none =>
    -- See "Declarations that depend on `sorry`" above for when Lean is asked.
    let askLean := (← IO.getEnv leanVar).isSome || !(← filesWithSorry).isEmpty
    if !askLean || testSource == "" then
      return { testCode := testCode }
    return { testCode := testCode, unfinished := ← findUnfinished testSource (← solutionSources) }

/-- The first name used by the test that still depends on `sorry`, if there is one. -/
def unfinishedName (context : RunContext) (testCase : TestCase) : Option String :=
  if context.unfinished.isEmpty then none
  else
    let code := SourceParser.lookup testCase.description context.testCode
    context.unfinished.find? (mentionsName code ·)

end RunContext

/-- Print the colored line of a test result. -/
def printResult (result : TestResult) : IO Unit := do
  match result.status with
  | .pass => IO.println s!"  {greenColor}✓{resetColor} {result.description}"
  | _ =>
    IO.println s!"  {redColor}✗{resetColor} {result.description}"
    IO.println s!"    {redColor}{result.message.getD ""}{resetColor}"

/-- Run a single test, without printing anything.
    Exceptions are caught and returned as a per-test `error`.
    A test that uses a declaration known to depend on `sorry` fails without being run. -/
def evalTest (context : RunContext) (testCase : TestCase) : IO TestResult := do
  let result (status : TestStatus) (message : Option String) : TestResult :=
    { description := testCase.description, status := status, message := message, taskId := testCase.taskId }
  match context.unfinishedName testCase with
  | some name => return result .fail (some s!"Not finished yet: `{name}` still depends on `sorry`.")
  | none =>
    try
      match (← testCase.test ()) with
      | .success => return result .pass none
      | .failure msg => return result .fail (some msg)
    catch e =>
      return result .error (some (toString e))

/-- Run a single test, printing a colored result line, and returning a structured `TestResult`.
    Exceptions are caught and returned as a per-test `error`. -/
def runTest (testCase : TestCase) (context : RunContext := {}) : IO TestResult := do
  let result ← evalTest context testCase
  printResult result
  return result

/-- Run all tests in a test suite -/
def runTestSuite (suite : TestSuite) (context : RunContext := {}) : IO (List TestResult) := do
  IO.println s!"\n{boldColor}{suite.name}{resetColor}"
  let mut results : List TestResult := []
  for testCase in suite.tests do
    let result ← runTest testCase context
    results := results ++ [result]
  return results

/-!
## Worker processes

A test that reaches a `sorry`, or that overflows the stack, stops the whole program, and nothing can
catch that. So the tests run in a worker process: the same program, started again with
`LEANTEST_WORKER_FROM` set. The worker reports each finished test to a file. When a worker stops
early, the test it was running is reported as failed, and a new worker carries on with the next test.
That is what lets the tests of the finished tasks of a concept exercise pass while the later tasks
are still `sorry`.
-/

private def escapeLine (s : String) : String :=
  String.ofList (s.toList.flatMap fun c =>
    match c with
    | '\\' => ['\\', '\\']
    | '\n' => ['\\', 'n']
    | '\r' => ['\\', 'r']
    | '\t' => ['\\', 't']
    | c => [c])

private def unescapeLine (s : String) : String :=
  String.ofList (go s.toList)
where
  go : List Char → List Char
    | [] => []
    | '\\' :: 'n' :: rest => '\n' :: go rest
    | '\\' :: 'r' :: rest => '\r' :: go rest
    | '\\' :: 't' :: rest => '\t' :: go rest
    | '\\' :: '\\' :: rest => '\\' :: go rest
    | c :: rest => c :: go rest

private def TestStatus.ofReportString? : String → Option TestStatus
  | "pass" => some .pass
  | "fail" => some .fail
  | "error" => some .error
  | _ => none

/-- Run the tests from position `first` on, in this process.
    `report` is called after each test, with the position of the test. -/
def runTestsFrom (context : RunContext) (suites : List TestSuite) (first : Nat)
    (report : Nat → TestResult → IO Unit := fun _ _ => pure ()) : IO (Array TestResult) := do
  let out ← IO.getStdout
  let mut results : Array TestResult := #[]
  let mut position := 0
  for suite in suites do
    if position ≥ first then
      IO.println s!"\n{boldColor}{suite.name}{resetColor}"
    for testCase in suite.tests do
      if position ≥ first then
        let result ← runTest testCase context
        out.flush
        report position result
        results := results.push result
      position := position + 1
  return results

/-- The worker: run the tests from position `first` on, and report each one to the file `logPath`.
    Each line is flushed, so that the report survives whatever stops the worker. -/
private def runWorker (context : RunContext) (suites : List TestSuite) (first : Nat)
    (logPath : String) : IO Unit := do
  let log ← IO.FS.Handle.mk logPath .append
  let report (position : Nat) (result : TestResult) : IO Unit := do
    log.putStrLn s!"{position}\t{result.status.toReportString}\t{escapeLine (result.message.getD "")}"
    log.flush
  let _ ← runTestsFrom context suites first report
  log.putStrLn "done"
  log.flush

/-- What a worker reported: the status and message of each test it finished, in order, and whether
    it ran to the end. -/
private def readWorkerLog (logPath : System.FilePath) (first : Nat) :
    IO (Array (TestStatus × Option String) × Bool) := do
  let mut reported : Array (TestStatus × Option String) := #[]
  let mut finished := false
  for line in (← IO.FS.lines logPath) do
    if line == "done" then
      finished := true
    else
      match line.splitOn "\t" with
      | [position, status, message] =>
        match TestStatus.ofReportString? status with
        | some status =>
          if position.toNat? == some (first + reported.size) then
            reported := reported.push (status, if status == .pass then none else some (unescapeLine message))
        | none => pure ()
      | _ => pure ()
  return (reported, finished)

private def sorryPanic : String := "INTERNAL PANIC: executed 'sorry'"

/-- The result for a test that stopped its worker, from what the worker wrote to stderr. -/
private def stoppedResult (testCase : TestCase) (stderr : List String) : TestResult :=
  if stderr.contains sorryPanic then
    { description := testCase.description, status := .fail, taskId := testCase.taskId
      message := some "Not finished yet: this test reached a `sorry`." }
  else
    let details := stderr.filter (· != "")
    let details := String.intercalate "\n" (details.drop (details.length - 10))
    { description := testCase.description, status := .error, taskId := testCase.taskId
      message := some (if details == "" then "The test stopped the program." else s!"The test stopped the program:\n{details}") }

/-- Start a worker for the tests from position `first` on and wait for it.
    Returns the lines the worker wrote to stderr, or `none` if no worker could be started. -/
private def startWorker (context : RunContext) (first : Nat) (logPath : System.FilePath) :
    IO (Option (List String)) := do
  try
    IO.FS.writeFile logPath ""
    let worker ← IO.Process.spawn {
      cmd := (← IO.appPath).toString
      env := #[(workerFromVar, some (toString first)), (workerLogVar, some logPath.toString),
               (unfinishedVar, some (String.intercalate " " context.unfinished))]
      stdout := .inherit
      stderr := .piped }
    let stderr := (String.fromUTF8? (← worker.stderr.readBinToEnd)).getD ""
    let _ ← worker.wait
    return some ((stderr.splitOn "\n").map fun line => String.ofList (line.toList.filter (· != '\r')))
  catch _ =>
    return none

/-- Run the tests from position `first` on in worker processes, starting a new worker after each
    test that stops one. If no worker can be started, the tests run in this process. -/
private partial def superviseFrom (context : RunContext) (suites : List TestSuite)
    (cases : Array TestCase) (logPath : System.FilePath) (first : Nat)
    (results : Array TestResult) : IO (Array TestResult) := do
  if first ≥ cases.size then
    return results
  (← IO.getStdout).flush
  match (← startWorker context first logPath) with
  | none => return results ++ (← runTestsFrom context suites first)
  | some stderr =>
    let (reported, finished) ← readWorkerLog logPath first
    let mut results := results
    for h : i in [0:reported.size] do
      if let some testCase := cases[first + i]? then
        results := results.push
          { description := testCase.description, status := reported[i].1, message := reported[i].2, taskId := testCase.taskId }
    let stopped := first + reported.size
    let notes := stderr.filter (fun line => line != "" && (finished || line != sorryPanic))
    unless notes.isEmpty do
      IO.eprintln (String.intercalate "\n" notes)
    match cases[stopped]? with
    | some testCase =>
      if finished then
        return results
      let result := stoppedResult testCase stderr
      printResult result
      superviseFrom context suites cases logPath (stopped + 1) (results.push result)
    | none => return results

/-- Run every test, each in a worker process when that is possible. -/
private def runTestsIsolated (context : RunContext) (suites : List TestSuite) : IO (Array TestResult) := do
  if (← IO.getEnv noWorkerVar).isSome then
    return ← runTestsFrom context suites 0
  let logPath? ←
    try
      let (_, path) ← IO.FS.createTempFile
      pure (some path)
    catch _ => pure none
  match logPath? with
  | none => runTestsFrom context suites 0
  | some logPath =>
    let cases := (suites.flatMap (·.tests)).toArray
    try
      superviseFrom context suites cases logPath 0 #[]
    finally
      try IO.FS.removeFile logPath catch _ => pure ()

/-!
## `sorry` left in the solution

When every test passed and the solution is still unfinished, the run must not end with
"ALL TESTS PASSED". That happens when a file of the solution still has a `sorry` (in a declaration
that no test uses, or because Lean could not be asked), and when a declaration that depends on
`sorry` is named by the test file outside its tests, as in a `theorem` that checks a proof.
The summary then names those files and declarations.
-/

/-- Print test summary.
    `unfinished` names the files that still use `sorry`, and `unfinishedNames` the declarations
    named by the test file that still depend on `sorry` (see above). -/
def printSummary (stats : TestStats) (unfinished : List String := [])
    (unfinishedNames : List String := []) : IO Unit := do
  IO.println ""
  IO.println s!"{boldColor}Test Summary:{resetColor}"
  IO.println s!"  Total:  {stats.total}"
  IO.println s!"  {greenColor}Passed: {stats.passed}{resetColor}"

  if stats.failed > 0 then
    IO.println s!"  {redColor}Failed: {stats.failed}{resetColor}"
  if stats.errored > 0 then
    IO.println s!"  {redColor}Errored: {stats.errored}{resetColor}"

  if stats.failed > 0 || stats.errored > 0 then
    IO.println s!"\n{redColor}FAILED{resetColor}"
  else if !unfinished.isEmpty || !unfinishedNames.isEmpty then
    IO.println s!"\n{yellowColor}NOT FINISHED{resetColor}"
  else
    IO.println s!"\n{greenColor}ALL TESTS PASSED{resetColor}"
  let allPassed := stats.failed == 0 && stats.errored == 0
  -- A failed test has already named the declaration it was waiting for.
  if allPassed then
    for name in unfinishedNames do
      IO.println s!"{yellowColor}`{name}` still depends on `sorry`.{resetColor}"
  for file in unfinished do
    IO.println s!"{yellowColor}{file} still uses `sorry`.{resetColor}"
  if !unfinished.isEmpty && allPassed then
    IO.println "Replace every `sorry` to finish the solution."

/-- Build the v3 `results.json` payload for a full run's `TestResult`s.
    `testCode` maps each test's description to its captured source.
    `results` may be empty if an exercise is compile-time only (theorem proving, etc.). -/
def buildResultsJson (results : List TestResult) (testCode : List (String × String)) : String :=
  open Json in
  let overall : TestStatus :=
    if results.all (fun t => t.status == .pass) then .pass
    else if !results.isEmpty && results.all (fun t => t.status == .error) then .error
    else .fail
  let testJson (t : TestResult) : String :=
    let code := SourceParser.lookup t.description testCode
    let fields :=
      [ s!"\"name\": {str t.description}"
      , s!"\"status\": {str t.status.toReportString}"
      , s!"\"message\": {strOrNull t.message}"
      , s!"\"test_code\": {str code}"
      ] ++ (match t.taskId with
            | none => []
            | some n => [s!"\"task_id\": {n}"])
    object fields
  let topMessage : Option String :=
    match overall with
    | .error =>
      let firstMsg := results.head?.bind (·.message)
      some (truncate (firstMsg.getD "All tests failed with an error.") 65535)
    | _ => none
  object [
    s!"\"version\": 3",
    s!"\"status\": {str overall.toReportString}",
    s!"\"message\": {strOrNull topMessage}",
    s!"\"tests\": {array (results.map testJson)}"
  ]

/-- If the runner set `EXERCISM_OUTPUT_DIR`, write `results.json` there.
    `testCode` maps each test's description to its captured source.
    Silently does nothing when `EXERCISM_OUTPUT_DIR` is unset. -/
def writeResultsWith (results : List TestResult) (testCode : List (String × String)) : IO Unit := do
  match (← IO.getEnv "EXERCISM_OUTPUT_DIR") with
  | none => pure ()
  | some outputDir =>
    IO.FS.createDirAll outputDir
    IO.FS.writeFile s!"{outputDir}/results.json" (buildResultsJson results testCode)

/-- If the runner set `EXERCISM_OUTPUT_DIR`, write `results.json` there.
    Reads `EXERCISM_TEST_FILE` (if set) to source `test_code` from the test file.
    Silently does nothing when `EXERCISM_OUTPUT_DIR` is unset. -/
def writeResultsIfRequested (results : List TestResult) : IO Unit := do
  writeResultsWith results (← RunContext.loadTestCode)

/-- Run the test suites as `runTestSuites` does. Also returns whether the solution is finished:
    no file of it has a `sorry`, and no declaration named by the test file depends on one. -/
private def runTestSuitesChecked (suites : List TestSuite) : IO (List TestResult × Bool) := do
  let context ← RunContext.load
  if let (some first, some logPath) := (← IO.getEnv workerFromVar, ← IO.getEnv workerLogVar) then
    runWorker context suites (first.toNat?.getD 0) logPath
    return ([], true)

  let allResults := (← runTestsIsolated context suites).toList
  let stats := allResults.foldl (fun s r => s.addResult r.status) TestStats.empty
  let unfinishedFiles ← filesWithSorry
  printSummary stats unfinishedFiles context.unfinished
  writeResultsWith allResults context.testCode
  return (allResults, unfinishedFiles.isEmpty && context.unfinished.isEmpty)

/-- Run multiple test suites, print a summary.
    If the proper env vars are set, write `results.json`.
    In a worker process (see "Worker processes" above), run the tests the worker was asked for
    and report them to the process that started it. -/
def runTestSuites (suites : List TestSuite) : IO (List TestResult) := do
  return (← runTestSuitesChecked suites).1

/-- Run multiple test suites and return exit code
    (0 = all passed, 1 = some failed/errored, or the solution is not finished) -/
def runTestSuitesWithExitCode (suites : List TestSuite) : IO UInt32 := do
  let (results, finished) ← runTestSuitesChecked suites
  return if results.any (fun r => r.status != .pass) || !finished then 1 else 0

end LeanTest
