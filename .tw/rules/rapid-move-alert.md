---
title: "异动提醒按行情时间的窗口判断，跳空和同向冷却期内不提醒"
scope: ["self:Sources/TidemarkCore/Alerts.swift", "self:Sources/TidemarkCore/Tdx.swift"]
source: ["self:README.md", "https://github.com/AdolphKevin/tidemark/commit/3640f2a"]
verified: {"self": {"commit": "c379bb1750de8e12aaeb3c71c679910493e81507", "date": "2026-12-08"}}
guards: ["self:Tests/TidemarkCoreTests/AlertTests.swift#riseOverThresholdWithinWindow", "self:Tests/TidemarkCoreTests/AlertTests.swift#gapAfterBreakDoesNotAlert", "self:Tests/TidemarkCoreTests/AlertTests.swift#cooldownTenMinutesPerDirection", "self:Tests/TidemarkCoreTests/AlertTests.swift#sameQuoteTimeIsNotNewData", "self:Tests/TidemarkCoreTests/AlertTests.swift#outOfRangeValuesAreClamped"]
tags: ["异动提醒", "快速上涨", "快速下跌", "行情时间", "跳空", "冷却"]
symbols: ["AlertMonitor", "RapidMoveRule"]
---
# 异动提醒按行情时间的窗口判断，跳空和同向冷却期内不提醒

异动提醒（`AlertMonitor`）必须保持以下行为：
- 窗口按行情源给的行情时间算，不按取数时间；行情时间没变的报价不算新数据。报价没有行情时间（如通达信指数在周末、开盘前）时用取到报价的时间。
- 现价比窗口内最低价涨、或比最高价跌达到阈值就提醒；两边都达到时，按离现在更近的那个极值判断方向。
- 窗口里只有当前一笔时不提醒，所以开盘第一笔、午休后第一笔、睡眠唤醒后第一笔的跳空不会误报。
- 同一只票同一方向 10 分钟内只提醒一次（`rapidCooldown`），反方向不受影响。
- 规则由用户填写：默认 5 分钟、2%；分钟收进 1–30，幅度收进 0.1–20 并保留两位小数，填错的不改设置。
- 异动不另开定时器，跟着每次刷新计算，只保留窗口内的价格。

## 依据
README「提醒」一节是产品说明：只关心短时间内的急涨急跌，不能因开盘跳空或数据没更新而误报，也不能在持续上涨时反复打扰。改行情源（如新增通达信指数）时，要保证新报价的行情时间单调前进，或给 nil 让它用取数时间，否则会漏报或误判成新数据。
