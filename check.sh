#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -m)" != arm64 ]]; then
  echo "Checks require a native Apple Silicon shell." >&2
  exit 1
fi
mkdir -p build
work=$(mktemp -d "$PWD/build/checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for file in MacDirStat/*.swift; do
  [[ "$file" == MacDirStat/MacDirStatApp.swift ]] || sources+=("$file")
done
# Compile once, run each suite in a separate process. A failing assertion
# cannot prevent the remaining checks from reporting their own results.
suite="$work/AllChecks.swift"
echo 'import Foundation
@main struct AllChecks {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        switch CommandLine.arguments[1] {' > "$suite"
for file in Tests/*Checks.swift; do
  name=$(basename "$file" .swift)
  sed 's/^@main[[:space:]]*$//' "$file" > "$work/$name.swift"
  printf 'case "%s": try await %s.main()\n' "$name" "$name" >> "$suite"
done
echo 'default: fatalError("Unknown suite") } } }' >> "$suite"
xcrun swiftc -D MACDIRSTAT_CHECKS -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
  -module-cache-path "$PWD/build/ModuleCache" "${sources[@]}" "$work"/*.swift -o "$work/check"
failed=0
for file in Tests/*Checks.swift; do
  name=$(basename "$file" .swift)
  echo "Running $name"
  if "$work/check" "$name" -interfaceLanguage ru -excludeCloud NO; then
    echo "PASS $name"
  else
    echo "FAIL $name" >&2
    failed=1
  fi
done
echo "Running LayoutChecks (English)"
if "$work/check" LayoutChecks -interfaceLanguage en -excludeCloud NO; then
  echo "PASS LayoutChecks (English)"
else
  echo "FAIL LayoutChecks (English)" >&2
  failed=1
fi
exit "$failed"
