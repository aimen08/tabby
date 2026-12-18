#!/bin/bash
# Runs without Xcode, Screen Recording, Accessibility or a live event tap.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library Sources/Tabby/{KeyTap,SwitcherLayout,WindowList,WindowFocus,WindowPreviews}.swift \
    Tests/SwitcherTests.swift -o .build/switcher-tests
.build/switcher-tests
