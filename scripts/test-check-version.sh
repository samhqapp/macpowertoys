#!/bin/sh
# Self-test for check-version.sh: matching versions pass; a new VERSION, one old configuration or no version at all fails.
check="$(dirname "$0")/check-version.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/powertoys.xcodeproj"
project="$dir/powertoys.xcodeproj/project.pbxproj"
fail() { echo "FAIL: $1"; exit 1; }
settings() { printf '\t\t\t\tCURRENT_PROJECT_VERSION = %s;\n\t\t\t\tMARKETING_VERSION = %s;\n' "$1" "$2"; }

echo 2.10.3 > "$dir/VERSION"
{ settings 21003 2.10.3; settings 21003 2.10.3; } > "$project"
sh "$check" "$dir" >/dev/null || fail "matching versions did not pass"
echo 3.0.0 > "$dir/VERSION"
sh "$check" "$dir" >/dev/null && fail "a new VERSION with an old project passed"
echo 2.10.3 > "$dir/VERSION"
{ settings 21003 2.10.3; settings 21003 2.0.0; } > "$project"
sh "$check" "$dir" >/dev/null && fail "one old MARKETING_VERSION passed"
{ settings 21003 2.10.3; settings 20 2.10.3; } > "$project"
sh "$check" "$dir" >/dev/null && fail "one old CURRENT_PROJECT_VERSION passed"
: > "$project"
sh "$check" "$dir" >/dev/null && fail "a project with no version passed"
echo "check-version self-test passed"
