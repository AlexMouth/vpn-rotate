#!/bin/bash
# Compile la logique de l'application avec ses tests, puis les lance. Option : ARCHIVE SIGNATURE à vérifier.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/vpnrotate-tests"
mkdir -p "$WORK"
grep -v '^@main' "$ROOT/app/App.swift" > "$WORK/App.swift"
FILES=("$WORK/App.swift")
for file in $(grep 'app/App.swift' "$ROOT/app/build.sh" | tr ' ' '\n' | grep '\.swift$'); do
  [ "$file" = app/App.swift ] || FILES+=("$ROOT/$file")
done
xcrun swiftc -parse-as-library -Onone -suppress-warnings -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  "${FILES[@]}" "$ROOT/tests/AppTests.swift" -o "$WORK/tests"
"$WORK/tests" "$@"
