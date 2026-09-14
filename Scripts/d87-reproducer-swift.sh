#!/bin/bash
# SPDX-License-Identifier: MIT
set -eu

# An explicitly selected standalone toolchain needs its matching test modules
# and runtime. The default remains the selected Xcode's Swift command.
if [[ -z "${D87_REPRODUCER_TOOLCHAIN_ROOT:-}" ]]; then
    exec swift "$@"
fi
reproducer_root="$D87_REPRODUCER_TOOLCHAIN_ROOT"
reproducer_frameworks="$reproducer_root/Library/Developer/Frameworks"
reproducer_libraries="$reproducer_root/Library/Developer/usr/lib"
reproducer_driver="$reproducer_root/usr/bin/swift"
export DYLD_FRAMEWORK_PATH="$reproducer_frameworks${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}"
export DYLD_LIBRARY_PATH="$reproducer_libraries${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
"$reproducer_driver" --version >&2
exec "$reproducer_driver" "$@" \
    -Xswiftc -I -Xswiftc "$reproducer_frameworks/Testing.framework/Modules" \
    -Xswiftc -F -Xswiftc "$reproducer_frameworks" \
    -Xlinker "$reproducer_frameworks/Testing.framework/Testing" \
    -Xlinker -rpath -Xlinker "$reproducer_frameworks" \
    -Xlinker -rpath -Xlinker "$reproducer_libraries"
