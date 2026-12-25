#!/bin/sh
# Every test, none of which needs a permission. Extra arguments go to swift test.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
dev=$(xcode-select -p)/Library/Developer
out=$(mktemp)
trap 'rm -f "$out" "$out".*' EXIT
# The flags have to be on the command line: set in Package.swift they miss the generated runner,
# and then swift test succeeds without running a single test.
swift test --package-path "$root" -Xswiftc -F"$dev/Frameworks" -Xlinker -F"$dev/Frameworks" \
  -Xlinker -rpath -Xlinker "$dev/Frameworks" -Xlinker -rpath -Xlinker "$dev/usr/lib" "$@" >"$out" 2>&1 || { cat "$out"; exit 1; }
# A skipped test counts as passed in the summary, so it is named.
grep -E 'Test .* skipped' "$out" || true
grep -E 'Test run with [1-9][0-9]* tests?.* passed' "$out" || { cat "$out"; echo "no test ran"; exit 1; }
# The process tests wait more than they compute, so they run side by side.
pids=
for file in "$root"/bench/tests/test_*.py; do
  python3 "$file" >"$out.$(basename "$file")" 2>&1 & pids="$pids $!"
done
failed=0
for pid in $pids; do wait "$pid" || failed=1; done
cat "$out".*
exit $failed
