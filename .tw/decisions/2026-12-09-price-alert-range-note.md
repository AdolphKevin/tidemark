---
title: "到价提醒带买入区间和备注，复盘的计划经 tidemark-cli 写进提醒"
scope: ["self:alerts/Alerts.swift", "self:watchlist/Models.swift", "self:watchlist/WatchlistWindow.swift", "self:cli/main.swift", "self:app/StatusController.swift", "self:alerts/AlertBadge.swift"]
source: ["self:README.md"]
status: "accepted"
tags: ["到价提醒", "买入区间", "跌破", "失效价", "备注", "买入计划", "tidemark-cli alert", "分布式通知"]
symbols: ["Security", "AlertEvent", "AlertMonitor", "PriceAlertCheck", "WatchlistSync", "AlertEditor", "AlertBadge"]
related: ["rules/price-alert-range.md", "rules/rapid-move-alert.md"]
---
# 到价提醒带买入区间和备注，复盘的计划经 tidemark-cli 写进提醒

用户 2026-12-09 提出：买点是一个区间，不是一个点（奔走型上升中枢的买点在中枢下轨到中枢最低点之间）；到了区间要提醒，并在备注里展示具体的买入计划，收到提醒就能机械操作，不用再去理解一遍结构图。用户同意了三条建议：跌破下沿再提醒一次；备注一只票一条；复盘之后由代理用 `tidemark-cli` 把区间和备注写进提醒。

- 每只票的到价提醒是「涨到」「跌到」「跌破」三个价加一条备注（`alertRise`、`alertFall`、`alertFloor`、`alertNote`）。同时设了「跌到」和「跌破」时，两者之间是买入区间，「跌破」就是失效价。触发规则见 `rules/price-alert-range.md`。
- 备注随这只票的每条到价提醒显示在通知正文第二行起；没有备注时正文仍注明提醒已自动关闭。备注只跟着到价提醒存在：没有任何价格时不能单独设备注，提醒全部触发或清除后备注跟着清除。
- 下拉菜单里看提醒（用户 2026-12-10：“查看某个票的提醒备注比较麻烦”；“不用把提醒价格也放到一级菜单里，这样会影响正常价格跟踪的查看”）：自选行上不写提醒价格，设了到价提醒的票名称后面加一个和上市板块标记同样大小的灰底铃铛（`AlertBadge`）；点这只票，二级菜单最下面显示提醒的价格和备注，超过 300 点宽换行，不能点；放在最下面是为了备注再长也不挪动查看结构、移位、删除这些操作的位置（用户 2026-12-10）。价格用和自选管理窗口相同的简写（`Security.alertSummary`，区间写「↓下沿–上沿」、只剩跌破写「破」）。
- `tidemark-cli alert <代码> ...` 整条替换一只票的到价提醒，`--clear` 清除，不带代码时列出设了提醒的自选。校验和自选管理窗口共用 `PriceAlertCheck`；命令行从腾讯取现价比对，通达信自编指数和取不到现价时只比几个价之间的高低。
- 命令行只写偏好设置域里的 `watchlist` 一项（`CFPreferencesSetAppValue` 再同步），不整域覆盖；写完发分布式通知 `local.tidemark.watchlistChanged`，正在运行的潮痕收到后重画菜单、刷新打开着的自选管理窗口。2026-12-09 实测另一个进程写入后约 0.1–0.3 秒就能读到。
- `TIDEMARK_DEFAULTS_DOMAIN` 让命令行换一个偏好设置域，试命令时不碰真实的自选和提醒。

## 备选
- 只加备注、提醒仍是单个价：一下子低开跌穿失效价时，「跌到」照样提醒，看起来像买点，用户还得回去看结构图；不采用。
- 「涨到」「跌到」各带一条备注：买和卖写在同一条计划里更直接，用户选了一只票一条。
- 由命令行整域写回 `setPersistentDomain`：会把潮痕同时写的其他设置冲掉；改为只写 `watchlist` 一项。

## 后果
- 命令行和潮痕会先读后写同一项 `watchlist`。潮痕在提醒触发、证券改名时也会写，两边恰好在同一刻写时后写的覆盖先写的；个人自用、写入很少，没有加锁。
- 复盘技能的交付多了写入提醒这一步，见 `review/SKILL.md`。
