#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
work=$(mktemp -d "$PWD/build/checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for file in MacDirStat/*.swift; do
  [[ "$file" == MacDirStat/MacDirStatApp.swift ]] || sources+=("$file")
done
# Compile the production types once. Keep each suite separately runnable.
suite="$work/AllChecks.swift"
echo '@main struct AllChecks { @MainActor static func main() async throws {' > "$suite"
for file in Tests/*Checks.swift; do
  name=$(basename "$file" .swift)
  sed 's/^@main[[:space:]]*$//' "$file" > "$work/$name.swift"
  printf 'print("Running %s")\ntry await %s.main()\n' "$name" "$name" >> "$suite"
done
echo 'print("All checks passed") } }' >> "$suite"
xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$PWD/build/ModuleCache" "${sources[@]}" "$work"/*.swift -o "$work/check"
"$work/check" -interfaceLanguage ru -excludeCloud NO
