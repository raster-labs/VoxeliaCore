#!/bin/bash
# SPDX-License-Identifier: MIT
set -eu

# An explicitly selected standalone toolchain needs its matching test modules
# and runtime. The default remains the selected Xcode's Swift command.
if [[ -z "${D87_REPRODUCER_TOOLCHAIN_ROOT:-}" ]]; then
    exec swift "$@"
fi
reproducer_root="$D87_REPRODUCER_TOOLCHAIN_ROOT"
reproducer_testing="$reproducer_root/usr/lib/swift/macosx/testing"
if [[ -d "$reproducer_testing/Testing.swiftmodule" ]]; then
    # Current standalone releases ship Testing beside the Swift runtime,
    # rather than in the older Developer/Frameworks layout. Never substitute
    # the SDK's Testing framework for the selected compiler's modules/runtime.
    test -f "$reproducer_testing/libTesting.dylib"
    reproducer_libraries="$reproducer_root/usr/lib/swift/macosx"
    export DYLD_LIBRARY_PATH="$reproducer_testing:$reproducer_libraries${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
    "$reproducer_root/usr/bin/swift" --version >&2
    # The SwiftBuild driver selects SDK Testing macros even with explicit
    # module paths. Native SwiftPM keeps this standalone compiler's macros.
    exec "$reproducer_root/usr/bin/swift" "$@" --build-system native \
        -Xswiftc -I -Xswiftc "$reproducer_testing" \
        -Xlinker -L -Xlinker "$reproducer_testing" -Xlinker -lTesting \
        -Xlinker -rpath -Xlinker "$reproducer_testing" \
        -Xlinker -rpath -Xlinker "$reproducer_libraries"
fi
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
