---
title: "核对中枢候选时要回放同一笔延伸前后的结果"
scope: ["self:structure/czsc-core/src/analyze/structure.rs", "self:structure/czsc-core/tests/test_pen_zones.rs"]
source: ["self:review/user-method.md", "self:.tw/decisions/2026-12-10-zone-entry-origin-opposite-core.md"]
verified: {"self": {"commit": "7443def2537a00f9707293e4b26346ea4f111082", "date": "2026-12-18"}}
guards: ["self:structure/czsc-core/tests/test_pen_zones.rs#extending_the_third_pen_cannot_restore_a_replaced_candidate", "self:structure/czsc-core/tests/test_pen_zones.rs#only_a_detached_overlap_with_an_intact_entry_can_replace_a_candidate"]
tags: ["春秋电子", "Z4", "中枢候选", "反向重叠", "第三笔延伸"]
symbols: ["pen_zone_seed", "PenZoneState", "step_candidate"]
---
# 核对中枢候选时要回放同一笔延伸前后的结果

只在每笔结束时检查，会漏掉同一笔先形成反向重叠、再越过进入笔起点的过程。旧算法先看末笔最终价格能否确认旧候选，导致已经消失的旧候选又成了中枢。

截取同一笔在反向进入笔起点之前、恰好到达起点、越过起点和突破旧候选极值时的行情，分别从头计算。确认独立反向重叠出现后旧候选不会恢复。若笔的起点或此前的笔也被重画，则按新的笔序列重新判断。

## 出现记录

- 2026-12-18，春秋电子 30 分钟。原 Z4 在 B40 到 11.83 时消失，到 12.60 时被旧算法重新确认。改后 B40 延伸至 13.83 仍不恢复，且可以作为下一组的进入笔。
