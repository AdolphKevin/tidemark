---
title: "扩展买点看上涨中枢向上离开后第一次回踩下轨附近"
scope: ["self:review/user-method.md", "self:review/SKILL.md", "self:structure/view/src/points.rs", "self:structure/view/src/lib.rs", "self:structure/view/src/extension_cases.rs"]
source: ["self:review/user-method.md", "self:AGENTS.md", "self:README.md"]
verified: {"self": {"commit": "f8c054539152ca615381167e6ad2dfcfc7df49ab", "date": "2026-12-12"}}
tags: ["中枢扩展买点", "扩展买", "下轨", "低吸", "前高", "二卖", "跌停", "网宿科技", "B35"]
symbols: ["extension_points", "large_move", "rebound", "strengthen_extensions"]
guards: ["self:structure/view/src/extension_cases.rs#first_lower_rail_touch_after_exit_and_failed_rebound", "self:structure/view/src/extension_cases.rs#decline_uses_previous_trading_close_and_the_board_tick", "self:structure/view/src/extension_cases.rs#broken_floor_cannot_move_the_buy_to_a_later_attempt", "self:structure/view/src/extension_cases.rs#rebound_uses_the_formation_high_and_breakout_strength"]
related: ["decisions/2026-12-09-dual-view-structure.md", "decisions/2026-12-10-landing-replay.md"]
---
# 扩展买点看上涨中枢向上离开后第一次回踩下轨附近

用户在 2026-12-12 核对网宿科技 30 分钟 B35 时明确了以下读法。依据见 `review/user-method.md` 的“四、在哪买”“六、买了之后”、样例 M17 和“八、结构读法”中的“五类买点”。

- 先确认上涨中枢已经向上出中枢，再找第一次回踩下轨附近的机会。出中枢前的回落、离开后只回到上轨附近的浅回调都不计。三买后的新中枢也用这条规则，一个中枢只认一次。
- 跌停或跌幅达到 10% 时跌到落点，排除。次级别盘整下或趋势下完成这笔回踩，稳定性更好，不要求每一笔都具备。
- 复盘在中枢下轨和中枢低点之间安排低吸，反弹分别看上轨和构筑中枢的最高点。不能有效越过上轨形成二卖。挑战前高未加速越过时先减仓，涨停或涨幅达到 10% 并突破前高时继续持有。仓位处理只用于复盘，结构图和命令行只标结构和点位。

## 程序如何判定

以下是把定性读法落到 K 线上的取舍，用户没有单独指定数值容差或确认方式。

- 以向上出中枢的笔为界，固定此前构筑中枢的各笔高低点。只在这个中枢仍在延伸时找首次触到下轨的下笔。低点须落在构筑低点到下轨之间，含两端。直接按上涨中枢找，不依赖此前是否识别到二买或三买。
- 首次触轨和笔低点所在的 K 线分别按昨收检查跌幅。不能用跨日整笔累计跌幅代替。图上的标记跟随笔端点，命令行另给首次触轨时间。紧邻次级别有已完成的盘整下或趋势下，且起止分别落在这笔两端的 K 线内，才提高强度。
- 反弹只看紧接的一笔。涨停或涨幅达到 10% 越过前高算强势突破。其余情况下至少有一根同级别 K 线收在上轨之上算有效越过，未越过等顶分型确认后才判二卖。前高取出中枢前的构筑高点，不随离开笔抬高。

## 出现记录

- 2026-12-12，网宿科技 30 分钟。原来从首组三笔末尾数第一笔回调，即使等中枢成立才确认，仍会把标记画回离开前的 B35。B36 向上离开后，B37 只到上轨附近。B39 首次触到下轨 15.28，后来走到 14.90，B40 反弹到 15.69 没过上轨 16.00。用同一组行情分别核对首次到价前、到价时和完整结构。
