---
title: "缠论结构沿用 chan-product 的 Rust 核心"
scope: ["self:Cargo.toml", "self:structure/czsc-core/**"]
source: ["self:THIRD_PARTY_NOTICES.md"]
status: "accepted"
tags: ["缠论", "分型", "笔", "线段", "笔中枢", "冻结快照"]
symbols: ["analyze_bars", "StructureAnalysis", "CZSC"]
---
# 缠论结构沿用 chan-product 的 Rust 核心

用户确认（2026-12-08）由 Tidemark 承接缠论结构。采用 chan-product 已校准的 Rust 实现，保留分型强度、笔、线段、笔中枢和预期结构的计算与冻结回归。结构代码位于 `structure/`，Swift 负责行情获取、缓存、界面和命令行。

Rust 入口 `analyze_bars` 接收单一标的、同一周期、时间严格递增的已闭合 K 线，用固定的严格成笔口径和最小笔长 5 返回 `StructureAnalysis`。冻结的 seed42 分型和笔快照使用来源项目旧版默认口径，回归测试在测试构建中保留该口径。

## 后果

迁入版本、许可和删减范围记录在 [第三方来源说明](../../THIRD_PARTY_NOTICES.md)。后续接入 Swift 时沿用该结构入口，并保留现有冻结数据及断言。
