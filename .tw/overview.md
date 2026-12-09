---
title: "tidemark 项目总览"
source: ["self:README.md"]
---
# tidemark 项目总览

潮痕（Tidemark）是常驻 macOS 菜单栏的 A 股行情小工具，个人自用：把自选的股票、指数、ETF 的现价和涨跌幅并排显示在菜单栏上，红涨绿跌；带自选管理窗口、到价提醒和异动提醒。功能与使用方式以 `README.md` 为准。

技术栈：Swift Package（macOS 13+），AppKit 菜单栏加 SwiftUI 自选管理窗口，结构由 Rust 静态库经 C 接口计算。`./build.sh install` 打包并装到 `~/Applications`，`./test.sh` 运行 Swift Testing 单元测试。

数据来源：
- 腾讯财经公开接口：行情 `qt.gtimg.cn`，搜索 `smartbox.gtimg.cn`，覆盖沪深京股票、指数、ETF、LOF。
- 通达信行情服务器（TCP 7709）：腾讯没有的自编指数（如 880003，写作 `tdx880003`）和沪深涨跌家数。
- 腾讯 5 日分时：比昨天同时的成交额。
- 自选和设置存在偏好设置域 `local.tidemark`，首次启动时从改名前的 `local.kanpan` 复制。

从哪里读代码：
- 目录按业务领域划分（`app/`、`watchlist/`、`quotes/`、`alerts/`、`bars/`、`structure/`、`chart/`、`cli/`、`review/`），同领域的 Swift、Rust 与测试放在一起。
- Swift 目标由 `Package.swift` 按文件列出。`TidemarkCore` 提供行情解析、`MarketClock`、`AlertMonitor`、自选模型和结构服务。`Tidemark` 是应用，入口包括 `app/StatusController.swift`、`quotes/QuoteService.swift`、`watchlist/WatchlistWindow.swift` 和 `app/Settings.swift`。
- 测试样本是两个数据源的真实返回。
- `structure/czsc-core/`：缠论结构 Rust 核心（分型、笔、线段、笔中枢），迁自 chan-product。
- `bars/` 提供应用与命令行共用的 `StructureService`，并保存原始行情和除权资料。`structure/view/` 组装结构 JSON，`cli/` 是 `tidemark-cli` 入口。
- `chart/` 是结构窗口：原生窗口内嵌 `chart/web/` 图表页。`review/` 是复盘技能。

协作：仓库所有者一人维护，需求交付由用户在真实入口（菜单栏、自选管理窗口、结构窗口、`tidemark-cli`）验收。
