#!/usr/bin/env sh

# Synopsis:
# Run the test runner on a solution.

# Arguments:
# $1: exercise slug
# $2: path to solution folder
# $3: path to output directory

# Output:
# Writes the test results to a results.json file in the passed-in output directory.
# The test results are formatted according to the specifications at https://github.com/exercism/docs/blob/main/building/tooling/test-runners/interface.md
# (interface version 3).

# Example:
# ./bin/run.sh two-fer path/to/solution/folder/ path/to/output/directory/

# If any required argument is missing, print the usage and exit
if [ -z "$1" ] || [ -z "$2" ] || [ -z "$3" ]; then
    echo "usage: ./bin/run.sh exercise-slug path/to/solution/folder/ path/to/output/directory/"
    exit 1
fi

slug="$1"
solution_dir=$(realpath "${2%/}")
output_dir=$(realpath "${3%/}")
results_file="${output_dir}/results.json"

# Create the output directory if it doesn't exist
mkdir -p "${output_dir}"

echo "${slug}: testing..."

# On a cold page cache, most of a run goes on reading the toolchain from disk, mostly
# through page faults on memory-mapped files, which read a little at a time.
# Reading the files every run needs (listed at image build) with several parallel
# readers loads them into the page cache much faster, while the run gets going.
if [ -f /opt/test-runner/prefetch-files.txt ]; then
    xargs -P 8 -n 64 cat < /opt/test-runner/prefetch-files.txt > /dev/null 2>&1 &
fi

# Copy solution to a writable temp directory (lake needs to write build files)
tmp_dir=$(mktemp -d)
trap 'rm -rf "${tmp_dir}"' EXIT

words=$(echo "$slug" | tr '-' ' ')
pascal_slug=""
for word in $words; do
    rest_of_word="${word#?}"
    first_char=$(echo "${word%${rest_of_word}}" | tr '[:lower:]' '[:upper:]')
    pascal_slug="${pascal_slug}${first_char}${rest_of_word}"
done

cp -r "${solution_dir}/." "${tmp_dir}"
if [ -f "${solution_dir}/Extra.lean" ]; then
    cp "${solution_dir}/Extra.lean" "${tmp_dir}/Extra.lean"
else
    touch "${tmp_dir}/Extra.lean"
fi
rm "${tmp_dir}/lakefile.toml"
mv "${tmp_dir}/${pascal_slug}.lean" "${tmp_dir}/Solution.lean"
mv "${tmp_dir}/${pascal_slug}Test.lean" "${tmp_dir}/ExerciseTest.lean"
sed -i "s/[[:space:]]*import[[:space:]]\+${pascal_slug}/import Solution/g" "${tmp_dir}/ExerciseTest.lean"

# The solution and the tests are compiled as Solution.lean and ExerciseTest.lean. An error message
# names the files as the student knows them.
name_student_files () {
    if jq -e '.message | type == "string"' "${results_file}" > /dev/null 2>&1; then
        jq --arg name "${pascal_slug}" '.message |= (gsub("\\bSolution\\.lean"; $name + ".lean")
            | gsub("\\bExerciseTest\\.lean"; $name + "Test.lean"))' "${results_file}" > "${results_file}.tmp" \
            && mv "${results_file}.tmp" "${results_file}"
    fi
}

# Build and run the tests without lake (see bin/fast-run.sh). If that fails for any
# reason, fall through to `lake test`, which reports errors exactly as before.
if /opt/test-runner/bin/fast-run.sh "${tmp_dir}" "${output_dir}"; then
    name_student_files
    echo "${slug}: done"
    exit 0
fi
rm -rf "${tmp_dir}/.fast-build"

cp -r "/opt/test-runner/." "${tmp_dir}"

cd "${tmp_dir}"

# LeanTest.runTestSuites writes results.json directly to EXERCISM_OUTPUT_DIR
# EXERCISM_TEST_FILE is used to capture `test_code`
export EXERCISM_OUTPUT_DIR="${output_dir}"
export EXERCISM_TEST_FILE="${tmp_dir}/ExerciseTest.lean"

# Run the tests and capture output to be used in case of compile-error
test_output=$(lake --wfail test 2>&1)

# results.json is written already formatted by LeanTest once the test binary runs to completion
if [ ! -f "${results_file}" ]; then
    # No results.json may indicate a compile-time error
    # We check if there is an error message and extract it from the captured output
    cleaned=$(printf '%s\n' "${test_output}" | awk '
        /^error:/ { capture=1 }
        /^(✔|✖|trace:|info:|Some required targets|error: (Lean exited|build failed))/ { capture=0 }
        capture { print }
    ' | sed "s#${tmp_dir}/##g")
    if [ -z "${cleaned}" ]; then
        cleaned="No tests were executed"
    fi
    # The message goes through stdin, not an argument, which has a size limit. The interface
    # limits it to 65535 characters, fewer for multibyte characters: in effect 65535 UTF-8 bytes,
    # cut by jq to the longest run of whole code points that fits. This script runs under sh,
    # which has no here-strings, so the message is piped.
    printf '%s' "${cleaned}" | jq -Rs 'def cut($n): if utf8bytelength <= $n then . else .[:$n] as $s
            | ($s | explode | reduce .[] as $c ({k: 0, b: 0, full: false};
                if .full then . else
                  (.b + (if $c < 128 then 1 elif $c < 2048 then 2 elif $c < 65536 then 3 else 4 end)) as $b
                  | if $b > $n then .full = true else .b = $b | .k += 1 end end) | .k) as $k
            | $s[:$k] end;
        cut(65535) | {version: 3, status: "error", message: .}' > "${results_file}"
fi

name_student_files
echo "${slug}: done"
