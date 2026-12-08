// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

//! Original non-strict analyzer for the frozen pre-MVP regressions.

use super::utils::check_fx;
use crate::objects::{
    bar::{NewBar, NewBarBuilder, NewBarBuilderError, RawBar, Symbol},
    bi::{BI, BIBuilder},
    direction::Direction,
    freq::Freq,
    fx::FX,
    mark::Mark,
};

#[derive(Clone)]
pub(super) struct LegacyCzsc {
    /// 最大允许保留的笔数量
    pub max_bi_num: usize,
    /// 笔的完整分型窗口最小长度；
    /// 起止分型中心之间另有至少 5 根去包含 K 线的固定下限。
    pub min_bi_len: usize,
    /// 原始K线序列
    pub bars_raw: Vec<RawBar>,
    pub bars_ubi: Vec<NewBar>,
    pub bi_list: Vec<BI>,
    pub symbol: Symbol,
    pub freq: Freq,
}

impl LegacyCzsc {
    /// 对齐 Python 同 dt 延伸时的对象共享语义：
    /// 仅同步“被 pop 出来的 last_ubi 对象”在已入笔结构中的镜像副本。
    fn sync_extended_last_ubi_in_bis(&mut self, last_ubi: &NewBar, bar: &RawBar) {
        #[inline]
        fn patch_new_bar_if_same(nb: &mut NewBar, target: &NewBar, bar: &RawBar) {
            if nb == target
                && let Some(last) = nb.elements.last_mut()
                && last.dt == bar.dt
            {
                *last = bar.clone();
            }
        }

        #[inline]
        fn patch_fx_if_same(fx: &mut FX, target: &NewBar, bar: &RawBar) {
            for nb in &mut fx.elements {
                patch_new_bar_if_same(nb, target, bar);
            }
        }

        for bi in &mut self.bi_list {
            for nb in &mut bi.bars {
                patch_new_bar_if_same(nb, last_ubi, bar);
            }
            patch_fx_if_same(&mut bi.fx_a, last_ubi, bar);
            patch_fx_if_same(&mut bi.fx_b, last_ubi, bar);
            for fx in &mut bi.fxs {
                patch_fx_if_same(fx, last_ubi, bar);
            }
        }
    }

    pub fn new(bars_raw: Vec<RawBar>, max_bi_num: usize, min_bi_len: usize) -> Self {
        let mut c = Self {
            max_bi_num,
            min_bi_len,
            bars_raw: Vec::with_capacity(bars_raw.len()), // 预分配容量
            bars_ubi: Vec::with_capacity(bars_raw.len() / 2), // 预估容量
            bi_list: Vec::with_capacity(max_bi_num.min(bars_raw.len() / 10)), // 预估笔数量
            symbol: bars_raw[0].symbol.clone(),
            freq: bars_raw[0].freq,
        };

        for b in bars_raw {
            c.update_bar(b);
        }

        c
    }

    /// 分型列表，包括 bars_ubi 中的分型
    pub fn get_fx_list(&self) -> Vec<FX> {
        let mut fxs = Vec::new();
        for bi_ in self.bi_list.iter() {
            fxs.extend_from_slice(&bi_.fxs[1..]);
        }

        if let Some(ubi_fxs) = self.get_ubi_fxs() {
            for x in ubi_fxs {
                if fxs.is_empty() || x.dt > fxs.last().unwrap().dt {
                    fxs.push(x);
                }
            }
        }
        fxs
    }

