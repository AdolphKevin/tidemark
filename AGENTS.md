# Tidemark 项目规则

本文件是项目规则的唯一来源，`CLAUDE.md` 只引用它。功能、安装与命令行用法以 `README.md` 为准。

Tidemark 是唯一在维护的产品：菜单栏行情与提醒，加上单票结构窗口（日线、30 分、15 分、5 分的 K 线、均线、成交量、MACD、笔、线段、中枢、走势分解、买卖点）、画图导出和 `tidemark-cli`。chan-product 已冻结，只读不改。

## 硬约束

1. **计算只在 Rust**：K 线校验、前复权、分型、笔、线段、中枢（含级别、维持保留）、走势分解、买卖点、均线、MACD 都在 `bars/src/`、`structure/` 的 Rust 里算；Rust 不联网、不读写文件。Swift 只负责取数、缓存、界面和命令行，结果原样交给页面或输出。
2. **结构核心是迁入的，不是重写的**：`structure/czsc-core/` 来自 chan-product，算法、冻结数据和测试随结构纠正才改。结构纠正由用户带证据和预期结构提出（结构窗口画图导出的 JSON，或结构窗口按 N 标出的笔 B、线段 L、中枢 Z 编号，对应 `tidemark-cli structure <代码> --cached --full` 里的 `no`），先对齐预期再动代码；笔、中枢的读法以 `review/user-method.md` 的“八、结构读法”为准。
3. **产品做减法**：选股、结构事件推送、自动跟踪名单不在当前产品里；要加先问用户。只保留产品链路用到的代码；评估结构算法的开发工具 `structure/replay` 不进产品（用户 2026-12-10）。买卖点只在结构窗口和 `tidemark-cli` 里按同级别分解、中枢维持两个视角标出（用户 2026-12-09），不生成仓位或交易指令；读法以 `review/user-method.md` 的“八、结构读法”为准。
4. **计算时机**：结构（分型、笔、线段、中枢）只在加入自选、用户点重算（结构窗口、菜单“重算全部自选的结构”、自选管理窗口多选）时计算，只算已收盘的 K 线。盘中不自动算结构。结构窗口开着时把最新 K 线（含未收盘的一根）接在结构后面显示，只重算均线和 MACD（用户 2026-12-09）。沪深京证券的日线和正在看的分钟线随批量报价更新，分钟线只在打开窗口、切级别、恢复可见、换上重算结果和一根走完时各取一次，通达信自编指数每 5 秒取一次（用户 2026-12-16）。每个交易日收盘后 2 分钟、启动和睡眠唤醒时把自选的分钟线取回来并入缓存，只取数、不算结构（用户 2026-12-13）。分钟线和通达信自编指数日线接不上时保留旧段、记断档。全部历史共用复权基准，各级别的结构、买卖点、均线、MACD 和光标的涨跌幅、振幅只用最后一个断档之后的 K 线（用户 2026-12-16）。
5. **行情来源固定**：沪深京证券的日线只在加入自选、重算时检查通达信离线包。首次取该票的整个成员。已有副本时，只有副本末日落后于最近收盘日才检查版本，版本变化才下载成员，只追加新日子，已存历史不改。收盘截止滤掉新日子时不记新版本。离线包覆盖范围一律以离线包为准，加入自选、重算时清除该范围内的全部增量（用户 2026-12-16）。副本末日之后由腾讯批量报价的当天开高低收量续上（收盘后接得上才写进日线缓存，接续在 Rust 核对），接不上时查腾讯日线补。腾讯日线接口只在加入自选、重算、打开结构窗口时缺日子请求，新低标记每只每天最多自动补一次，失败后自动补全部暂停 30 分钟（用户 2026-12-16）。分钟线取腾讯。除权资料取新浪，等比前复权。腾讯和离线包都没有的通达信自编指数（如 880003），日线和分钟线都取通达信行情服务器，不复权。来源失败如实标在对应级别，不换来源。能不能算结构只看有没有 K 线来源，不按市场前缀限制（用户 2026-12-09）。口径见 `.tw/decisions/2026-12-08-structure-market-data.md`、`.tw/decisions/2026-12-09-structure-any-kline.md`。
6. **非必要不加悬停提示和说明文字**（用户 2026-12-08、12-09）：菜单、窗口和图表页都不加 tooltip、`.help`、`title`。结构图上只放结构、行情读数和状态（复权、计算时间、K 线更新时间、取数失败的原因），标记的含义写在 `README.md`（用户 2026-12-09：备注性的文字影响看结构）；菜单和窗口要说明的写在界面文字或画图的操作提示里。现有的悬停提示只有菜单栏 ⚠︎ 过期提示，用来说明异常状态；结构图光标旁的单根 K 线信息是用户 2026-12-08 要的行情读数，不是说明文字。
7. **目录按业务领域**：`app/`、`watchlist/`、`quotes/`、`alerts/`、`bars/`、`structure/`、`chart/`、`cli/`、`review/`，同领域的 Swift、Rust、网页与测试放在一起，不按语言建目录。

