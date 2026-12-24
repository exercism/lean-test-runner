# Exercism Lean Test Runner

The Docker image to automatically run tests on Lean solutions submitted to [Exercism].

## Getting started

Build the test runner, conforming to the [Test Runner interface specification](https://github.com/exercism/docs/blob/main/building/tooling/test-runners/interface.md).
Update the files to match your track's needs. At the very least, you'll need to update `bin/run.sh`, `Dockerfile` and the test solutions in the `tests` directory

- Tip: look for `TODO:` comments to point you towards code that need updating
- Tip: look for `OPTIONAL:` comments to point you towards code that _could_ be useful
- Tip: if it proves impossible for the Docker image to work on a read-only filesystem, remove the `--read-only` flag from the `bin/run-in-docker.sh` and `bin/run-tests-in-docker.sh` files.
  We don't yet enforce a read-only file system in production, but we might in the future!

## Run the test runner

To run the tests of a single solution, do the following:

1. Open a terminal in the project's root
2. Run `./bin/run.sh <exercise-slug> <solution-dir> <output-dir>`

Once the test runner has finished, its results will be written to `<output-dir>/results.json`.

## Unfinished solutions

A solution in which some declarations still use `sorry` is built and tested all the same, as long as that is its only problem.
The compiler decides what uses `sorry`, so `admit` and `stop`, which are other ways to write it, count as well.
This is what lets a student of a concept exercise finish task 1, see its tests pass, and go on to task 2: `results.json` gives each test its `task_id`.

- A test that uses a declaration that depends on `sorry` fails with a message that names the declaration.
  This also catches a theorem whose proof is `sorry`, which no test could notice by running.
  `LeanTest` asks Lean for these declarations with `#print axioms`, and it does the same under `lake test` on a student's machine, so both report the same results.
- A test that reaches a `sorry` in another way, or that crashes, stops only the worker process it runs in. It is reported as failed, and the tests after it still run.
- A solution that uses `sorry` never passes. If all its tests pass, the `sorry` is reported as an error.
- A constant that is still `sorry` stops the test program as it starts, before any test runs. The `sorry` is reported as an error, as `lake test` would.
  In both cases `LeanTest` reports the compiler's `declaration uses sorry` lines as errors, and prints the same lines under `lake test` on a student's machine. The runner hands it the errors of its first compile, so it does not run `lake test` for them.
- Any other warning is still an error.

`bin/fast-run.sh`, and the sections "Declarations that depend on `sorry`" and "Worker processes" of `vendor/LeanTest/Test.lean`, explain how this works.

## Output

Each test's `output` in `results.json` holds what the student's code printed, as a student working in Lean sees it:

- What the code printed while the test ran, such as `dbg_trace` or `IO.println`.
- The output of `#eval` (and `#print`, `#check`) commands in the solution, which Lean prints while it compiles the solution.
  Each command is shown, with its output under it as comments.
  It goes with the tests that use the declarations the command names, and among those only with the tests of the earliest task.
  A command that names no tested declaration goes with the tests of the declaration above it, and else with the first test.

Output longer than 500 characters is cut, as the interface asks.
A `#guard_msgs` that passes prints nothing, and one that fails is a compile error, as it is for `lake test`.
An `#eval` of a declaration that still depends on `sorry` is also a compile error, as it is in Lean.
The section "Output" of `vendor/LeanTest/Test.lean` explains how this works.

## Test code

Each test's `test_code`, which Exercism shows under "Code Run", is written the way the instructions show examples, without the exercise's namespace:

```lean
#eval totalMinutes 2 30
-- expected: 150
```

A test of a proof is shown as `example : statement := proof`, and a test of any other form as it is written.

## Time limits

The platform stops a run after 20 seconds. Before that:

- A test that has not finished after 3 seconds is stopped and reported as an error that asks about a loop that never ends.
  The tests after it still run.
- The tests together get the time left until 18 seconds into the run, and at least 3 seconds.
  Tests that are left when it runs out are reported as not run.
- A solution that is still compiling after 14 seconds (an `#eval` that never ends) is reported as an error that says so.
  A big solution can take 9 seconds to compile on a slow machine, so the limit is generous.

The section "Time limits" of `vendor/LeanTest/Test.lean` explains how this works.

## Run the test runner on a solution using Docker

_This script is provided for testing purposes, as it mimics how test runners run in Exercism's production environment._

To run the tests of a single solution using the Docker image, do the following:

1. Open a terminal in the project's root
2. Run `./bin/run-in-docker.sh <exercise-slug> <solution-dir> <output-dir>`

Once the test runner has finished, its results will be written to `<output-dir>/results.json`.

## Run the tests

To run the tests to verify the behavior of the test runner, do the following:

1. Open a terminal in the project's root
2. Run `./bin/run-tests.sh`

These are [golden tests][golden] that compare the `results.json` generated by running the current state of the code against the "known good" `tests/<test-name>/expected_results.json`. All files created during the test run itself are discarded.

When you've made modifications to the code that will result in a new "golden" state, you'll need to update the affected `tests/<test-name>/expected_results.json` file(s).

## Run the tests using Docker

_This script is provided for testing purposes, as it mimics how test runners run in Exercism's production environment._

To run the tests to verify the behavior of the test runner using the Docker image, do the following:

1. Open a terminal in the project's root
2. Run `./bin/run-tests-in-docker.sh`

These are [golden tests][golden] that compare the `results.json` generated by running the current state of the code against the "known good" `tests/<test-name>/expected_results.json`. All files created during the test run itself are discarded.

When you've made modifications to the code that will result in a new "golden" state, you'll need to update the affected `tests/<test-name>/expected_results.json` file(s).

## Benchmarking

There are two scripts you can use to benchmark the test runner:

1. `./bin/benchmark.sh`: benchmark the test runner code
2. `./bin/benchmark-in-docker.sh`: benchmark the Docker image

These scripts can give a rough estimation of the test runner's performance.
Bear in mind though that the performance on Exercism's production servers is often lower.

[test-runners]: https://github.com/exercism/docs/tree/main/building/tooling/test-runners
[golden]: https://ro-che.info/articles/2017-12-04-golden-tests
[exercism]: https://exercism.org