    /// 更新分析结果
    ///
    /// :param bar: 单根K线对象
    pub fn update_bar(&mut self, bar: RawBar) {
        // 更新K线序列
        let last_bars = if self.bars_raw.is_empty() || bar.dt != self.bars_raw.last().unwrap().dt {
            self.bars_raw.push(bar.clone());
            vec![bar]
        } else {
            // 当前 bar 是上一根 bar 的时间延伸
            *self.bars_raw.last_mut().unwrap() = bar.clone();
            let last_ubi = self.bars_ubi.pop().unwrap();
            self.sync_extended_last_ubi_in_bis(&last_ubi, &bar);
            let mut last_bars = last_ubi.elements.to_vec();
            assert_eq!(
                bar.dt,
                last_bars.last().unwrap().dt,
                "时间错位: {} != {}",
                bar.dt,
                last_bars.last().unwrap().dt
            );

            *last_bars.last_mut().unwrap() = bar;
            last_bars
        };

        // 去除包含关系
        for bar in last_bars.iter() {
            if self.bars_ubi.len() < 2 {
                self.bars_ubi.push(NewBar::new_from_raw(bar));
            } else {
                let (has_include, k3) = {
                    // 安全获取两个相邻元素的引用
                    let idx = self.bars_ubi.len() - 2;
                    let (_, last_two) = self.bars_ubi.split_at_mut(idx);
                    let k1 = &last_two[0]; // 倒数第二个元素
                    let k2 = &last_two[1]; // 最后一个元素
                    remove_include(k1, k2, bar.clone()).unwrap()
                };
                if has_include {
                    *self.bars_ubi.last_mut().unwrap() = k3;
                } else {
                    self.bars_ubi.push(k3);
                }
            }
        }

        // 更新笔
        self.__update_bi();
        // 根据最大笔数量限制完成 bi_list, bars_raw 序列的数量控制
        if self.bi_list.len() > self.max_bi_num {
            let start_idx = self.bi_list.len() - self.max_bi_num;
            self.bi_list.drain(0..start_idx);
        }

        if !self.bi_list.is_empty() {
            let sdt = self.bi_list.first().unwrap().fx_a.elements[0].dt;
            // 对齐 Python: 取第一个 dt >= sdt 的位置（重复 dt 时必须取最左侧）
            let drain_to = self.bars_raw.partition_point(|bar| bar.dt < sdt);
            self.bars_raw.drain(0..drain_to);
        }
    }

    fn __update_bi(&mut self) -> Option<()> {
        if self.bars_ubi.len() < 3 {
            return None;
        }

        // 查找笔
        if self.bi_list.is_empty() {
            // 第一笔的查找
            let fxs = check_fxs(&self.bars_ubi);

            let first = fxs.first()?;
            let fx_a = fxs
                .iter()
                .filter(|x| x.mark == first.mark)
                .reduce(|acc, x| match first.mark {
                    Mark::D if x.low <= acc.low => x,
                    Mark::G if x.high >= acc.high => x,
                    _ => acc,
                })
                .unwrap_or(first);

            let bars_ubi = self
                .bars_ubi
                .iter()
                .filter(|x| x.dt >= fx_a.elements[0].dt)
                .collect::<Vec<_>>();

            let (bi, bars_ubi_) = check_bi(&bars_ubi, self.min_bi_len);
            if let Some(bi) = bi {
                self.bi_list.push(bi);
            }

            self.bars_ubi = bars_ubi_.iter().map(|&bar| bar.clone()).collect::<Vec<_>>();
            return None;
        }

        // todo log

        // println!(
        //     "dt: {}, 未完成笔延伸数量: {}",
        //     self.bars_ubi.last().unwrap().dt,
        //     self.bars_ubi.len()
        // );
        let (bi, bars_ubi_) = check_bi(&self.bars_ubi, self.min_bi_len);
        if let Some(bi) = bi {
            self.bi_list.push(bi);
        }

        self.bars_ubi = bars_ubi_.to_vec();

        // 后处理：如果当前笔被破坏，将当前笔的bars与bars_ubi进行合并，并丢弃
        let last_bi = self.bi_list.last().unwrap(); // 获取最后一个笔
        let bars_ubi = &self.bars_ubi;

        if bars_ubi.last().is_some()
            && ((last_bi.direction == Direction::Up
                && bars_ubi.last().unwrap().high > last_bi.get_high())
                || (last_bi.direction == Direction::Down
                    && bars_ubi.last().unwrap().low < last_bi.get_low()))
        {
            // 当前笔被破坏，将当前笔的bars与bars_ubi进行合并
            // 使用除了最后两根K线之外的所有K线
            let merge_point = last_bi.bars[last_bi.bars.len() - 2].dt;

            // 创建新的合并后的bars序列
            self.bars_ubi = last_bi.bars[..last_bi.bars.len() - 2]
                .iter()
                .chain(bars_ubi.iter().filter(|x| x.dt >= merge_point))
                .cloned()
                .collect();

            // 移除最后一个笔
            self.bi_list.pop();
        }
        None
    }

