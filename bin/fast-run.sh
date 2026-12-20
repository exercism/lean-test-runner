#!/usr/bin/env bash

# Synopsis:
# Build and run the tests without lake, which makes cold runs much faster.
# bin/run.sh calls this first and falls back to `lake test` if it fails.

# Arguments:
# $1: the prepared build directory (with Solution.lean, ExerciseTest.lean and Extra.lean)
# $2: path to output directory

# Output:
# Exits with 0 once the test executable has written results.json to the output directory.
# Exits with 1 on anything unexpected (a compile error, a warning, a crash), so that
# bin/run.sh can run `lake test` and report the error exactly as before.

# Unfinished solutions:
# A solution whose only problem is that some declarations still use `sorry` is built and
# tested all the same, so that a student gets the results of the tasks they have finished.
# Any other warning is still an error. Three things keep `sorry` from ever counting as a pass:
# - a test that uses a declaration that depends on `sorry` is reported as failed without being
#   run (LeanTest finds the names with `#print axioms`, see "Declarations that depend on
#   `sorry`" in vendor/LeanTest/Test.lean);
# - a test that reaches a `sorry` in another way stops its worker process, and LeanTest
#   reports it as failed (see "Worker processes" in vendor/LeanTest/Test.lean);
# - if every test still passed, LeanTest reports the `sorry` warnings of the first compile as
#   errors, as `lake --wfail test` would, and so it does when a constant that is still `sorry`
#   stops the test program as it starts, before any test runs (see "`sorry` left in the
#   solution" in vendor/LeanTest/Test.lean). The script hands it those errors.
# If an unfinished solution or its tests do not compile for another reason, the errors are
# reported from here without the `sorry` warnings, which would only hide the real problem.

# Why this is faster:
# On a machine with a cold page cache, most of a run goes on reading the toolchain
# from disk. `lake test` links the test executable statically, so the linker reads
# about 290 MB of static libraries (libLean.a alone is 340 MB). Here the executable is
# linked against libleanshared.so instead. The lean binary has just loaded that library,
# so the link reads almost nothing new. The compiled test code is the same as before.
# Calling lean and clang directly also skips lake's own start-up.

set -o pipefail

# The platform stops a run after 20 seconds. The solution's compile and the tests get limits
# of their own, so that a solution that never ends gets a message that says what happened.
start_ms=$(date +%s%3N)
# The compile limit is generous: on a slow machine a big solution can take 9 seconds to
# compile (measured for practice exercises at a quarter of a CPU), and the limit must only
# catch a compile that would never end.
compile_limit=14

build_dir="$1"
output_dir="$2"
runner_dir=/opt/test-runner

# Find the toolchain from lean-toolchain directly, which skips the elan proxy.
# "leanprover/lean4:<version>" is installed as "leanprover--lean4---<version>".
toolchain_name=$(sed 's#/#--#; s#:#---#' "${runner_dir}/lean-toolchain")
toolchain="${ELAN_HOME:-/usr/local/elan}/toolchains/${toolchain_name}"
[[ -x "${toolchain}/bin/lean" ]] || exit 1

out="${build_dir}/.fast-build"
mkdir -p "${out}"
rm -f "${output_dir}/results.json"
cd "${build_dir}" || exit 1

# LeanTest was built at image build. Its .olean files are only read, so they can be used in place.
export LEAN_PATH="${runner_dir}/.lake/build/lib/lean:${out}"

# These are the flags lake passes to clang for each module.
cflags=(
    -I "${toolchain}/include" -fstack-clash-protection -fdata-sections -ffunction-sections
    -fPIC -fvisibility=hidden -Wno-unused-command-line-argument --sysroot "${toolchain}"
    -nostdinc -isystem "${toolchain}/include/clang" -O3 -DNDEBUG -DLEAN_EXPORTING
)

