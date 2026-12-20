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
  /-- What the student's code printed (see "Output" below), if anything. -/
  output : Option String := none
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

/-- `lake test` and the test runner set `LEAN_PATH`. A test program that is started by hand
    finds the solution where lake built it. -/
private def leanPathEnv : IO (Array (String × Option String)) := do
  if (← IO.getEnv "LEAN_PATH").isNone && (← System.FilePath.pathExists lakeLibDir) then
    return #[("LEAN_PATH", some lakeLibDir.toString)]
  else return #[]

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
    let output ← IO.Process.output { cmd := lean, args := #[path.toString], env := ← leanPathEnv }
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

/-!
## Output

What the student's code prints is shown with the test that printed it, as the `output` of the test
in `results.json` and under the test's line in the summary of `lake test`. Two kinds are collected:

- While a test runs, everything written to stdout and stderr: `dbg_trace`, `dbgTrace`, and
  `IO.println` in an `IO` function. The test's streams are switched to a buffer while it runs.
  A test that stops its worker (a `sorry`, a stack overflow) loses its output.
- The messages of `#eval`, `#print`, `#check` and the like in the solution, which Lean prints while it
  compiles the solution. On the student's machine the editor shows them in place. The test runner
  collects them (see `bin/fast-run.sh`) and names the file in `LEANTEST_EVAL_OUTPUT`. Each one is
  shown with the tests that use the declarations the command names, and among those only with the
  tests of the earliest task. A command that names no tested declaration goes with the tests of the
  declaration above it, and else with the first test.

Exercism shows at most 500 characters of a test's output, so longer output is cut.
-/

/-- Set by the test runner: a file with the messages of the solution's compile, one per line,
    `file<TAB>line<TAB>message`, with tabs, newlines and backslashes escaped as `\t`, `\n`, `\\`
    (what `jq`'s `@tsv` writes). The runner keeps only the start of a long message. -/
def evalOutputVar : String := "LEANTEST_EVAL_OUTPUT"

/-- The most characters of output that Exercism shows for a test. -/
def maxOutputLength : Nat := 500

private def truncatedNotice : String := "Output was truncated. Please limit to 500 chars."

/-- `output`, cut so that it fits in `maxOutputLength` characters with a note that says so. -/
def truncateOutput (output : String) : String :=
  if output.length ≤ maxOutputLength then output
  else String.ofList (output.toList.take (maxOutputLength - truncatedNotice.length - 1)) ++ "\n" ++ truncatedNotice

private def dropFinalNewline (s : String) : String :=
  if s.endsWith "\n" then String.ofList (s.toList.dropLast) else s

/-- The most bytes of a test's output that are kept: enough for `maxOutputLength` characters of
    any kind. A test that prints more is cut there, so that printing in a long loop costs neither
    memory nor time. -/
def maxOutputBytes : Nat := 4 * maxOutputLength + 16

/-- A stream that keeps the first `maxOutputBytes` bytes written to it in `kept`. -/
private def boundedStream (kept : IO.Ref ByteArray) : IO.FS.Stream :=
  let write (bytes : ByteArray) : IO Unit := do
    let current ← kept.get
    if current.size < maxOutputBytes then
      kept.set (current ++ bytes.extract 0 (maxOutputBytes - current.size))
  { flush := pure ()
    read := fun _ => pure ByteArray.empty
    write := write
    getLine := pure ""
    putStr := fun text => write text.toUTF8
    isTty := pure false }

/-- The text of `bytes`, which may end in the middle of a character. -/
private def decodePrefix (bytes : ByteArray) : String :=
  let attempt (drop : Nat) := String.fromUTF8? (bytes.extract 0 (bytes.size - drop))
  ((attempt 0).orElse fun _ => (attempt 1).orElse fun _ => (attempt 2).orElse fun _ => attempt 3).getD ""

/-- Run `action ()` with stdout and stderr written to a buffer. Returns its result, or the error it
    threw, and what it printed (at most `maxOutputBytes` bytes of it). `action` is called only once
    the streams are switched, so that everything it computes is computed while they are. -/
def captureOutput (action : Unit → IO α) : IO (Except IO.Error α × String) := do
  let kept ← IO.mkRef ByteArray.empty
  let stream := boundedStream kept
  let oldOut ← IO.setStdout stream
  let oldErr ← IO.setStderr stream
  let result ← try
      let value ← action ()
      pure (Except.ok value)
    catch e =>
      pure (Except.error e)
  let _ ← IO.setStdout oldOut
  let _ ← IO.setStderr oldErr
  return (result, decodePrefix (← kept.get))

/-- What one command of the solution printed while Lean compiled it. -/
structure EvalOutput where
  file : String
  /-- The line of the command, counted from 1. -/
  line : Nat
  text : String

/-- The messages that the test runner collected from the compile of the solution, one entry per
    command, in order. Empty when `LEANTEST_EVAL_OUTPUT` is not set. -/
def loadEvalOutputs : IO (List EvalOutput) := do
  let some path := (← IO.getEnv evalOutputVar) | return []
  let lines ← try IO.FS.lines path catch _ => return []
  let mut outputs : Array EvalOutput := #[]
  for line in lines do
    match line.splitOn "\t" with
    | [file, lineNo, message] =>
      let some lineNo := lineNo.toNat? | continue
      let message := unescapeMessage message
      match outputs.back? with
      | some last =>
        if last.file == file && last.line == lineNo then
          let sep := if last.text.isEmpty || last.text.endsWith "\n" then "" else "\n"
          outputs := outputs.pop.push { last with text := last.text ++ sep ++ message }
        else
          outputs := outputs.push { file := file, line := lineNo, text := message }
      | none => outputs := outputs.push { file := file, line := lineNo, text := message }
    | _ => pure ()
  return outputs.toList
where
  unescapeMessage (s : String) : String :=
    String.ofList (go s.toList)
  go : List Char → List Char
    | [] => []
    | '\\' :: 'n' :: rest => '\n' :: go rest
    | '\\' :: 'r' :: rest => '\r' :: go rest
    | '\\' :: 't' :: rest => '\t' :: go rest
    | '\\' :: '\\' :: rest => '\\' :: go rest
    | c :: rest => c :: go rest

/-- Every part of every name in `code`, outside comments and string literals:
    `Lasagna.remaining x` gives `Lasagna`, `remaining` and `x`. -/
def nameParts (code : String) : List String :=
  let chars := codeOnly code.toList
  let words := (String.ofList chars).split (fun c => !(isNameChar c || c == '.'))
  (words.toList.flatMap fun word => (word.copy.splitOn ".")).filter fun part =>
    match part.toList with
    | c :: _ => isNameStart c
    | [] => false

private def declarationKeywords : List String :=
  ["def", "theorem", "abbrev", "structure", "inductive", "class", "opaque", "axiom", "instance"]

/-- The name declared on `line`, if the line starts a declaration: the last part of the name that
    follows `def`, `theorem` and the like. -/
def declaredName (line : String) : Option String :=
  let words := ((String.ofList (codeOnly line.toList)).split (fun c => c == ' ' || c == '\t')).toList.map (·.copy)
  let words := words.filter (· != "")
  go words
where
  go : List String → Option String
    | keyword :: name :: rest =>
      if declarationKeywords.contains keyword then
        match name.toList with
        | c :: _ => if isNameStart c then (name.splitOn ".").getLast? else none
        | [] => none
      else go (name :: rest)
    | _ => none

/-- The lines of the command that starts on line `lineNo` (counted from 1): that line and the
    indented lines after it. -/
private def commandLines (lines : Array String) (lineNo : Nat) : List String :=
  match lines[lineNo - 1]? with
  | none => []
  | some first =>
    let rest := (lines.toList.drop lineNo).takeWhile fun line =>
      line.startsWith " " || line.startsWith "\t"
    first :: rest

/-- The tests (by position) that an output of the solution's compile goes with. See "Output". -/
private def evalTargets (sources : List (String × Array String)) (declared : List String)
    (tests : Array (TestResult × List String)) (eval : EvalOutput) : List Nat :=
  let lines := (sources.lookup eval.file).getD #[]
  let named := (nameParts (String.intercalate "\n" (commandLines lines eval.line))).filter declared.contains
  let usersOf (names : List String) : List Nat :=
    (List.range tests.size).filter fun i =>
      match tests[i]? with
      | some (_, parts) => names.any parts.contains
      | none => false
  let candidates :=
    match usersOf named with
    | [] =>
      -- The declaration above the command.
      let above := ((lines.toList.take eval.line).reverse.findSome? declaredName).toList
      usersOf above
    | found => found
  let earliest := (candidates.filterMap fun i => tests[i]?.bind (·.1.taskId)).min?
  let candidates := candidates.filter fun i =>
    match earliest, tests[i]?.bind (·.1.taskId) with
    | some first, some task => task == first
    | _, _ => true
  if candidates.isEmpty && tests.size > 0 then [0] else candidates

/-- Add the output of the solution's compile to the tests it goes with, ahead of what each test
    printed while it ran. Each command is shown with what it printed under it as comments, in the
    way the instructions of the exercises show the results of `#eval`. -/
def attachEvalOutputs (results : List TestResult) (testCode : List (String × String)) :
    IO (List TestResult) := do
  let evals ← loadEvalOutputs
  if evals.isEmpty then
    return results
  let files := evals.map (·.file) |>.eraseDups
  let sources ← files.mapM fun (file : String) => do
    let source ← try IO.FS.readFile file catch _ => pure ""
    return (file, (source.splitOn "\n").toArray)
  let declared := (sources.flatMap fun (_, lines) => lines.toList.filterMap declaredName).eraseDups
  let tests := results.toArray.map fun result =>
    (result, nameParts (SourceParser.lookup result.description testCode))
  let mut extra : Array (List String) := tests.map fun _ => []
  for eval in evals do
    let lines := (sources.lookup eval.file).getD #[]
    let command := commandLines lines eval.line
    let printed := (dropFinalNewline eval.text).splitOn "\n" |>.map (s!"-- {·}")
    let block := String.intercalate "\n" (command ++ printed)
    for i in evalTargets sources declared tests eval do
      extra := extra.modify i (· ++ [block])
  return (results.zipIdx).map fun (result, i) =>
    let blocks := (extra[i]?.getD []) ++ result.output.toList
    if blocks.isEmpty then result
    else { result with output := some (String.intercalate "\n" blocks) }

/-- Print the colored line of a test result, and what the test printed. -/
def printResult (result : TestResult) : IO Unit := do
  match result.status with
  | .pass => IO.println s!"  {greenColor}✓{resetColor} {result.description}"
  | _ =>
    IO.println s!"  {redColor}✗{resetColor} {result.description}"
    IO.println s!"    {redColor}{result.message.getD ""}{resetColor}"
  if let some output := result.output then
    IO.println "    Output:"
    for line in output.splitOn "\n" do
      IO.println s!"      {line}"

/-- Run a single test, without printing anything.
    Exceptions are caught and returned as a per-test `error`.
    A test that uses a declaration known to depend on `sorry` fails without being run. -/
def evalTest (context : RunContext) (testCase : TestCase) : IO TestResult := do
  let result (status : TestStatus) (message : Option String) : TestResult :=
    { description := testCase.description, status := status, message := message, taskId := testCase.taskId }
  match context.unfinishedName testCase with
  | some name => return result .fail (some s!"Not finished yet: `{name}` still depends on `sorry`.")
  | none =>
    let (outcome, printed) ← captureOutput testCase.test
    let output := if printed.isEmpty then none else some (dropFinalNewline printed)
    match outcome with
    | .ok .success => return { result .pass none with output := output }
    | .ok (.failure msg) => return { result .fail (some msg) with output := output }
    | .error e => return { result .error (some (toString e)) with output := output }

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
    log.putStrLn s!"{position}\t{result.status.toReportString}\t{escapeLine (result.message.getD "")}\t{escapeLine (result.output.getD "")}"
    log.flush
  let _ ← runTestsFrom context suites first report
  log.putStrLn "done"
  log.flush

/-- What a worker reported: the status, message and output of each test it finished, in order, and
    whether it ran to the end. -/
private def readWorkerLog (logPath : System.FilePath) (first : Nat) :
    IO (Array (TestStatus × Option String × Option String) × Bool) := do
  let mut reported : Array (TestStatus × Option String × Option String) := #[]
  let mut finished := false
  for line in (← IO.FS.lines logPath) do
    if line == "done" then
      finished := true
    else
      match line.splitOn "\t" with
      | [position, status, message, output] =>
        match TestStatus.ofReportString? status with
        | some status =>
          if position.toNat? == some (first + reported.size) then
            let message := if status == .pass then none else some (unescapeLine message)
            let output := if output.isEmpty then none else some (unescapeLine output)
            reported := reported.push (status, message, output)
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

/-!
### Time limits

A test that never ends (a loop, or a recursion that never reaches its base case) would hold up
every test after it, and on the website the whole run would end with the platform's time-out.
So the first process watches its worker: a test that has not finished after
`LEANTEST_TEST_TIME_LIMIT` milliseconds (3000 by default) stops the worker, and is reported with
a message that says why. A new worker carries on with the next test. The test runner also sets
`LEANTEST_TOTAL_TIME_LIMIT`, the time left for all the tests within the platform's limit: once it
is used up, the tests that are left are reported as not run.
-/

/-- Set to the most milliseconds that one test may take. -/
def testTimeLimitVar : String := "LEANTEST_TEST_TIME_LIMIT"

/-- Set to the most milliseconds that all the tests together may take. -/
def totalTimeLimitVar : String := "LEANTEST_TOTAL_TIME_LIMIT"

private def defaultTestTimeLimit : Nat := 3000

private def envMs (name : String) : IO (Option Nat) := do
  return (← IO.getEnv name).bind (·.trimAscii.copy.toNat?)

/-- How a worker ended. -/
private inductive WorkerEnd where
  /-- It exited by itself, and wrote these lines to stderr. -/
  | exited (stderr : List String)
  /-- It was stopped because a test took longer than `limit` milliseconds. -/
  | stopped (limit : Nat)

private def splitLines (text : String) : List String :=
  (text.splitOn "\n").map fun line => String.ofList (line.toList.filter (· != '\r'))

/-- What Lean's runtime writes to stderr when a program crashes: a stack overflow, or a panic
    such as executing `sorry`. A test's own output goes to a buffer, so only the runtime writes there. -/
private def crashMarkers : List String := ["Stack overflow detected", "INTERNAL PANIC"]

/-- Start a worker for the tests from position `first` on and wait for it, stopping it once one
    test has run for `testLimit` milliseconds, or once `deadline` (in `IO.monoMsNow` time) has
    passed. Returns `none` if no worker could be started. -/
private def startWorker (context : RunContext) (first : Nat) (logPath : System.FilePath)
    (testLimit : Nat) (deadline : Option Nat) : IO (Option WorkerEnd) := do
  try
    IO.FS.writeFile logPath ""
    let worker ← IO.Process.spawn {
      cmd := (← IO.appPath).toString
      env := #[(workerFromVar, some (toString first)), (workerLogVar, some logPath.toString),
               (unfinishedVar, some (String.intercalate " " context.unfinished))]
      stdout := .inherit
      stderr := .piped }
    let stderr ← IO.asTask worker.stderr.readBinToEnd Task.Priority.dedicated
    -- The worker writes a line to the log after each test, so a log that grows means progress.
    let mut logSize : UInt64 := 0
    let mut since ← IO.monoMsNow
    let mut stoppedAfter : Option Nat := none
    repeat
      if (← worker.tryWait).isSome then break
      IO.sleep 10
      let now ← IO.monoMsNow
      let size ← try pure (← logPath.metadata).byteSize catch _ => pure logSize
      if size != logSize then
        logSize := size
        since := now
      let limit := match deadline with
        | some d => min testLimit (if d > since then d - since else 0)
        | none => testLimit
      if now - since ≥ limit then
        worker.kill
        let _ ← worker.wait
        stoppedAfter := some limit
        break
    let text := match ← IO.wait stderr with
      | .ok bytes => (String.fromUTF8? bytes).getD ""
      | .error _ => ""
    let lines := splitLines text
    match stoppedAfter with
    -- A worker that crashed may take a while to end, for example while the system writes a
    -- core dump. What it wrote before it was stopped says it crashed: report that, not a time-out.
    | some limit =>
      if lines.any (fun line => crashMarkers.any (line.contains ·)) then return some (.exited lines)
      else return some (.stopped limit)
    | none => return some (.exited lines)
  catch _ =>
    return none

/-- The result of a test that was stopped because it took too long. The message leaves out the
    limit, which depends on the machine. -/
private def timedOutResult (testCase : TestCase) : TestResult :=
  { description := testCase.description, status := .error, taskId := testCase.taskId
    message := some "This test was stopped because it took too long to finish.\nIs there a loop that never ends, or a recursion that never reaches its base case?" }

/-- The result of a test that did not run because the time for the tests was used up. -/
private def notRunResult (testCase : TestCase) : TestResult :=
  { description := testCase.description, status := .error, taskId := testCase.taskId
    message := some "This test did not run, because the time for running the tests ran out." }

/-- Run the tests from position `first` on in worker processes, starting a new worker after each
    test that stops one. If no worker can be started, the tests run in this process. -/
private partial def superviseFrom (context : RunContext) (suites : List TestSuite)
    (cases : Array TestCase) (logPath : System.FilePath) (testLimit : Nat) (deadline : Option Nat)
    (first : Nat) (results : Array TestResult) : IO (Array TestResult) := do
  if first ≥ cases.size then
    return results
  if let some d := deadline then
    if (← IO.monoMsNow) ≥ d then
      let rest := (cases.extract first cases.size).map notRunResult
      rest.forM printResult
      return results ++ rest
  (← IO.getStdout).flush
  match (← startWorker context first logPath testLimit deadline) with
  | none => return results ++ (← runTestsFrom context suites first)
  | some ending =>
    let (reported, finished) ← readWorkerLog logPath first
    let mut results := results
    for h : i in [0:reported.size] do
      if let some testCase := cases[first + i]? then
        results := results.push
          { description := testCase.description, status := reported[i].1, message := reported[i].2.1
            output := reported[i].2.2, taskId := testCase.taskId }
    let stopped := first + reported.size
    let stderr := match ending with
      | .exited lines => lines
      | .stopped _ => []
    let notes := stderr.filter (fun line => line != "" && (finished || line != sorryPanic))
    unless notes.isEmpty do
      IO.eprintln (String.intercalate "\n" notes)
    match cases[stopped]? with
    | some testCase =>
      if finished then
        return results
      let result := match ending with
        | .stopped _ => timedOutResult testCase
        | .exited _ => stoppedResult testCase stderr
      printResult result
      superviseFrom context suites cases logPath testLimit deadline (stopped + 1) (results.push result)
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
    let testLimit := (← envMs testTimeLimitVar).getD defaultTestTimeLimit
    let deadline ← match (← envMs totalTimeLimitVar) with
      | some total => pure (some ((← IO.monoMsNow) + total))
      | none => pure none
    try
      superviseFrom context suites cases logPath testLimit deadline 0 #[]
    finally
      try IO.FS.removeFile logPath catch _ => pure ()

/-!
## `sorry` left in the solution

When every test passed and the solution is still unfinished, the run must not end with
"ALL TESTS PASSED". That happens when a file of the solution still has a `sorry` (in a declaration
that no test uses), and when a declaration that depends on `sorry` is named by the test file
outside its tests, as in a `theorem` that checks a proof.

The run then reports what `lake build` would say with `sorry` counted as an error: one
`error: File.lean:3:4: declaration uses `sorry`` line for each declaration, from the compiler
itself, so `admit` and `stop` count too. Lean compiles the files of the solution again for this,
with `-DwarningAsError=true`. The test runner already did that compile (see `bin/fast-run.sh`)
and names its errors in `LEANTEST_COMPILE_ERRORS`, so there they are not computed twice.
`results.json` gets the errors as an error, and `lake test` prints the same lines, so the
student reads the same message in both places.

The same goes for a definition without parameters, such as `def total : Nat := sorry`. A compiled
program computes it as it starts, before any test, and executing the `sorry` stops the program.
No test can run, so the run reports the same errors instead. To notice this, the first process
starts the test program once more, before the solution's definitions are computed, and checks
whether that copy gets through its start (see "A definition that stops the start" below).

Lean is asked only when it may find something, as above: whenever `LEAN` is set, and else while a
file of the solution has the word `sorry`.
-/

/-- Names the file in which the test runner put the errors of its strict compile of the solution. -/
def compileErrorsVar : String := "LEANTEST_COMPILE_ERRORS"

/-- Set in the copy of the test program that only checks that the program can start. -/
def startCheckVar : String := "LEANTEST_START_CHECK"

/-- Whether the code of a source has `admit` or `stop`, which are other ways to write `sorry`. -/
def mayHideSorry (source : String) : Bool :=
  let code := String.ofList (codeOnly source.toList)
  mentionsName code "admit" || mentionsName code "stop"

/-- Split `File.lean:3:4: error: text` into the position, the severity and the text. -/
private def messageHeader? (line : String) : Option (String × String × String) :=
  match line.splitOn ": " with
  | position :: severity :: rest =>
    let parts := position.splitOn ":"
    let isNumber (s : String) := !s.isEmpty && s.all Char.isDigit
    if !position.contains ' ' && parts.length == 3 && parts[0]!.endsWith ".lean"
        && isNumber parts[1]! && isNumber parts[2]!
        && ["error", "warning", "info"].any (fun (s : String) => severity.startsWith s) then
      some (position, severity, String.intercalate ": " rest)
    else none
  | _ => none

/-- The errors in Lean's output, each written as `lake` writes them: `error: File.lean:3:4: text`.
    Warnings and information, such as what an `#eval` printed, are left out. -/
def leanErrors (output : String) : String :=
  let step (state : Array String × Bool) (line : String) : Array String × Bool :=
    let (kept, keep) := state
    match messageHeader? line with
    | some (position, severity, text) =>
      if severity.startsWith "error" then (kept.push s!"error: {position}: {text}", true)
      else (kept, false)
    | none => (if keep then kept.push line else kept, keep)
  let lines := ((output.splitOn "\n").foldl step (#[], false)).1.toList
  String.intercalate "\n" (lines.reverse.dropWhile (· == "")).reverse

/-- What a strict compile of the solution reports, as `lake build` does when every warning is an
    error: the errors in the files of the solution that have a `sorry`, `admit` or `stop`. -/
def solutionCompileErrors : IO String := do
  if let some path ← IO.getEnv compileErrorsVar then
    if let some errors ← (try some <$> IO.FS.readFile path catch _ => pure none) then
      return errors
  let (_, files) ← sourceFiles
  let lean := (← IO.getEnv leanVar).getD "lean"
  let env ← leanPathEnv
  let mut errors : Array String := #[]
  for file in files do
    let source ← try IO.FS.readFile file catch _ => pure ""
    if usesSorry source || mayHideSorry source then
      let output ← try
          let out ← IO.Process.output { cmd := lean, args := #["-DwarningAsError=true", file], env := env }
          pure (out.stdout ++ out.stderr)
        catch _ => pure ""
      let fileErrors := leanErrors output
      if fileErrors != "" then
        errors := errors.push fileErrors
  return String.intercalate "\n" errors.toList

/-- Whether a file of the solution has `admit` or `stop`. -/
private def solutionMayHideSorry : IO Bool := do
  return (← solutionSources).any mayHideSorry

/-- If the runner set `EXERCISM_OUTPUT_DIR`, write a `results.json` there that reports `message`
    as an error. -/
def writeErrorResult (message : String) : IO Unit := do
  match (← IO.getEnv "EXERCISM_OUTPUT_DIR") with
  | none => pure ()
  | some outputDir =>
    IO.FS.createDirAll outputDir
    IO.FS.writeFile s!"{outputDir}/results.json" (Json.object [
      s!"\"version\": 3",
      s!"\"status\": \"error\"",
      s!"\"message\": {Json.str (Json.truncate message 65535)}"
    ])

/-- Print test summary.
    `unfinished` names the files that still use `sorry`, and `unfinishedNames` the declarations
    named by the test file that still depend on `sorry` (see above). -/
def printSummary (stats : TestStats) (unfinished : List String := [])
    (unfinishedNames : List String := []) (compileErrors : String := "") : IO Unit := do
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
  else if !unfinished.isEmpty || !unfinishedNames.isEmpty || compileErrors != "" then
    IO.println s!"\n{yellowColor}NOT FINISHED{resetColor}"
  else
    IO.println s!"\n{greenColor}ALL TESTS PASSED{resetColor}"
  let allPassed := stats.failed == 0 && stats.errored == 0
  if allPassed && compileErrors != "" then
    -- What the test runner reports in this case (see above).
    IO.println s!"{yellowColor}{compileErrors}{resetColor}"
    IO.println "Replace every `sorry` to finish the solution."
    return
  -- A failed test has already named the declaration it was waiting for.
  if allPassed then
    for name in unfinishedNames do
      IO.println s!"{yellowColor}`{name}` still depends on `sorry`.{resetColor}"
  for file in unfinished do
    IO.println s!"{yellowColor}{file} still uses `sorry`.{resetColor}"
  if !unfinished.isEmpty && allPassed then
    IO.println "Replace every `sorry` to finish the solution."

/-!
## The test code shown to the student

Exercism shows each test's `test_code` under "Code Run", and for a concept exercise it is the only
view of the test that the student gets. A test reads `return assertEqual expected actual`, which
says more about LeanTest than about the exercise. So `results.json` shows it the way the
instructions show examples, and without the exercise's namespace, which the student's code is in:

```
#eval totalMinutes 2 30
-- expected: 150
```

`assertTrue` and `assertFalse` are shown the same way, expecting `true` and `false`. A test of a
proof, `return assertEqual true ((fun (_ : statement) => true) name)`, is shown as
`example : statement := name`. A test of any other form is shown as it is written.
-/

private def opener? : Char → Option Char
  | '(' => some ')' | '[' => some ']' | '{' => some '}' | '⟨' => some '⟩' | '⟪' => some '⟫'
  | _ => none

private def isCloser (c : Char) : Bool :=
  c == ')' || c == ']' || c == '}' || c == '⟩' || c == '⟫'

/-- The length of the bracketed group or string literal at the front of `chars`, or `none` if
    it is not closed. -/
private partial def groupLength (chars : List Char) : Option Nat :=
  go chars [] 0
where
  go : List Char → List Char → Nat → Option Nat
    | [], _, _ => none
    | '"' :: rest, stack, n =>
      let rec str : List Char → Nat → Option (List Char × Nat)
        | [], _ => none
        | '\\' :: _ :: r, k => str r (k + 2)
        | '"' :: r, k => some (r, k + 1)
        | _ :: r, k => str r (k + 1)
      match str rest (n + 1) with
      | none => none
      | some (r, k) => if stack.isEmpty then some k else go r stack k
    | c :: rest, stack, n =>
      match opener? c with
      | some close => go rest (close :: stack) (n + 1)
      | none =>
        if isCloser c then
          match stack with
          | top :: others => if top == c then (if others.isEmpty then some (n + 1) else go rest others (n + 1)) else none
          | [] => none
        else if stack.isEmpty then none
        else go rest stack (n + 1)

/-- Split one argument off the front of `text`: a bracketed group, a string literal, or a word. -/
private def firstArgument (text : String) : Option (String × String) :=
  let chars := text.toList.dropWhile (· == ' ')
  match chars with
  | [] => none
  | c :: _ =>
    let length :=
      if c == '"' || (opener? c).isSome then groupLength chars
      else some (chars.takeWhile (fun d => d != ' ')).length
    length.map fun n =>
      (String.ofList (chars.take n), String.ofList ((chars.drop n).dropWhile (· == ' ')))

/-- Whether `chars` has, outside brackets and strings, a comma or a ` : ` (a tuple or a type
    ascription), which need their brackets. -/
private partial def needsBrackets (chars : List Char) (depth : Nat := 0) : Bool :=
  match chars with
  | [] => false
  | '"' :: rest => needsBrackets (skipStringLiteral rest) depth
  | ',' :: rest => depth == 0 || needsBrackets rest depth
  | ' ' :: ':' :: ' ' :: rest => depth == 0 || needsBrackets rest depth
  | c :: rest =>
    if (opener? c).isSome then needsBrackets rest (depth + 1)
    else if isCloser c then needsBrackets rest (depth - 1)
    else needsBrackets rest depth

/-- `term` without one pair of brackets around the whole of it, where they are not needed. -/
private def withoutBrackets (term : String) : String :=
  match term.toList with
  | '(' :: _ =>
    if groupLength term.toList == some term.length then
      let inner := ((term.toList.drop 1).dropLast)
      if needsBrackets inner then term else String.ofList inner
    else term
  | _ => term

/-- `code` without the prefix `Root.` of the names that start with one of `roots`. -/
partial def withoutNamespaces (code : String) (roots : List String) : String :=
  String.ofList (go ' ' code.toList)
where
  go (previous : Char) : List Char → List Char
    | [] => []
    | chars@(c :: rest) =>
      let prefixed := roots.find? fun root => startsWithChars chars (root ++ ".").toList
      match prefixed with
      | some root =>
        if !(isNameChar previous || previous == '.') then
          let after := chars.drop (root.length + 1)
          match after with
          | d :: _ => if isNameStart d then go '.' after else c :: go c rest
          | [] => c :: go c rest
        else c :: go c rest
      | none => c :: go c rest

/-- The statement and the proof of `(fun (_ : statement) => true) proof`. -/
private def proofTest? (actual : String) : Option (String × String) := do
  let (lambda, proof) ← firstArgument actual
  guard (!proof.isEmpty && lambda.startsWith "(fun (_ : " && lambda.endsWith ") => true)")
  let inner := String.ofList ((lambda.toList.drop 5).dropLast)   -- `(_ : statement) => true`
  let (binder, rest) ← firstArgument inner
  guard (rest == "=> true")
  let statement := String.ofList ((binder.toList.drop 5).dropLast)
  return (statement, proof)

/-- The code of a test as the student is shown it. See "The test code shown to the student". -/
def displayTestCode (roots : List String) (code : String) : String :=
  let shown : Option String := do
    let body := code.trimAscii.copy
    guard (!body.contains '\n' && !body.contains '←')
    -- `assertTrue x` and `assertFalse x` read as `assertEqual true x` and `assertEqual false x`.
    let (expected, actual) ←
      if body.startsWith "return assertEqual " then firstArgument (body.drop "return assertEqual ".length).copy
      else if body.startsWith "return assertTrue " then some ("true", (body.drop "return assertTrue ".length).copy)
      else if body.startsWith "return assertFalse " then some ("false", (body.drop "return assertFalse ".length).copy)
      else none
    let (actualTerm, after) ← firstArgument actual
    guard after.isEmpty
    match expected, proofTest? (withoutBrackets actualTerm) with
    | "true", some (statement, proof) => return s!"example : {statement} := {proof}"
    | _, _ => return s!"#eval {withoutBrackets actualTerm}\n-- expected: {withoutBrackets expected}"
  match shown with
  | some text => withoutNamespaces text roots
  | none => code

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
        ++ (match t.output with
            | none => []
            | some output => [s!"\"output\": {str (truncateOutput output)}"])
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
  if (← IO.getEnv startCheckVar).isSome then
    -- The program got through its start (see "A definition that stops the start" below).
    return ([], true)
  let context ← RunContext.load
  if let (some first, some logPath) := (← IO.getEnv workerFromVar, ← IO.getEnv workerLogVar) then
    runWorker context suites (first.toNat?.getD 0) logPath
    return ([], true)

  let allResults := (← runTestsIsolated context suites).toList
  let allResults ← attachEvalOutputs allResults context.testCode
  let stats := allResults.foldl (fun s r => s.addResult r.status) TestStats.empty
  let unfinishedFiles ← filesWithSorry
  -- See "`sorry` left in the solution" above.
  let allPassed := allResults.all (·.status == .pass)
  let maybeUnfinished := !unfinishedFiles.isEmpty || !context.unfinished.isEmpty
  let compileErrors ←
    if allPassed && (← IO.getEnv leanVar).isSome && (maybeUnfinished || (← solutionMayHideSorry)) then
      solutionCompileErrors
    else pure ""
  printSummary stats unfinishedFiles context.unfinished compileErrors
  if compileErrors != "" then
    writeErrorResult compileErrors
  else
    let roots := ((← solutionSources).flatMap namespaceRoots).eraseDups
    writeResultsWith allResults (context.testCode.map fun (name, code) => (name, displayTestCode roots code))
  return (allResults, !maybeUnfinished && compileErrors == "")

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

/-!
## A definition that stops the start

A compiled program computes its definitions without parameters as it starts, module by module,
in the order of the imports. The test file imports LeanTest first, so this runs before any
definition of the solution is computed. It starts the test program once more, with
`LEANTEST_START_CHECK` set: that copy computes every definition and then stops at once (see
`runTestSuitesChecked`). If it stopped at a `sorry` instead, no test can run here either, and the
run reports what the compiler says about the `sorry` (see "`sorry` left in the solution").

`builtin_initialize` runs only in the compiled program, not when Lean imports LeanTest to compile
the tests. It does nothing in a worker, and when Lean is not asked about `sorry` at all.
-/
builtin_initialize do
  if (← IO.getEnv startCheckVar).isSome || (← IO.getEnv workerFromVar).isSome then
    return
  if (← IO.getEnv leanVar).isNone && (← filesWithSorry).isEmpty then
    return
  let check ← try
      some <$> IO.Process.output
        { cmd := (← IO.appPath).toString, env := #[(startCheckVar, some "1")], stdin := .null }
    catch _ => pure none
  let some check := check | return
  if check.exitCode != 0 && (check.stderr.splitOn "\n").contains sorryPanic then
    let errors ← solutionCompileErrors
    let message := if errors == "" then sorryPanic else errors
    IO.eprintln message
    writeErrorResult message
    IO.Process.exit 1

end LeanTest
