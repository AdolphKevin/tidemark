# 第三方来源与许可证

## CZSC

`structure/czsc-core/` 从 [chan-product](https://github.com/AdolphKevin/chan-product/tree/d88254520074f8720397bab068fd868d93866343) 的提交 `d88254520074f8720397bab068fd868d93866343` 迁入。该项目的 Rust 核心源自 [waditu/czsc v1.0.1](https://github.com/waditu/czsc/tree/90372af0)（提交 `90372af0`），版权归 zengbin93 所有，采用 Apache License 2.0，并由 chan-product 独立修改。保留原始[版权和许可声明](structure/czsc-core/LICENSE)及 [Apache 2.0 正文](structure/czsc-core/LICENSE-APACHE)。

Tidemark 保留严格成笔、分型强度、线段、笔中枢与预期结构计算，以及相关冻结数据和测试。迁入时删去 Python 绑定、表格和 Arrow 转换、其他分析工具与指标。产品入口接收已有类型的 K 线，在内存中做输入校验，固定使用严格成笔和最小笔长 5。旧默认成笔口径仅编入回归测试。

`structure/view/src/points.rs` 将 chan-product 的 `chan_product/analysis/signals.py`（`czsc-buy-sell/4.2.0`，发布提交 [0146aca05bd263622f318807f87f744a20e8116c](https://github.com/AdolphKevin/chan-product/tree/0146aca05bd263622f318807f87f744a20e8116c)）中的买卖点规则移植到 Rust，沿用 [Apache 2.0](structure/czsc-core/LICENSE-APACHE)。Tidemark 增加两个视角的输出，并将尚未确认的末笔上的点标为候选。移植范围为点位规则与计算依据。

## 线段算法的设计参考

特征序列线段分析由 chan-product 独立实现。设计与测试阶段参照了以下项目的状态组织、缺口处理和完成确认思路。参照范围为设计和交叉验证。

- [Vespa314/chan.py](https://github.com/Vespa314/chan.py/tree/429d6ed3043e27c93a003ba2b10e70a05575e1f5)，MIT，提交 `429d6ed3043e27c93a003ba2b10e70a05575e1f5`，对照 `Seg/SegListChan.py`、`Seg/EigenFX.py`。
- [kldcty/ChanlunX](https://github.com/kldcty/ChanlunX/tree/10ea0b73114474887ebf51e65b2db7f292483165)，MIT，提交 `10ea0b73114474887ebf51e65b2db7f292483165`，用于交叉检查线段边界。

## TradingView Lightweight Charts

`chart/web/vendor/lightweight-charts-5.2.1.standalone.production.js` 是 [TradingView Lightweight Charts™](https://github.com/tradingview/lightweight-charts) v5.2.1 的发布文件，原样使用，版权归 TradingView, Inc. 所有，采用 Apache License 2.0，[许可证正文](chart/web/vendor/lightweight-charts-5.2.1-LICENSE.txt)随文件保留。图表保留库默认显示的 TradingView 署名标识。