# Print the errors in lean's output ($1), in the format bin/run.sh gives the errors of
# `lake test`: "error: Solution.lean:4:2: <message>".
# The image's awk is mawk, which has no gensub(), so the position is cut out with match().
format_errors () {
    awk '
        /^[^: ]+\.lean:[0-9]+:[0-9]+: (error|warning|info)/ { keep = ($0 ~ /^[^: ]+\.lean:[0-9]+:[0-9]+: error/) }
        !keep { next }
        match($0, /^[^: ]+\.lean:[0-9]+:[0-9]+: error(\([^)]*\))?: /) {
            position = substr($0, 1, RLENGTH)
            sub(/: error(\([^)]*\))?: $/, "", position)
            $0 = "error: " position ": " substr($0, RLENGTH + 1)
        }
        { print }
    ' <<< "$1"
}
# Write a results.json that reports the errors in lean's output ($1). Fails if it has no error.
report_errors () {
    errors=$(format_errors "$1")
    [[ -n "${errors}" ]] || return 1
    # The message goes through stdin, not an argument, which has a size limit. The interface
    # limits it to 65535 characters, fewer for multibyte characters: in effect 65535 UTF-8 bytes.
    # cut keeps the longest run of whole code points that fits. The here-string adds a newline,
    # which rtrimstr takes off.
    jq -Rs 'def cut($n): if utf8bytelength <= $n then . else .[:$n] as $s
            | ($s | explode | reduce .[] as $c ({k: 0, b: 0, full: false};
                if .full then . else
                  (.b + (if $c < 128 then 1 elif $c < 2048 then 2 elif $c < 65536 then 3 else 4 end)) as $b
                  | if $b > $n then .full = true else .b = $b | .k += 1 end end) | .k) as $k
            | $s[:$k] end;
        rtrimstr("\n") | cut(65535) | {version: 3, status: "error", message: .}' <<< "${errors}" \
        > "${output_dir}/results.json"
}

