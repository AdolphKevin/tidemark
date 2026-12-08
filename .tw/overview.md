---
title: "tidemark 项目总览"
source: ["self:README.md"]
---
# tidemark 项目总览

潮痕（Tidemark）是常驻 macOS 菜单栏的 A 股行情小工具，个人自用：把自选的股票、指数、ETF 的现价和涨跌幅并排显示在菜单栏上，红涨绿跌；带自选管理窗口、到价提醒和异动提醒。功能与使用方式以 `README.md` 为准。

技术栈：Swift Package（macOS 13+），AppKit 菜单栏加 SwiftUI 自选管理窗口，无第三方依赖。`./build.sh install` 打包并装到 `~/Applications`，`./test.sh` 运行 Swift Testing 单元测试。

数据来源：
- 腾讯财经公开接口：行情 `qt.gtimg.cn`，搜索 `smartbox.gtimg.cn`，覆盖沪深京股票、指数、ETF、LOF。
- 通达信公开行情服务器（TCP 7709）：只取腾讯没有的通达信自编指数，目前是 880003 平均股价，自选里写作 `tdx880003`，搜索在本地匹配。
- 自选和设置存在偏好设置域 `local.tidemark`，首次启动时从改名前的 `local.kanpan` 复制。

从哪里读代码：
- `Sources/TidemarkCore`：不依赖界面、有单元测试的部分。`Tencent.swift` 与 `Tdx.swift` 解析两个数据源，`Format.swift` 做格式化和交易时段判断（`MarketClock`），`Alerts.swift` 是到价与异动提醒（`AlertMonitor`），`Models.swift` 是自选与报价模型和排序。
- `Sources/Tidemark`：`StatusController` 负责菜单栏渲染、定时刷新和提醒分发，`QuoteService` 按代码把请求分给腾讯或 `TdxClient`，`WatchlistWindow` 是自选管理窗口，`Settings` 读写偏好设置。
- `Tests/TidemarkCoreTests`：样本是从两个数据源录到的真实返回。

协作：仓库所有者一人维护，需求交付由用户在真实入口（菜单栏、自选管理窗口）验收。