    /// 获取 bars_ubi 中的分型
    pub fn get_ubi_fxs(&self) -> Option<Vec<FX>> {
        if self.bars_ubi.is_empty() {
            return None;
        }
        Some(check_fxs(&self.bars_ubi))
    }
}

/// 去除包含关系：输入三根k线，其中k1和k2为没有包含关系的K线，k3为原始K线
/// 处理逻辑如下：
///
/// 1. 首先，通过比较k1和k2的高点(high)的大小关系来确定direction的值。如果k1的高点小于k2的高点，
///    则设定direction为Up；如果k1的高点大于k2的高点，则设定direction为Down；如果k1和k2的高点相等，
///    则创建一个新的K线k4，与k3具有相同的属性，并返回False和k4。
///
/// 2. 接下来，判断k2和k3之间是否存在包含关系。如果存在，则根据direction的值进行处理。
///     - 如果direction为Up，则选择k2和k3中的较大高点作为新K线k4的高点，较大低点作为低点，较大高点所在的时间戳(dt)作为k4的时间戳。
///     - 如果direction为Down，则选择k2和k3中的较小高点作为新K线k4的高点，较小低点作为低点，较小低点所在的时间戳(dt)作为k4的时间戳。
///
/// 3. 根据上述处理得到的高点、低点、开盘价(open_)、收盘价(close)，计算新K线k4的成交量(vol)和成交金额(amount)，
///    并将k2中除了与k3时间戳相同的元素之外的其他元素与k3一起作为k4的元素列表(elements)。
///
/// 4. 返回一个布尔值和新的K线k4。如果k2和k3之间存在包含关系，则返回True和k4；否则返回False和k4，其中k4与k3具有相同的属性。
pub fn remove_include(
    k1: &NewBar,
    k2: &NewBar,
    k3: RawBar,
) -> Result<(bool, NewBar), NewBarBuilderError> {
    // 根据k1和k2的high确定direction
    let direction = if k1.high < k2.high {
        Direction::Up
    } else if k1.high > k2.high {
        Direction::Down
    } else {
        return Ok((false, NewBar::new_from_raw(&k3)));
    };

    // 检查k2和k3是否存在包含关系
    let has_inclusion =
        (k2.high <= k3.high && k2.low >= k3.low) || (k2.high >= k3.high && k2.low <= k3.low);

    if !has_inclusion {
        return Ok((false, NewBar::new_from_raw(&k3)));
    }

    // 处理包含关系
    let (high, low, dt) = match direction {
        Direction::Up => {
            let high = k2.high.max(k3.high);
            let low = k2.low.max(k3.low);
            let dt = if k2.high > k3.high { k2.dt } else { k3.dt };
            (high, low, dt)
        }
        Direction::Down => {
            let high = k2.high.min(k3.high);
            let low = k2.low.min(k3.low);
            let dt = if k2.low < k3.low { k2.dt } else { k3.dt };
            (high, low, dt)
        }
    };

    let (open_, close) = if k3.open > k3.close {
        (high, low)
    } else {
        (low, high)
    };

    let k4 = {
        let k3_dt = k3.dt;
        NewBarBuilder::default()
            .symbol(k2.symbol.clone())
            .id(k2.id)
            .freq(k2.freq)
            .dt(dt)
            .open(open_)
            .close(close)
            .high(high)
            .low(low)
            .vol(k2.vol + k3.vol)
            .amount(k2.amount + k3.amount)
            .elements(
                k2.elements
                    .iter()
                    .take(100)
                    .filter(|x| x.dt != k3_dt)
                    .cloned()
                    .chain(std::iter::once(k3))
                    .collect::<Vec<RawBar>>(),
            )
            .build()?
    };

    Ok((true, k4))
}

