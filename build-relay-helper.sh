#!/bin/bash
set -euo pipefail

base=$1
output=$2
toolchain=/Library/Developer/CommandLineTools
if [[ -x $toolchain/usr/bin/clang ]]; then
    "$toolchain/usr/bin/clang" -isysroot "$toolchain/SDKs/MacOSX.sdk" \
        -Wall -Wextra -Werror "$base/AbkoAccess.c" -framework IOKit -framework CoreFoundation -o "$output"
else
    /usr/bin/xcrun --sdk macosx clang \
        -Wall -Wextra -Werror "$base/AbkoAccess.c" -framework IOKit -framework CoreFoundation -o "$output"
fi
chmod 700 "$output"
