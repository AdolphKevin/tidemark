---
title: "腾讯行情每个请求最多带 100 只"
scope: ["self:Sources/TidemarkCore/Tencent.swift", "self:Sources/Tidemark/QuoteService.swift"]
source: ["self:README.md", "https://github.com/AdolphKevin/tidemark/commit/3640f2a"]
verified: {"self": {"commit": "c379bb1750de8e12aaeb3c71c679910493e81507", "date": "2026-12-08"}}
guards: ["self:Tests/TidemarkCoreTests/TidemarkCoreTests.swift#largeWatchlistIsSplitIntoBatches", "self:Tests/TidemarkCoreTests/TidemarkCoreTests.swift#smallWatchlistIsOneRequest"]
tags: ["腾讯行情", "批量请求", "自选数量", "请求拆分"]
symbols: ["TencentQuotes.batchSize", "TencentQuotes.urls", "QuoteService.quotes"]
---
# 腾讯行情每个请求最多带 100 只

向 `qt.gtimg.cn` 取行情时，每个请求最多带 100 个代码（`TencentQuotes.batchSize`）；自选超过 100 只时按自选顺序每 100 只拆成一个请求，同时发出、合并结果。部分请求失败时返回取到的那些，菜单里显示「N 只没有取到报价」；全部失败才报错。自选不超过 100 只时只发一个请求。通达信自编指数（`tdx` 前缀）不计入腾讯的请求。

## 依据
接口一次带太多代码会直接断开连接：实测 600 只正常、800 只失败，取 100 留足余量。见 README「数据」一节和 `TencentQuotes` 的注释。
