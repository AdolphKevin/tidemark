---
title: "同级别分解先合并所有来源的一类点，再从已确认的点判断二类点"
scope: ["self:structure/view/src/points.rs", "self:structure/view/src/follow_up_cases.rs"]
source: ["self:review/user-method.md", "self:.tw/decisions/2026-12-10-points-after-third.md"]
verified: {"self": {"commit": "e0994cf893a4ed0e0e7f1bd2b1c1af2d24942ed0", "date": "2026-12-12"}}
guards: ["self:structure/view/src/follow_up_cases.rs#first_buy_after_third_sell_seeds_second_and_second_like", "self:structure/view/src/follow_up_cases.rs#confirmation_and_views_stay_separate", "self:structure/view/src/follow_up_cases.rs#first_sell_after_third_buy_seeds_second_sell"]
tags: ["拓维信息", "三卖后的一买", "二买兼三买", "类二买", "二卖", "漏标"]
symbols: ["decompose_points", "pen_third_follow_ups", "second_points", "second_like_points"]
---
# 同级别分解先合并所有来源的一类点，再从已确认的点判断二类点

拓维信息 30 分钟图上，B33 已标一买，B35 只标三买，B37 缺类二买。原来二类点只从普通背驰得到的一类点开始判断，三卖后的一买和三买后的一卖要等这一步结束才加入图中。

核对漏标时，先看一类点的来源和确认时间，再看有没有参与后续判断。按同一视角、同一笔和同一种买卖点合并，保留最早确认时间。二买与三买各自保留，二买可以继续参与类二买判断。

## 出现记录

- 2026-12-12，按拓维信息原始行情截断回放。B35 在底分型确认后同时出现二买和三买，B37 在新中枢成立后标出类二买。把行情上下翻转，验证一卖也能接出二卖。