## 命令

```sh
./test.sh                  # 先编 Rust 静态库，再跑 Swift 测试
cargo test --workspace     # Rust 测试
./build.sh                 # 打包 build/Tidemark.app，不安装
```

- `Package.swift` 按文件列出各目标的源文件：新增 Swift 文件要加进对应列表，非 Swift 文件加进排除列表，否则构建报错或文件被编进错误的目标。
- 直接 `swift build` 前先 `cargo build --locked --release -p tidemark-structure --target-dir target`；`build.sh`、`test.sh` 已包含这一步。
- `./build.sh install` 会退出并替换用户正在用的 Tidemark，同时装 `~/.local/bin/tidemark-cli`：先问用户。
- 试 CLI 时用 `TIDEMARK_DATA_DIRECTORY=<临时目录>`，不碰用户的缓存 `~/Library/Application Support/Tidemark/StructureData/`；试 `tidemark-cli alert` 时用 `TIDEMARK_DEFAULTS_DOMAIN=<临时域>`，不碰用户的自选和提醒。
- 改笔、中枢、买卖点的规则，改前改后各跑一次落点回放作对照（用户 2026-12-10：目标是买卖点更准、能赚钱，不是让某一处标出来；回放不选股、不看环境，它的盈亏不是要做成正数的目标）：`tidemark-cli structure --watchlist --cached --full | cargo run --release -p tidemark-replay`。口径是“到落点就买”，说明在 `structure/replay/README.md`。
- 结构页在浏览器里预览：`chart/web/sample/payload.js`（不入库、不打包）写成 `window.TIDEMARK_SAMPLE = <tidemark-cli structure <代码> --full 输出数组的第一项>;`，再打开 `chart/web/index.html`。

## 复盘

用户说复盘时用 `review/` 下的技能 `tidemark-review`（Claude Code 经 `.claude/skills/` 链接）。用户的读盘与买点方法在 `review/user-method.md`，新教的方法、新点名的股票当天按其“怎么记”补进去。

## 验收

需求完成以未参与实现的验收者经真实入口（菜单栏、结构窗口、自选管理窗口、`tidemark-cli`）执行场景、核对结果并留证为准；测试通过只用于交付准备。结构对不对由用户纠正，不在验收范围内。

<!-- team-workflow:guidance:knowledge start -->
## 项目知识

开工前按 team-knowledge 技能读取 `.tw/` 中与任务相关的现行约束、决策和踩过的坑：
`tw brief --task "<任务>" --path <相关路径>`。`tw` 是 PATH 上的启动器；找不到 `tw` 时改用 `python3 <team-knowledge 技能目录>/scripts/tw.py`。
评审改动时以改动的文件作 `--path` 读取，逐条核对其中的规则，评审意见写明不满足哪一条。
完成后按 team-knowledge 技能的规则更新知识（与代码同一个 PR），并运行 `tw check`。
<!-- team-workflow:guidance:knowledge end -->
