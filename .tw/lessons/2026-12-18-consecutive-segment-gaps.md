---
title: "连续出现特征序列缺口时，区分反向线段形成和结束"
scope: ["self:structure/czsc-core/src/analyze/segments_chan.rs", "self:structure/czsc-core/tests/core/test_segments.rs", "self:review/user-method.md"]
source: ["self:review/user-method.md"]
verified: {"self": {"commit": "964d8e764c2c0a8f2c98052ced27421e21617cd3", "date": "2026-12-18"}}
guards: ["self:structure/czsc-core/tests/core/test_segments.rs#consecutive_gaps_confirm_both_turns_when_the_next_segment_forms", "self:structure/czsc-core/tests/core/test_segments.rs#consecutive_gaps_still_require_a_valid_reverse_segment"]
tags: ["鼎捷数智", "线段", "特征序列", "连续缺口", "反向线段", "M19"]
symbols: ["find_revert_fractal", "treat_fractal", "confirmed_extreme_evidence"]
---
# 连续出现特征序列缺口时，区分反向线段形成和结束

第一处转折有缺口，向后找反向分型时又遇到缺口。旧算法在第二处递归等待下一次转折，直到第三段结束才有机会确认前两段。第三段一直延伸时，图上就只剩第一段的虚线。

两处转折都已有实际破坏，且中间一段有效时，用后续笔检查第三段是否已经形成。证据够了，在同一笔上确认前两个端点，从第二个端点接着算。第三段仍可延伸。只有一笔反弹、前三笔没有重叠或反向段的起点已经被破坏，都不能这样确认。单次缺口、尚未形成反向段就又创新高或新低的情况仍按原规则判断。

核对时逐根回放第三笔越过第一笔端点的前后，并对照反方向。历史补出线段后编号会顺延，用同一份行情按时间、价格、笔的起止位置核对。

## 出现记录

- 2026-12-18，鼎捷数智 30 分钟，用户确认 M19。B45 越过 B43 的 33.85 后，36.36 和 31.04 两个转折都应确认。B49 延伸到 35.11，B50 仍只有一笔回落。
