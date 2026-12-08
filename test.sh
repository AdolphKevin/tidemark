#!/bin/sh
# 运行单元测试。只装了 Command Line Tools、没有 Xcode 时，Testing 框架不在默认搜索路径上，
# 而且缺 _Testing_Foundation 的模块文件，所以要指明框架目录并关掉 cross-import overlay。
set -eu
cd "$(dirname "$0")"

cargo build --locked --release -p tidemark-structure --target-dir target
# SwiftPM does not watch archives passed through linker settings. A changed
# archive changes the compiler arguments so the Swift products relink.
rust_revision="$(shasum -a 256 target/release/libtidemark_structure.a | cut -c 1-16)"

set -- -Xswiftc "-DTIDEMARK_RUST_$rust_revision" "$@"

fw=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
if [ -d "$fw/Testing.framework" ] && ! xcode-select -p | grep -q Xcode.app; then
    exec swift test \
        -Xswiftc -F -Xswiftc "$fw" \
        -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
        -Xlinker -F -Xlinker "$fw" -Xlinker -rpath -Xlinker "$fw" "$@"
fi
exec swift test "$@"
