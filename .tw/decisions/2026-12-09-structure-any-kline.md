---
title: "结构不按市场前缀限制，有 K 线就能算；通达信自编指数的 K 线取通达信行情服务器"
scope: ["self:bars/**", "self:quotes/Tdx.swift", "self:quotes/TdxClient.swift", "self:cli/main.swift", "self:chart/StructureCenter.swift"]
source: ["self:AGENTS.md"]
verified: {"self": {"commit": "6c65e6dab739124b06e3d00b8ee5ffcdad0e6bd2", "date": "2026-12-16"}}
status: "accepted"
tags: ["结构", "行情来源", "平均股价", "880003", "通达信", "自编指数", "K 线"]
symbols: ["StructureService.supportsStructure", "TdxIndexes", "TdxClient"]
related: ["decisions/2026-12-08-structure-market-data.md", "decisions/2026-12-08-tdx-average-price-source.md", "lessons/2026-12-08-tdx-handshake-two-packets.md"]
---
# 结构不按市场前缀限制，有 K 线就能算；通达信自编指数的 K 线取通达信行情服务器

用户 2026-12-09 问平均股价为什么不画结构，得知原因是结构只认 `sh`、`sz`、`bj` 开头的代码后说：“代码里结构不应该只认 sh、sz、bj 开头的代码；只要有 K 线，不管什么市场，都可以用结构进行分析”。

## 决定

- 能不能算结构，只看这个代码有没有 K 线来源（`StructureService.supportsStructure`）。现在有两类来源：沪深京证券（原有口径不变），通达信自编指数（`TdxIndexes.all`）。以后加别的市场，加一类来源即可。
- 通达信自编指数腾讯和通达信离线包都没有，日线和 30 分、15 分、5 分都取菜单栏报价已在用的通达信公开行情服务器（TCP 7709，K 线命令 0x052d），不复权。日线第一次取全部历史，之后取最近一页合并；分钟线取最近 800 根合并，和腾讯分钟线一样。
- 自编指数的日线和分钟线每次更新都取数，按[连续段合并](2026-12-13-minute-bars-after-close.md)（2026-12-16）。没有交集时保留旧段并记断档。图上保留全部 K 线，结构、指标和回放从最后一次断档后开始。
- 2026-12-09 实测 880003：日线从 2011-10-19 起 3679 根，分钟线从 2024-11-29 起（5 分 23616 根）。

## 踩过的坑

- 服务器把当天上午最后一根分钟线标成 13:00（前一天的同一根标 11:30，上证指数也这样），解析时改成 11:30。
- 握手只发两个包，见 `lessons/2026-12-08-tdx-handshake-two-packets.md`。

## 后果

- 结构窗口、`tidemark-cli structure`、加自选后的后台计算都对平均股价生效；依赖未公开的通达信协议和固定的服务器列表，服务器调整时这个指数的结构取数失败，标在对应级别。
