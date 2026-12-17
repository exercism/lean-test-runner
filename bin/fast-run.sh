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
#   run (the names are found with `#print axioms` and passed in LEANTEST_UNFINISHED);
# - a test that reaches a `sorry` in another way stops its worker process, and LeanTest
#   reports it as failed (see "Worker processes" in vendor/LeanTest/Test.lean);
# - if every test still passed, this script exits with 1, and `lake test` reports the `sorry`.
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

build_dir="$1"
output_dir="$2"
runner_dir=/opt/test-runner

# Find the toolchain from lean-toolchain directly, which skips the elan proxy.
# "leanprover/lean4:<version>" is installed as "leanprover--lean4---<version>".
toolchain_name=$(sed 's#/#--#; s#:#---#' "${runner_dir}/lean-toolchain")
toolchain="${ELAN_HOME:-/usr/local/elan}/toolchains/${toolchain_name}"
[ -x "${toolchain}/bin/lean" ] || exit 1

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

# Write a results.json that reports the errors in lean's output ($1), in the format
# bin/run.sh gives the errors of `lake test`: "error: Solution.lean:4:2: <message>".
# Fails if the output has no error.
report_errors () {
    errors=$(printf '%s\n' "$1" | awk '
        /^[^: ]+\.lean:[0-9]+:[0-9]+: (error|warning|info)/ { keep = ($0 ~ /^[^: ]+\.lean:[0-9]+:[0-9]+: error/) }
        keep { print }
    ' | sed -E 's/^([^: ]+\.lean:[0-9]+:[0-9]+): error(\([^)]*\))?: /error: \1: /')
    [ -n "${errors}" ] || return 1
    jq -n --arg msg "${errors}" '{version: 3, status: "error", message: $msg}' > "${output_dir}/results.json"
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
    if ! lean_output=$("${toolchain}/bin/lean" -DwarningAsError=true "${lean_args[@]}" 2>&1); then
        if [ "${module}" = Solution ] && grep -q sorry Solution.lean; then
            # Try the solution once more with the `sorry` warning switched off. Every other
            # warning is still an error, so this only succeeds for an unfinished solution.
            if lean_output=$("${toolchain}/bin/lean" -DwarningAsError=true -Dwarn.sorry=false "${lean_args[@]}" 2>&1); then
                unfinished=true
            else
                report_errors "${lean_output}" && exit 0
                exit 1
            fi
        elif ${unfinished} && [ "${module}" = ExerciseTest ]; then
            report_errors "${lean_output}" && exit 0
            exit 1
        else
            exit 1
        fi
    fi
    # lake --wfail fails on any warning, so leave anything unusual to lake.
    printf '%s' "${lean_output}" | grep -qE '(^|: )(warning|error):' && exit 1
    ( "${toolchain}/bin/clang" -c -o "${out}/${module}.o" "${out}/${module}.c" "${cflags[@]}" \
        2> "${out}/${module}.clang.log" && [ ! -s "${out}/${module}.clang.log" ] ) &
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
[ -s "${out}/link.log" ] && exit 1

# For an unfinished solution, find the names in the test file that depend on `sorry`.
# The candidates are the dotted names that start with a namespace of the solution, such as
# `Lasagna.totalTime`, and each of their prefixes, since `Lasagna.plan.minutes` may be a field
# of `Lasagna.plan`. `#print axioms` prints a message for each candidate that is a declaration,
# and the message lists `sorryAx` if the declaration depends on `sorry`. A name is unfinished
# if its longest prefix that is a declaration depends on `sorry`.
unfinished_names=""
if ${unfinished}; then
    namespaces=$(sed -nE 's/^[[:space:]]*namespace[[:space:]]+([A-Za-z_][A-Za-z0-9_]*).*/\1/p' Solution.lean \
        | sort -u | paste -sd '|' -)
    if [ -n "${namespaces}" ]; then
        grep -oE "(^|[^A-Za-z0-9_'!?.])(${namespaces})(\.[A-Za-z_][A-Za-z0-9_'!?]*)+" ExerciseTest.lean \
            | sed -E 's/^[^A-Za-z_]//' | sort -u > "${out}/names.txt"
        awk -F. '{ name = $1; for (i = 2; i <= NF; i++) { name = name "." $i; print name } }' "${out}/names.txt" \
            | sort -u > "${out}/candidates.txt"
        { echo "import Solution"; sed 's/^/#print axioms /' "${out}/candidates.txt"; } > "${out}/Unfinished.lean"
        # Candidate n is on line n + 1. A candidate that is not a declaration gives an error,
        # which makes lean exit with 1 and is left out of the verdicts.
        "${toolchain}/bin/lean" --json "${out}/Unfinished.lean" > "${out}/axioms.json" 2> /dev/null
        jq -r 'select(.severity == "information") | "\(.pos.line - 1) \(.data | test("sorryAx"))"' \
            "${out}/axioms.json" > "${out}/verdicts.txt" || exit 1
        unfinished_names=$(awk '
            FILENAME == ARGV[1] { verdict[$1] = $2; next }
            FILENAME == ARGV[2] { if (FNR in verdict) depends[$0] = verdict[FNR]; next }
            {
                name = $0
                while (!(name in depends) && name ~ /\./) sub(/\.[^.]*$/, "", name)
                if (depends[name] == "true") printf "%s ", $0
            }' "${out}/verdicts.txt" "${out}/candidates.txt" "${out}/names.txt")
    fi
fi

# LeanTest.runTestSuites writes results.json to EXERCISM_OUTPUT_DIR once all the tests have run.
# EXERCISM_TEST_FILE is used to capture `test_code`.
LEANTEST_UNFINISHED="${unfinished_names}" \
    EXERCISM_OUTPUT_DIR="${output_dir}" EXERCISM_TEST_FILE="${build_dir}/ExerciseTest.lean" \
    "${out}/ExerciseTest" > /dev/null 2>&1

[ -f "${output_dir}/results.json" ] || exit 1

# An unfinished solution must not pass. If no test failed, leave the report to `lake test`.
if ${unfinished} && [ "$(jq -r '.status' "${output_dir}/results.json")" = "pass" ]; then
    rm -f "${output_dir}/results.json"
    exit 1
fi
exit 0
