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
- 级别是日线、30 分、15 分、5 分（用户 2026-12-09 加 15 分：“加一下 15 分钟级别，同时可以复用结构绘制功能”）。15 分和其他分钟级别一样取腾讯分钟线、算笔线段中枢、共用画图；缓存里早于这次的结构没有 15 分，重算后才有。
- 分型在数据里保留给命令行，页面不画（用户：“分型也是结构，但不需要刻意标到页面上”）。
- Tab 切换均线由页面处理；Caps Lock 由 Swift 读系统灯的状态告诉页面，灯灭显示结构、灯亮隐藏。
- 画图存在页面的 localStorage，按票和级别分开；导出的 JSON（`tidemark/manual-annotations` v1）存进「下载」并复制到剪贴板，作为用户纠正结构的证据。
- 画图交互（用户 2026-12-08 提出）：单根 K 线的开高低收、涨跌幅、振幅、量显示在光标旁边，左上角只留均线；画图时虚线标出吸附位置；在「↖」下点选画好的图可拖动调整，中枢画完后单独标上涨（红）或下跌（绿），不在画之前选方向。导出的中枢多一个 `direction`（`up`、`down` 或 `null`），仍是 v1。
- 撤销记录存在同一份 localStorage 里，按操作记 `add`、`edit`（带改前的图）、`delete`（带删掉的图和位置）；旧版只记新增种类的字符串，照旧按新增撤销。
- 拖动选中的图时，页面在捕获阶段拦下 `mousedown`，图表库就不会同时拖动图表；没选中的图点一下才选中，按住拖仍是拖动图表，免得误改。
- 计算只在加入自选、结构窗口的「重算」、菜单的「重算全部自选的结构」、自选管理窗口多选重算时发生。`StructureCenter` 同一只票同时只算一次，批量最多两只并行；结果经通知更新已打开的窗口。盘中不自动算结构，也不标“已过期”。
- 最新 K 线（用户 2026-12-09：“盘中不实时重算缠论结构，但还是要及时的展示最新的 K 线走势”，5 秒刷新，未收盘的一根不另外区分样式）：窗口开着、没被遮住时，交易时段（含收盘后 90 秒）每 5 秒取正在看的级别和日线，休市时每个级别只取一次。分钟取腾讯分钟线，日线取腾讯日 K 线（盘中带当天这一根，还能补上上次计算之后的整天，行情快照补不了），不写缓存。Rust `tidemark_structure_live` 把比上次结构更新的 K 线接上、重算均线和 MACD；取回的 K 线和上次结构之间断档，或上次之后有除权（前复权倍率会变），报错让用户重算，不硬接。页面 `TidemarkChart.updateLevel` 只换 K 线和指标，结构、画图、选中和看的位置不动，看着最右边时跟着往右走。

## 后果

`chart/web/sample/` 只供浏览器预览，不入库、不打包。图表库的许可与署名见 [第三方来源说明](../../THIRD_PARTY_NOTICES.md)。
