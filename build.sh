#!/bin/sh
# 编译并打包成 build/Tidemark.app。
#   ./build.sh           只打包
#   ./build.sh install   打包后装到 ~/Applications 并启动（会先退出正在运行的潮痕）
set -eu
cd "$(dirname "$0")"

swift build -c release
bin="$(swift build -c release --show-bin-path)/Tidemark"

app=build/Tidemark.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Tidemark"
cp Resources/Info.plist "$app/Contents/Info.plist"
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
    open "$dest"
    echo "已安装到 $dest 并启动"
fi
