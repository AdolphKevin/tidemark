---
title: "下拉菜单和自选管理窗口给当天创 3 日新低的票标小图标"
scope: ["self:bars/ThreeDayLow.swift", "self:bars/src/three_day_low.rs", "self:bars/StructureService.swift", "self:quotes/ThreeDayLows.swift", "self:quotes/Tencent.swift", "self:quotes/Tdx.swift", "self:watchlist/Models.swift", "self:watchlist/WatchlistWindow.swift", "self:app/StatusController.swift", "self:structure/view/RustStructure.swift"]
source: ["self:README.md", "self:AGENTS.md"]
verified: {"self": {"commit": "8d63ecf930d0e92a1a9e2c5a56daa8fc7a51f3d6", "date": "2026-12-16"}}
status: "accepted"
tags: ["3 日新低", "三日新低", "新低", "最低价", "标记", "小图标", "下拉菜单", "自选管理窗口", "前两天"]
symbols: ["ThreeDayLows", "ThreeDayLowBadge", "ThreeDayLowReference", "StructureService.threeDayLowReference", "three_day_low", "Quote.low"]
related: ["decisions/2026-12-08-structure-market-data.md", "decisions/2026-12-09-structure-any-kline.md", "rules/refresh-trading-hours.md"]
---
# 下拉菜单和自选管理窗口给当天创 3 日新低的票标小图标

用户 2026-12-16 提出：标出当天的最低价是不是 3 天内的最低价。问放在哪里时，用户选了下拉菜单和自选管理窗口的名称后面，“像板块和提醒那样设计一个小 icon”，没选结构窗口日线。

- **口径**：当天的最低价低于前两个交易日最低价里较低的那个才标，等于不算。“当天”取报价的行情日期：开盘前拿到的是上个交易日收盘的报价，就拿那一天和它前两个交易日比。
- **标记**：和板块、铃铛一样大的圆角色块，白色 `arrow.down.to.line`。底色用配色里“跌”的色块颜色（低调是深绿），和涨跌幅色块的意思一致；不分涨跌的配色是石墨灰，靠图形和铃铛区分。下拉菜单排在铃铛后面，它随行情出现、消失，不挪动前两个标记；自选管理窗口排在板块标记后面。菜单栏上不显示。含义写在 README，界面不加说明文字。
- **算在 Rust**：前两天按当天的价格基准等比前复权后再比（`tidemark_bars_three_day_low`），除权除息当天不会因为价格基准变了误标。Swift 只取数：报价带上当天最低价（腾讯第 34 个字段；通达信行情回包第 5 个变长数是最低价与现价的差），前两天的日线和除权资料每只票每个北京日取一次，放在内存里，报价每刷新一轮重新判断。
- **来源**：沪深京证券的前两天取腾讯不复权日线的最近二十天，没有动通达信日线包——前两天总在腾讯补日线包的那一段里，为一个标记每天开日线包太重；除权资料取新浪，和算结构共用当天的缓存，所以取数和算结构一样排队。通达信自编指数取通达信行情服务器的日线，不复权。
- 取不到日线、除权资料出错、新股不满两天等判断不了的情况不标，写进日志，过 5 分钟随下一轮报价重取。

## 备选

- 结构窗口日线每根 K 线都标、能回头看历史：用户选了菜单和自选管理窗口，盘中扫一眼哪些票在创 3 日新低。
- 固定颜色（像板块的琥珀、紫、青）：剩下能用的颜色要么接近涨跌色，要么接近菜单选中时的蓝；“跌”的色块颜色本身就带新低的意思，还跟着用户的配色走。
- 用腾讯的前复权日线（`qfq`）省掉新浪：项目的除权资料固定取新浪、等比前复权（见 `decisions/2026-12-08-structure-market-data.md`），不另开一个复权口径。
- 除权资料出错时退回不复权比较：除权除息当天会误标，宁可不标。

## 后果

- 每只自选每天多一次腾讯日线请求；沪深京证券多一次新浪除权资料请求（当天已经算过结构的票直接用缓存）。都在后台一只一只取，结构批量重算时要排在后面。
- 通达信自编指数的报价在周末和开盘前认不出行情日期（`TdxProtocol.time` 给 nil），这时不标。
- 判断只在报价刷新时进行：休市时只有启动、改自选时取一次报价，这时没取成的票要到下一轮报价才重取。
