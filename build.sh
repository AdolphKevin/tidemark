#!/bin/sh
# 编译并打包成 build/Tidemark.app。
#   ./build.sh           只打包
#   ./build.sh install   打包后装到 ~/Applications 并启动（会先退出正在运行的潮痕）
set -eu
cd "$(dirname "$0")"

cargo build --locked --release -p tidemark-structure --target-dir target
# SwiftPM does not watch archives passed through linker settings. A changed
# archive changes the compiler arguments so the Swift products relink.
rust_revision="$(shasum -a 256 target/release/libtidemark_structure.a | cut -c 1-16)"

swift build -c release -Xswiftc "-DTIDEMARK_RUST_$rust_revision"
bin="$(swift build -c release --show-bin-path)"

app=build/Tidemark.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Tidemark" "$app/Contents/MacOS/Tidemark"
cp app/Info.plist "$app/Contents/Info.plist"
cp app/icon/AppIcon.icns app/icon/AppIconVivid.icns "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/chart"
cp -R chart/web "$app/Contents/Resources/chart/web"
rm -rf "$app/Contents/Resources/chart/web/sample"  # 浏览器预览用的样例数据，不进应用
codesign --force --sign - "$app"
echo "已生成 $app"

if [ "${1:-}" = install ]; then
    dest="$HOME/Applications/Tidemark.app"
    pkill -x Tidemark || true
    # 改名前的旧版（看盘 Kanpan.app）：退出并删掉，自选和设置由新版第一次启动时搬过来。
    pkill -x Kanpan || true
    rm -rf "$HOME/Applications/Kanpan.app"
    mkdir -p "$HOME/Applications"
    rm -rf "$dest"
    cp -R "$app" "$dest"
    mkdir -p "$HOME/.local/bin"
    install -m 755 "$bin/tidemark-cli" "$HOME/.local/bin/tidemark-cli"
    echo "已安装到 $HOME/.local/bin/tidemark-cli"
    open "$dest"
    echo "已安装到 $dest 并启动"
fi
