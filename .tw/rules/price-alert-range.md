---
title: "买入区间提醒：跌进区间提醒一次，跌破下沿再提醒一次，跌穿只提醒跌破"
scope: ["self:alerts/Alerts.swift", "self:watchlist/Models.swift"]
source: ["self:README.md", "self:.tw/decisions/2026-12-09-price-alert-range-note.md"]
verified: {"self": {"commit": "49cc089fc667e8575a145195018df60a3c92e64d", "date": "2026-12-09"}}
guards: ["self:alerts/tests/AlertTests.swift#entersRangeThenBreaksFloor", "self:alerts/tests/AlertTests.swift#gapBelowRangeOnlyBreaks", "self:alerts/tests/AlertTests.swift#noteClearedWithLastAlert", "self:alerts/tests/AlertTests.swift#settingReplacesWholeAlert", "self:alerts/tests/AlertTests.swift#rangeValidation"]
tags: ["到价提醒", "买入区间", "跌破", "失效价", "备注"]
symbols: ["AlertMonitor", "AlertEvent", "PriceAlertCheck", "Security"]
related: ["decisions/2026-12-09-price-alert-range-note.md"]
---
# 买入区间提醒：跌进区间提醒一次，跌破下沿再提醒一次，跌穿只提醒跌破

到价提醒（`AlertMonitor`）必须保持以下行为：
- 「跌到」是区间上沿，现价不高于它、且不低于「跌破」时提醒「到买入区间 下沿–上沿」，清掉上沿，下沿留着。没设「跌破」时仍是原来的「跌到」提醒。
- 现价低于「跌破」时提醒「跌破 X，计划失效」，清掉下沿；这时上沿还在（一下子跌穿整个区间）也一起清掉，不再发「到买入区间」。
- 「涨到」独立判断，现价不低于它时提醒一次后清除。
- 三个价都清除后备注跟着清除；还剩任何一个价时备注留着，随后面的提醒一起显示。
- 设置时整条替换（`settingPriceAlert`）：没给的项清空，备注去掉首尾空白、空的当没有，没有任何价格时不留备注。
- 校验（`PriceAlertCheck.problem`）：涨到最高、跌破最低，「跌破」要低于「跌到」；涨到要高于现价，跌到、跌破要低于现价；只有备注没有价格时拒绝。

## 依据
用户 2026-12-09：买点是一个区间，收到提醒就要能直接照计划操作。跳空跌穿失效价时如果还发「到买入区间」，会被当成买点。决定和备选见 `decisions/2026-12-09-price-alert-range-note.md`。