///    输入一串无包含关系K线，查找其中所有分型
///
///    函数的主要步骤：
///
///    1. 创建一个空列表`fxs`用于存储找到的分型。
///    2. 遍历`bars`列表中的每个元素（除了第一个和最后一个），并对每三个连续的`NewBar`对象调用`check_fx`函数。
///    3. 如果`check_fx`函数返回一个`FX`对象，检查它的标记是否与`fxs`列表中最后一个`FX`对象的标记相同。如果相同，记录一个错误日志。
///       如果不同，将这个`FX`对象添加到`fxs`列表中。
///    4. 最后返回`fxs`列表，它包含了`bars`列表中所有找到的分型。
///
///    这个函数的主要目的是找出`bars`列表中所有的顶分型和底分型，并确保它们是交替出现的。如果发现连续的两个分型标记相同，它会记录一个错误日志。
///
///    :param bars: 无包含关系K线列表
///    :return: 分型列表
pub fn check_fxs<B: AsRef<NewBar>>(bars: &[B]) -> Vec<FX> {
    let mut fxs: Vec<FX> = Vec::new();
    for window in bars[0..bars.len()].windows(3) {
        if let [k1, k2, k3] = window
            && let Some(fx1) = check_fx(k1.as_ref(), k2.as_ref(), k3.as_ref())
        {
            // 与Python版本保持一致：过滤重复的相同标记分型
            // 默认情况下，fxs本身是顶底交替的，但是对于一些特殊情况下不是这样; 临时强制要求fxs序列顶底交替
            if fxs.len() >= 2 && fx1.mark == fxs.last().unwrap().mark {
                eprintln!(
                    "check_fxs错误: {}，{:?}，{:?}",
                    k2.as_ref().dt,
                    fx1.mark,
                    fxs.last().unwrap().mark
                );
            } else {
                fxs.push(fx1);
            }
        }
    }
    fxs
}

///    输入一串无包含关系K线，查找其中的一笔
///
///    :param bars: 无包含关系K线列表
///    :return:
pub fn check_bi<B>(bars: &[B], min_bi_len: usize) -> (Option<BI>, &[B])
where
    B: AsRef<NewBar>,
{
    check_bi_with_mode(bars, min_bi_len, false)
}

