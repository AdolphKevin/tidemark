---
title: "开着窗口时临时成为普通 App，窗口能用 ⌘Tab 切回"
scope: ["self:app/DockPresence.swift", "self:app/AppDelegate.swift", "self:app/main.swift", "self:chart/StructureWindow.swift", "self:watchlist/WatchlistWindow.swift", "self:app/SettingsWindow.swift"]
source: ["self:app/DockPresence.swift"]
status: "accepted"
tags: ["⌘Tab", "Cmd+Tab", "程序坞", "菜单栏 App", "LSUIElement", "激活策略", "窗口切换"]
symbols: ["DockPresence", "AppDelegate"]
related: ["decisions/2026-12-08-structure-window-web-chart.md", "decisions/2026-12-09-settings-window.md"]
---
# 开着窗口时临时成为普通 App，窗口能用 ⌘Tab 切回

背景：Tidemark 是菜单栏 App（`LSUIElement`、`.accessory`），不在程序坞和 ⌘Tab 里。用户 2026-12-09 发现结构窗口切出去后用 ⌘Tab 切不回来，确认按“临时切成普通应用”改。和内嵌网页无关，自选管理窗口同样受影响。

- 结构窗口、自选管理窗口、设置窗口显示前调 `DockPresence.show()`：切成 `.regular` 并激活，App 出现在程序坞和 ⌘Tab。
- 任一窗口关闭后检查：没有标题栏窗口开着（缩到程序坞的也算开着）才切回 `.accessory`。不在还有窗口时切回，切回会让 App 退到后台。
- 普通 App 时屏幕顶部显示主菜单：应用菜单（设置… ⌘,、隐藏 ⌘H、退出 ⌘Q）、编辑、窗口（最小化 ⌘M、关闭窗口 ⌘W）。主菜单第一项总被当作应用菜单，所以编辑菜单不能放第一项。

### 后果

开着窗口时程序坞多一个 Tidemark 图标。图标是 `app/icon/AppIcon.icns`（夜色海面上升起的红涨绿跌 K 线，浪头亮线是“潮痕”），由 `swift app/icon/make-icon.swift` 生成，`build.sh` 拷进应用；改图样改脚本再生成，不手工改 icns。
