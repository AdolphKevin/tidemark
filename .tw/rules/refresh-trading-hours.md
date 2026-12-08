---
title: "只在北京时间工作日交易时段内刷新，收盘后补取两次"
scope: ["self:Sources/TidemarkCore/Format.swift", "self:Sources/Tidemark/StatusController.swift", "self:Sources/Tidemark/Settings.swift"]
source: ["self:README.md", "https://github.com/AdolphKevin/tidemark/commit/3640f2a"]
verified: {"self": {"commit": "c379bb1750de8e12aaeb3c71c679910493e81507", "date": "2026-12-08"}}
guards: ["self:Tests/TidemarkCoreTests/TidemarkCoreTests.swift#sessions", "self:Tests/TidemarkCoreTests/TidemarkCoreTests.swift#nextRefresh"]
tags: ["刷新", "刷新间隔", "交易时段", "收盘价", "休市", "数据过期"]
symbols: ["MarketClock", "StatusController.scheduleNext", "Settings.refreshSeconds"]
---
# 只在北京时间工作日交易时段内刷新，收盘后补取两次

定时刷新只在北京时间工作日 9:25–11:30、13:00–15:00（含两端）内进行，间隔由用户在 3、5、10、30 秒中选，默认 3 秒。每个时段结束后 10 秒、60 秒各补取一次收盘价；其余时间不刷新，定时到下一个时段开始。启动、睡眠唤醒、添加自选、改刷新间隔时另外取一次，不受时段限制。下一次刷新在本次请求结束后才排定，不会叠加。不识别节假日：节假日照常按时段刷新，报价不变。

交易时段内超过一分钟没有刷新成功，菜单栏数字变灰并在最前面加 ⚠︎；时段外不算过期。

## 依据
README「刷新间隔」一节和 `MarketClock`、`StatusController` 的注释：时段外行情不变，不刷新；行情源可能晚几秒才给出收盘价，所以收盘后补取两次；过期提示免得把旧价格当成实时价格。