/// 输入一串无包含关系 K 线，按指定口径查找其中的一笔。
///
/// `strict=true` 对应课程第 62、65、77 课的严格笔：除了分型中心跨度外，
/// 起止三 K 线分型窗口必须在方向上彼此分离，结束分型还必须是该笔区间内
/// 的最高或最低分型。默认 `check_bi` 保留上游 CZSC 的兼容口径。
pub fn check_bi_with_mode<B>(bars: &[B], min_bi_len: usize, strict: bool) -> (Option<BI>, &[B])
where
    B: AsRef<NewBar>,
{
    const MIN_CENTER_BARS: usize = 5;

    let fxs = check_fxs(bars);
    if fxs.len() < 2 {
        return (None, bars);
    }

    let fx_a = &fxs[0];
    let (direction, fx_b) = match fx_a.mark {
        Mark::D => {
            // 对齐 Python max(..., key=fx.high):
            // 仅当更高时替换；并列时保留首次出现的候选。
            let mut fx_b: Option<&FX> = None;
            for x in fxs
                .iter()
                .filter(|x| x.mark == Mark::G && x.dt > fx_a.dt && x.fx > fx_a.fx)
            {
                match fx_b {
                    None => fx_b = Some(x),
                    Some(best) if x.high > best.high => fx_b = Some(x),
                    _ => {}
                }
            }
            let fx_b = fx_b.cloned();
            (Direction::Up, fx_b)
        }
        Mark::G => {
            // 对齐 Python min(..., key=fx.low):
            // 仅当更低时替换；并列时保留首次出现的候选。
            let mut fx_b: Option<&FX> = None;
            for x in fxs
                .iter()
                .filter(|x| x.mark == Mark::D && x.dt > fx_a.dt && x.fx < fx_a.fx)
            {
                match fx_b {
                    None => fx_b = Some(x),
                    Some(best) if x.low < best.low => fx_b = Some(x),
                    _ => {}
                }
            }
            let fx_b = fx_b.cloned();
            (Direction::Down, fx_b)
        }
    };

    let fx_b = match fx_b {
        Some(fx) => fx,
        None => return (None, bars),
    };

    // 确定bars_a的起始和结束索引
    let start_dt = fx_a.elements[0].dt;
    let end_dt = fx_b.elements[2].dt;

    let start_idx = bars.partition_point(|bar| bar.as_ref().dt < start_dt);
    let end_idx = bars.partition_point(|bar| bar.as_ref().dt <= end_dt);
    if start_idx >= end_idx {
        return (None, bars);
    }

    let bars_a = &bars[start_idx..end_idx];

    // 分型由左、中、右三根去包含 K 线构成。bars_a 包含了两个分型的
    // 完整窗口，不能仅用它判断端点是否真正分离；否则两个中心之间只有
    // 4 根 K 线时也会因为两侧确认 K 线而凑满默认的 6 根。成笔还要求
    // 起止分型中心之间（含两端）至少有 5 根去包含 K 线。
    let center_start_idx = bars.partition_point(|bar| bar.as_ref().dt < fx_a.dt);
    let center_end_idx = bars.partition_point(|bar| bar.as_ref().dt <= fx_b.dt);
    let center_bar_count = center_end_idx.saturating_sub(center_start_idx);

    // 确定剩余bars_b的起始索引（基于fx_b.elements[0].dt）
    let new_start_dt = fx_b.elements[0].dt;
    let new_start_idx = bars.partition_point(|bar| bar.as_ref().dt < new_start_dt);
    let bars_b = &bars[new_start_idx..];

    // 判断包含关系
    let ab_include = (fx_a.high > fx_b.high && fx_a.low < fx_b.low)
        || (fx_a.high < fx_b.high && fx_a.low > fx_b.low);

    // 课程 04.1：成笔只要求去包含后两端分型完整、中间有独立 K 线、极值跨度至少五根，再核对分型与端点。
    // 严格模式核对两端分型中间那根 K 线：终点整体位于起点的成笔方向一侧（不互相包含）；不再要求两端
    // 三 K 窗口在价格上分离（2026-11-07 用户确认改为课程写法）。
    let strict_direction_ok = if strict {
        match direction {
            Direction::Up => fx_b.high > fx_a.high && fx_b.low > fx_a.low,
            Direction::Down => fx_b.low < fx_a.low && fx_b.high < fx_a.high,
        }
    } else {
        true
    };

    let end_is_peak = if strict {
        let center_slice = &bars[center_start_idx..center_end_idx];
        match direction {
            Direction::Up => center_slice
                .iter()
                .all(|bar| bar.as_ref().high <= fx_b.high),
            Direction::Down => center_slice.iter().all(|bar| bar.as_ref().low >= fx_b.low),
        }
    } else {
        true
    };

    // 检查成笔条件
    if !ab_include
        && strict_direction_ok
        && end_is_peak
        && bars_a.len() >= min_bi_len
        && center_bar_count >= MIN_CENTER_BARS
    {
        let fxs_filtered: Vec<_> = fxs
            .iter()
            .filter(|x| x.dt >= start_dt && x.dt <= end_dt)
            .cloned()
            .collect();

        let bi = BIBuilder::default()
            .symbol(fx_a.symbol.clone())
            .fx_a(fx_a.clone())
            .fx_b(fx_b.clone())
            .fxs(fxs_filtered)
            .direction(direction)
            .bars(
                bars_a
                    .iter()
                    .map(|b| b.as_ref().to_owned())
                    .collect::<Vec<NewBar>>(),
            )
            .build()
            .unwrap();

        (Some(bi), bars_b)
    } else {
        (None, bars)
    }
}
