---
title: "名称、颜色、刷新、隐藏、开机启动收进设置窗口，下拉菜单只留入口"
scope: ["self:app/SettingsWindow.swift", "self:app/StatusController.swift", "self:app/AppDelegate.swift", "self:app/MenuBarIcon.swift", "self:app/Shortcut.swift", "self:app/GlobalHotKey.swift"]
source: ["self:app/SettingsWindow.swift"]
status: "accepted"
tags: ["设置窗口", "Settings", "下拉菜单", "名称显示", "颜色", "刷新间隔", "隐藏菜单栏行情", "隐藏快捷键", "展开菜单快捷键", "自定义快捷键", "开机自动启动", "程序坞图标", "App 图标", "菜单栏图标"]
symbols: ["AppIconStyle", "DockPresence", "SettingsModel", "SettingsView", "SettingsWindowController", "Preferences", "LoginItem", "MenuBarIcon", "Shortcut", "ShortcutRow", "KeyboardLayout", "GlobalHotKey"]
related: ["decisions/2026-12-09-windows-in-command-tab.md", "rules/refresh-trading-hours.md"]
---
# 名称、颜色、刷新、隐藏、开机启动收进设置窗口，下拉菜单只留入口

用户 2026-12-09 截了下拉菜单里的这一段，要求“做一个 Settings 页面，把这些选项放到 settings 里”：名称显示、颜色、刷新间隔、隐藏菜单栏行情、隐藏快捷键（全局）、开机自动启动。

- 下拉菜单里这六项换成一项「设置…」（⌘,），打开设置窗口；成为普通 App 时应用菜单里也有「设置…」。
- 窗口里改了立即生效，没有“保存”按钮。偏好设置仍由 `Settings` 存取，菜单栏重画、重新注册全局快捷键、改刷新定时仍在 `StatusController`；窗口只经 `PreferencesAccess` 读写。
- 隐藏菜单栏行情也移进了窗口：日常靠全局快捷键切换，按了快捷键，开着的设置窗口跟着变。
- 异常状态仍留在下拉菜单里：全局快捷键被别的程序占用时，菜单里有一项写明并通向设置窗口，设置窗口的快捷键下面也写明；通知权限被关的那一项不变。
- 开机自动启动等系统批准时，开关显示为开，下面写明并给出去系统设置的按钮；从系统设置切回来时重新读登录项状态。
- 程序坞图标（用户 2026-12-09：“核心诉求是低调，这些 K 线走势太显眼了……在设置里提供让用户自己选择”）：低调（默认）是石墨灰底的灰色浪纹 `AppIcon.icns`，也是应用包的图标；醒目是红绿 K 线 `AppIconVivid.icns`。选醒目时运行中经 `NSApp.applicationIconImage` 换上，只影响程序坞和 ⌘Tab；访达、通知仍用包里的低调图标，因为改包里的图标文件会破坏签名。
- 展开菜单快捷键（用户 2026-12-09：“再搞一个全局显示状态栏的快捷键，默认采用 ctrl+option+h 进行状态栏的展开/隐藏”）：设置窗口「下拉菜单」一节，默认 ⌃⌥H，和隐藏行情的 ⌃⌥⌘H 分开。菜单没开就展开（下一轮主循环里 `performClick`），开着就 `cancelTracking` 收起；被占用时和隐藏快捷键一样在设置窗口和下拉菜单里写明。`GlobalHotKey` 每个对象一个编号、处理器只认自己的编号：两个快捷键同时注册时，每个处理器都会收到所有快捷键的事件。
- 自定义快捷键（用户 2026-12-09：做成可自定义，系统占用的组合“内置名单直接拒绝”）：两个快捷键在设置窗口里点按钮录，存为「按键编号:修饰键」（`hideShortcut`、`menuShortcut`，关闭存 `off`）；没存过时换算旧版的固定选项名（`hotKey`、`menuHotKey`）。校验在 `Shortcut.problem`：系统名单（锁屏、全屏、访达搜索、强制退出、截屏到剪贴板等）直接拒绝；至少按住 ⌃⌥⌘ 中的两个、功能键一个，否则会抢掉打字（⌥ 加字母）和各程序的常用快捷键（⌘C、⌃A），这条比讨论时说的“至少一个”严；两个快捷键不能一样。录制期间先注销两个全局快捷键，否则按下现有组合会被截走、窗口收不到；切走窗口就停止录制。按键上的字按当前键盘布局取（`UCKeyTranslate`），功能键、方向键用固定名称。
- 菜单栏图标（隐藏行情或没有勾选上菜单栏的票时显示；用户 2026-12-09 从两个方案里选了三道浪线）：`MenuBarIcon` 用代码画成模板图，取低调 App 图标的浪纹，最上一道粗而实是潮痕，下面两道渐淡；不用系统的行情折线图标，免得隐藏时一眼看出是行情软件。
- 说明写成每一项下面的小字，不加悬停提示（项目规则 6）。

## 备选
- 把「隐藏菜单栏行情」留在下拉菜单：它是开关不是偏好，用鼠标点更快。用户截图里包含这一项，按用户的要求移走；快捷键关掉后只能进设置窗口切换。
- 把自选管理窗口底部的提醒设置也搬过来：用户没有要求，没动。

## 后果
设置窗口是第三种标题栏窗口，同样经 `DockPresence.show()` 临时成为普通 App。
