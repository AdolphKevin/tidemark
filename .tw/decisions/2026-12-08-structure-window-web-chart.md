---
title: "结构窗口用原生窗口内嵌网页图表，只在用户触发时计算"
scope: ["self:chart/**", "self:app/StatusController.swift", "self:watchlist/WatchlistWindow.swift"]
source: ["self:README.md"]
status: "accepted"
tags: ["结构窗口", "WKWebView", "Lightweight Charts", "画图导出", "重算"]
symbols: ["StructureWindowController", "StructureCenter", "TidemarkChart"]
---
# 结构窗口用原生窗口内嵌网页图表，只在用户触发时计算

用户确认（2026-12-08）：结构窗口是原生 NSWindow，里面用 WKWebView 加载 `chart/web/` 的图表页（Lightweight Charts 5.2.1，三个窗格：K 线和均线、成交量、MACD）。用户比较过原生绘制，选了内嵌网页：图表库现成，画图交互和浏览器原型一致。

- 页面只认 `tidemark/structure-view` v1 JSON，由 Swift 经 `TidemarkChart.load` 注入，不联网；页面经 `window.webkit.messageHandlers.tidemark` 发回 `ready`、`recompute`、`export`。
- 分型在数据里保留给命令行，页面不画（用户：“分型也是结构，但不需要刻意标到页面上”）。
- Tab 切换均线由页面处理；Caps Lock 由 Swift 读系统灯的状态告诉页面，灯灭显示结构、灯亮隐藏。
- 画图存在页面的 localStorage，按票和级别分开；导出的 JSON（`tidemark/manual-annotations` v1）存进「下载」并复制到剪贴板，作为用户纠正结构的证据。
- 计算只在加入自选、结构窗口的「重算」、菜单的「重算全部自选的结构」、自选管理窗口多选重算时发生。`StructureCenter` 同一只票同时只算一次，批量最多两只并行；结果经通知更新已打开的窗口。盘中不自动算，也不标“已过期”。

## 后果

`chart/web/sample/` 只供浏览器预览，不入库、不打包。图表库的许可与署名见 [第三方来源说明](../../THIRD_PARTY_NOTICES.md)。