# Run lean on a module, with lean's arguments after the module's name, and put what it printed
# in lean_output. The solution is compiled with `--json`, which keeps what its commands print
# (`#eval`, `#print`, `#check`) apart from warnings and errors: lean_output gets only the
# warnings and errors, in lean's usual format, and the rest goes to the file that LeanTest
# reads to show it with the tests (see "Output" in vendor/LeanTest/Test.lean).
eval_output="${out}/eval-output.tsv"
run_lean () {
    module="$1"
    shift
    if [[ "${module}" != Solution ]]; then
        lean_output=$("${toolchain}/bin/lean" "$@" 2>&1)
        return
    fi
    local status=0
    lean_output=$(timeout "${compile_limit}" "${toolchain}/bin/lean" --json "$@" 2>&1) || status=$?
    if (( status == 124 )); then
        # The solution was still compiling: an #eval that never ends, or a very slow proof.
        jq -n --arg message $'Lean was stopped because it took too long to check your solution.\nIs there an #eval that never ends, or a proof that takes too long to check?' \
            '{version: 3, status: "error", message: $message}' > "${output_dir}/results.json"
        exit 0
    fi
    # Only the start of a long message is kept: a test shows at most 500 characters of output.
    jq -rR 'fromjson? | objects
        | select(.severity == "information") | [.fileName, .pos.line, .data[0:2000]] | @tsv' \
        <<< "${lean_output}" > "${eval_output}"
    lean_output=$(jq -rR '(try fromjson catch null) as $m
        | if ($m | type) != "object" then .
          elif $m.severity == "information" then empty
          else "\($m.fileName):\($m.pos.line):\($m.pos.column): \($m.severity): \($m.data)" end' \
        <<< "${lean_output}")
    return "${status}"
}

# Lake only builds Extra when the solution or the tests import it.
modules="Solution ExerciseTest"
if grep -qE '^[[:space:]]*import[[:space:]]+Extra([[:space:]]|$)' Solution.lean ExerciseTest.lean; then
    modules="Extra ${modules}"
fi

# Compile each module in import order. Each module's C file is compiled in the
# background while lean elaborates the next module, as lake does.
objects=()
pids=()
unfinished=false
for module in ${modules}; do
    lean_args=("${module}.lean" -o "${out}/${module}.olean" -i "${out}/${module}.ilean" -c "${out}/${module}.c")
    if ! run_lean "${module}" -DwarningAsError=true "${lean_args[@]}"; then
        if [[ "${module}" == Solution ]] && grep -q 'declaration uses .sorry.' <<< "${lean_output}"; then
            # The compiler says that a declaration uses `sorry`, which `admit` and `stop` also do.
            # Try the solution once more with that warning switched off. Every other
            # warning is still an error, so this only succeeds for an unfinished solution.
            strict_output="${lean_output}"
            if run_lean "${module}" -DwarningAsError=true -Dwarn.sorry=false "${lean_args[@]}"; then
                unfinished=true
            else
                report_errors "${lean_output}" && exit 0
                exit 1
            fi
        elif ${unfinished} && [[ "${module}" == ExerciseTest ]]; then
            report_errors "${lean_output}" && exit 0
            exit 1
        else
            exit 1
        fi
    fi
    # lake --wfail fails on any warning, so leave anything unusual to lake.
    grep -qE '(^|: )(warning|error):' <<< "${lean_output}" && exit 1
    ( "${toolchain}/bin/clang" -c -o "${out}/${module}.o" "${out}/${module}.c" "${cflags[@]}" \
        2> "${out}/${module}.clang.log" && [[ ! -s "${out}/${module}.clang.log" ]] ) &
    pids+=($!)
    objects+=("${out}/${module}.o")
done
for pid in "${pids[@]}"; do
    wait "${pid}" || exit 1
done

# Link as lake does, but against libleanshared.so in place of the static Lean libraries.
"${toolchain}/bin/clang" -o "${out}/ExerciseTest" "${objects[@]}" \
    "${runner_dir}"/.lake/build/ir/LeanTest/*.c.o.export "${runner_dir}/.lake/build/ir/LeanTest.c.o.export" \
    -L "${toolchain}/lib/lean" --sysroot "${toolchain}" -L "${toolchain}/lib" -L "${toolchain}/lib/glibc" \
    -lc -lc_nonshared -Wl,--as-needed -l:ld.so -Wl,--no-as-needed -lpthread_nonshared \
    -fuse-ld=lld -lleanshared -Wl,-rpath,"${toolchain}/lib/lean" -lm -ldl -pthread \
    > "${out}/link.log" 2>&1 || exit 1
[[ -s "${out}/link.log" ]] && exit 1

# LeanTest.runTestSuites writes results.json to EXERCISM_OUTPUT_DIR once all the tests have run.
# EXERCISM_TEST_FILE is used to capture `test_code`.
# For an unfinished solution, LeanTest asks the lean program named by LEAN which names of the
# test file still depend on `sorry`, as it does under `lake test` on a student's machine.
# A solution that compiled without a warning has nothing to ask about, and skips that step.
# LEANTEST_COMPILE_ERRORS names the errors of the strict compile, which LeanTest reports when the
# tests cannot show that the solution is unfinished (see "`sorry` left in the solution" there).
if ${unfinished}; then
    export LEAN="${toolchain}/bin/lean"
    printf '%s' "$(format_errors "${strict_output}")" > "${out}/compile-errors.txt"
    export LEANTEST_COMPILE_ERRORS="${out}/compile-errors.txt"
else
    unset LEAN LEANTEST_COMPILE_ERRORS
fi
# The tests get the time that is left until 18 seconds into the run, and at least 3 seconds.
# A single test may take 3 seconds (see "Time limits" in vendor/LeanTest/Test.lean).
tests_limit=$(( 18000 - ($(date +%s%3N) - start_ms) ))
(( tests_limit < 3000 )) && tests_limit=3000
export LEANTEST_TOTAL_TIME_LIMIT="${tests_limit}"

# LEANTEST_EVAL_OUTPUT names the file with what the solution's commands printed while it compiled.
if [[ -s "${eval_output}" ]]; then
    export LEANTEST_EVAL_OUTPUT="${eval_output}"
else
    unset LEANTEST_EVAL_OUTPUT
fi
EXERCISM_OUTPUT_DIR="${output_dir}" EXERCISM_TEST_FILE="${build_dir}/ExerciseTest.lean" \
    "${out}/ExerciseTest" > /dev/null 2> "${out}/tests.stderr"

# A constant that is still `sorry` stops the program as it starts, before any test runs. LeanTest
# notices that and reports the errors of the strict compile, as `lake test` does; this only
# covers a test program that could not check.
if [[ ! -f "${output_dir}/results.json" && "${unfinished}" == true ]] \
    && grep -q "executed 'sorry'" "${out}/tests.stderr"; then
    report_errors "${strict_output}" && exit 0
fi
[[ -f "${output_dir}/results.json" ]] || exit 1

# An unfinished solution must not pass. LeanTest reports the errors of the strict compile when
# every test passed; this only covers a test program that could not ask.
if ${unfinished} && jq -e '.status == "pass"' "${output_dir}/results.json" > /dev/null; then
    rm -f "${output_dir}/results.json"
    report_errors "${strict_output}" && exit 0
    exit 1
fi
exit 0
