// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

use crate::objects::{
    bar::{NewBar, RawBar},
    bi::{BI, BIBuilder},
    direction::Direction,
    fx::{FX, FXBuilder},
    mark::Mark,
};
use chrono::{DateTime, Utc};

///    查找分型
///
///    函数计算逻辑：
///
///    1. 如果第二个`NewBar`对象的最高价和最低价都高于第一个和第三个`NewBar`对象的对应价格，那么它被认为是顶分型（G）。
///       在这种情况下，函数会创建一个新的`FX`对象，其标记为`Mark.G`，并将其赋值给`fx`。
///
///    2. 如果第二个`NewBar`对象的最高价和最低价都低于第一个和第三个`NewBar`对象的对应价格，那么它被认为是底分型（D）。
///       在这种情况下，函数会创建一个新的`FX`对象，其标记为`Mark.D`，并将其赋值给`fx`。
///
///    3. 函数最后返回`fx`，如果没有找到分型，`fx`将为`None`。
///
///    :param k1: 第一个`NewBar`对象
///    :param k2: 第二个`NewBar`对象
///    :param k3: 第三个`NewBar`对象
///    :return: `FX`对象或`None`
pub fn check_fx(k1: &NewBar, k2: &NewBar, k3: &NewBar) -> Option<FX> {
    // 顶分型判断
    if k1.high < k2.high && k2.high > k3.high && k1.low < k2.low && k2.low > k3.low {
        return Some(
            FXBuilder::default()
                .symbol(k1.symbol.clone())
                .dt(k2.dt)
                .mark(Mark::G)
                .high(k2.high)
                .low(k2.low)
                .fx(k2.high)
                .elements(vec![k1.clone(), k2.clone(), k3.clone()])
                .build()
                .unwrap(),
        );
    }

    // 底分型判断
    if k1.low > k2.low && k2.low < k3.low && k1.high > k2.high && k2.high < k3.high {
        return Some(
            FXBuilder::default()
                .symbol(k1.symbol.clone())
                .dt(k2.dt)
                .mark(Mark::D)
                .high(k2.high)
                .low(k2.low)
                .fx(k2.low)
                .elements(vec![k1.clone(), k2.clone(), k3.clone()])
                .build()
                .unwrap(),
        );
    }

    None
}

/// 合并 K 线里原始 K 线的最高价：包含处理向下合并时取较低的高点，原始高点会被吞掉。
fn raw_high(bar: &NewBar) -> f64 {
    bar.elements
        .iter()
        .map(|raw| raw.high)
        .fold(bar.high, f64::max)
}

/// 合并 K 线里原始 K 线的最低价：包含处理向上合并时取较高的低点，原始低点会被吞掉。
fn raw_low(bar: &NewBar) -> f64 {
    bar.elements
        .iter()
        .map(|raw| raw.low)
        .fold(bar.low, f64::min)
}

/// 合并 K 线里最早达到原始极值的那根原始 K 线的时间。
fn raw_extreme_dt(bar: &NewBar, mark: Mark) -> DateTime<Utc> {
    let target = match mark {
        Mark::G => raw_high(bar),
        Mark::D => raw_low(bar),
    };
    bar.elements
        .iter()
        .find(|raw| match mark {
            Mark::G => raw.high == target,
            Mark::D => raw.low == target,
        })
        .map_or(bar.dt, |raw| raw.dt)
}

/// 合并 K 线里吞掉的原始极值作为分型：顶分型取原始最高价，底分型取原始最低价。
fn absorbed_fx(k1: &NewBar, k2: &NewBar, k3: &NewBar, mark: Mark) -> FX {
    let (high, low, value) = match mark {
        Mark::G => (raw_high(k2), k2.low, raw_high(k2)),
        Mark::D => (k2.high, raw_low(k2), raw_low(k2)),
    };
    FXBuilder::default()
        .symbol(k1.symbol.clone())
        .dt(raw_extreme_dt(k2, mark.clone()))
        .mark(mark)
        .high(high)
        .low(low)
        .fx(value)
        .elements(vec![k1.clone(), k2.clone(), k3.clone()])
        .build()
        .expect("strict fractal is buildable")
}

/// 同一根原始 K 线里先出现哪个极值：阳线先低后高，阴线先高后低。
fn intrabar_rank(bar: &NewBar, fx: &FX) -> (DateTime<Utc>, u8) {
    let bullish = bar
        .elements
        .iter()
        .find(|raw| raw.dt == fx.dt)
        .is_none_or(|raw| raw.close >= raw.open);
    let first = match fx.mark {
        Mark::D => bullish,
        Mark::G => !bullish,
    };
    (fx.dt, if first { 0 } else { 1 })
}

/// 严格笔的分型（用户 2026-11-07：笔的端点是笔内原始极值）。
///
/// 仍在去包含序列上找分型，端点价取中间那根合并 K 线里的原始极值。中间那根吞掉的原始高点（低点）
/// 高过（低过）左右两根的原始高点（低点）时，也记为分型：被包含处理吞掉的极值仍是端点候选。
/// 一根合并 K 线可以同时给出顶和底两个分型，按时间先后排列；并列的原始极值取最左边那根。
fn strict_fxs(k1: &NewBar, k2: &NewBar, k3: &NewBar) -> Vec<FX> {
    let top = raw_high(k2) > raw_high(k1) && raw_high(k2) >= raw_high(k3);
    let bottom = raw_low(k2) < raw_low(k1) && raw_low(k2) <= raw_low(k3);
    let mut out = Vec::with_capacity(2);
    match check_fx(k1, k2, k3) {
        Some(mut fx) => {
            match fx.mark {
                Mark::G if raw_high(k2) > k2.high => {
                    fx.high = raw_high(k2);
                    fx.fx = fx.high;
                    fx.dt = raw_extreme_dt(k2, Mark::G);
                }
                Mark::D if raw_low(k2) < k2.low => {
                    fx.low = raw_low(k2);
                    fx.fx = fx.low;
                    fx.dt = raw_extreme_dt(k2, Mark::D);
                }
                _ => {}
            }
            let other = match fx.mark {
                Mark::G if bottom && raw_low(k2) < k2.low => Some(Mark::D),
                Mark::D if top && raw_high(k2) > k2.high => Some(Mark::G),
                _ => None,
            };
            out.push(fx);
            if let Some(mark) = other {
                out.push(absorbed_fx(k1, k2, k3, mark));
            }
        }
        None => {
            if top {
                out.push(absorbed_fx(k1, k2, k3, Mark::G));
            }
            if bottom {
                out.push(absorbed_fx(k1, k2, k3, Mark::D));
            }
        }
    }
    out.sort_by_key(|fx| intrabar_rank(k2, fx));
    out
}

/// 严格笔两端分型中心在去包含序列里至少相隔的根数（中间至少一根独立 K 线）。
fn pen_distance(min_bi_len: usize) -> usize {
    min_bi_len.saturating_sub(2).max(4)
}

/// Read strict tail pens without waiting for reverse-pen confirmation. The first
/// endpoint preserves the legacy raw extreme; only the last pen may be short.
pub(crate) fn expected_pens(
    raw: &[RawBar],
    merged: &[NewBar],
    fractals: &[FX],
    fixed: &[BI],
    min_bi_len: usize,
) -> Vec<crate::objects::structure::ExpectedPen> {
    use crate::objects::structure::ExpectedPen;
    let Some(last) = fixed.last() else {
        return vec![];
    };
    let origin = (last.end_dt(), last.fx_b.fx);
    let first_mark = if last.direction == Direction::Down {
        Mark::G
    } else {
        Mark::D
    };
    // Strict comparison preserves Python max/min's earliest equal-price bar.
    let extreme = |after, mark: &Mark| {
        raw.iter()
            .filter(|bar| bar.dt > after)
            .reduce(|best, bar| {
                let better = match mark {
                    Mark::G => bar.high > best.high,
                    Mark::D => bar.low < best.low,
                };
                if better { bar } else { best }
            })
            .map(|bar| (bar.dt, if *mark == Mark::G { bar.high } else { bar.low }))
    };
    let Some(first) = extreme(origin.0, &first_mark) else {
        return vec![];
    };
    if first.1 == origin.1 {
        return vec![];
    }
    let complete = |dt, value, mark: &Mark| {
        fractals
            .iter()
            .any(|fx| fx.dt == dt && fx.fx == value && fx.mark == *mark)
    };
    let center = |dt| {
        merged
            .iter()
            .position(|bar| bar.elements.iter().any(|raw| raw.dt == dt))
            .expect("expected endpoint belongs to merged raw history")
    };
    let minimum = pen_distance(min_bi_len);
    let mut ends = vec![(
        first.0,
        first.1,
        first_mark.clone(),
        complete(first.0, first.1, &first_mark),
    )];
    if let Some(first_fx) = fractals
        .iter()
        .find(|fx| fx.dt == first.0 && fx.fx == first.1 && fx.mark == first_mark)
        && center(first.0).saturating_sub(center(origin.0)) >= minimum
    {
        let mut turns = vec![(first_fx.clone(), center(first.0))];
        for fx in fractals.iter().filter(|fx| fx.dt > first.0) {
            let candidate = (fx.clone(), center(fx.dt));
            let last = turns.last().expect("first expected endpoint exists");
            if fx.dt <= last.0.dt {
                continue;
            }
            if fx.mark != last.0.mark {
                // A short opposite fractal is internal movement, not another
                // expected pen. Reuse every strict formation condition; only
                // subsequent reverse-pen confirmation is unnecessary here.
                if strict_pair_is_valid(merged, last, &candidate, minimum) {
                    turns.push(candidate);
                }
            } else if turns.len() > 1
                && beyond(fx, &last.0)
                && strict_pair_is_valid(merged, &turns[turns.len() - 2], &candidate, minimum)
            {
                *turns.last_mut().expect("expected endpoint exists") = candidate;
            }
        }
        ends = turns
            .into_iter()
            .map(|(fx, _)| (fx.dt, fx.fx, fx.mark, true))
            .collect();
    }
    // Only the final pen may end at an unfinished raw extreme. Extending it
    // cannot create another intermediate pen that fails strict formation.
    if ends.len() > 1 {
        let before = ends[ends.len() - 2].0;
        let end = ends.last_mut().expect("expected endpoint exists");
        if let Some((dt, value)) = extreme(before, &end.2)
            && dt > end.0
            && ((end.2 == Mark::G && value > end.1) || (end.2 == Mark::D && value < end.1))
        {
            *end = (dt, value, end.2.clone(), complete(dt, value, &end.2));
        }
    }
    let end = ends.last().expect("expected endpoint exists");
    let previous_time = if ends.len() > 1 {
        ends[ends.len() - 2].0
    } else {
        origin.0
    };
    if end.3 && center(end.0).saturating_sub(center(previous_time)) >= minimum {
        let mark = if end.2 == Mark::G { Mark::D } else { Mark::G };
        if let Some((dt, value)) = extreme(end.0, &mark)
            && ((mark == Mark::G && value > end.1) || (mark == Mark::D && value < end.1))
        {
            ends.push((dt, value, mark.clone(), complete(dt, value, &mark)));
        }
    }
    let mut start = origin;
    ends.into_iter()
        .enumerate()
        .map(|(offset, (dt, value, mark, complete))| {
            let distance = center(dt).saturating_sub(center(start.0));
            let minimum = pen_distance(min_bi_len);
            let missing = minimum.saturating_sub(distance);
            let pen = ExpectedPen {
                id: format!("B{}", fixed.len() + offset),
                index: fixed.len() + offset,
                start_time: start.0,
                end_time: dt,
                start_value: start.1,
                end_value: value,
                direction: if mark == Mark::G {
                    Direction::Up
                } else {
                    Direction::Down
                },
                merged_bar_count: distance + 1,
                min_distance: minimum,
                length_satisfied: missing == 0,
                missing_bars: missing,
                extending: !complete,
                reason: if missing == 0 {
                    "等待反向笔确认"
                } else {
                    "笔长不足"
                }
                .into(),
            };
            start = (dt, value);
            pen
        })
        .collect()
}

/// 强转笔（用户 2026-11-07）：去包含后至少 4 根 K 线，即两端分型中心相隔 3 根、两端分型不共用 K 线。
const STRONG_REVERSAL_DISTANCE: usize = 3;

fn strict_pair_is_valid(
    bars: &[NewBar],
    start: &(FX, usize),
    end: &(FX, usize),
    min_distance: usize,
) -> bool {
    let (start_fx, start_index) = start;
    let (end_fx, end_index) = end;
    if start_fx.mark == end_fx.mark
        || *start_index == 0
        || *end_index + 1 >= bars.len()
        || end_index.saturating_sub(*start_index) < min_distance
    {
        return false;
    }

    // 课程 04.1：两端分型中心相隔足够根数已在上面检查；分型核对只看两端中间那根 K 线：终点整体位于
    // 起点的成笔方向一侧。不再要求两端三 K 窗口在价格上分离（2026-11-07 用户确认）。
    let direction_ok = match start_fx.mark {
        Mark::G => end_fx.low < start_fx.low && end_fx.high < start_fx.high,
        Mark::D => end_fx.high > start_fx.high && end_fx.low > start_fx.low,
    };
    if !direction_ok {
        return false;
    }

    // 两端分型都是笔内极值，按原始 K 线核对（包含处理吞掉的高低点也算）：向下笔中间不得有高过起点、
    // 低过终点的原始 K 线，向上笔反之。
    let interior = &bars[start_index + 1..*end_index];
    match start_fx.mark {
        Mark::G => interior
            .iter()
            .all(|bar| raw_low(bar) >= end_fx.low && raw_high(bar) <= start_fx.high),
        Mark::D => interior
            .iter()
            .all(|bar| raw_high(bar) <= end_fx.high && raw_low(bar) >= start_fx.low),
    }
}

/// 越过：顶分型更高或底分型更低。
fn beyond(fx: &FX, reference: &FX) -> bool {
    match reference.mark {
        Mark::G => fx.high > reference.high,
        Mark::D => fx.low < reference.low,
    }
}

/// `start` 之后、`until` 之前与 `start` 同类且越过它的最极端分型。
fn peak_beyond(indexed: &[(FX, usize)], start: usize, until: usize) -> Option<usize> {
    (start + 1..until)
        .filter(|&i| {
            indexed[i].0.mark == indexed[start].0.mark && beyond(&indexed[i].0, &indexed[start].0)
        })
        .reduce(|best, i| {
            if beyond(&indexed[i].0, &indexed[best].0) {
                i
            } else {
                best
            }
        })
}

/// 笔破坏的处理结果。
enum PenBreak {
    /// 末笔作废，前一笔延伸到极值。
    Extended,
    /// 前一笔延伸后不成立：末笔终点到极值按强转成笔。
    Strong,
    /// 两条路都走不通，结构不变。
    Unchanged,
}

/// 末笔作废、前一笔延伸到 `peak`（笔破坏）。前一笔延伸后不成立，即笔破坏走不通时，改用强转成笔：
/// 反向运动已越过末笔起点，末笔终点到 `peak` 去包含后至少 4 根 K 线就算一笔（用户 2026-11-07）。
fn break_last_pen(
    bars: &[NewBar],
    indexed: &[(FX, usize)],
    endpoints: &mut Vec<usize>,
    peak: usize,
    min_bi_len: usize,
) -> PenBreak {
    let last = *endpoints.last().expect("strict pen has an endpoint");
    let extend_ok = endpoints.iter().rev().nth(2).is_none_or(|&before| {
        strict_pair_is_valid(
            bars,
            &indexed[before],
            &indexed[peak],
            pen_distance(min_bi_len),
        )
    });
    if extend_ok {
        endpoints.pop();
        *endpoints.last_mut().expect("strict pen has an endpoint") = peak;
        return PenBreak::Extended;
    }
    if strict_pair_is_valid(
        bars,
        &indexed[last],
        &indexed[peak],
        STRONG_REVERSAL_DISTANCE,
    ) {
        endpoints.push(peak);
        return PenBreak::Strong;
    }
    PenBreak::Unchanged
}

/// 加入一个已确认分型，按课程严格笔更新端点。返回被改写的第一根笔的位置（笔破坏时前一笔延伸，
/// 它的确认时间要重新计算）；只追加或替换末笔终点时返回 None。
#[allow(clippy::too_many_arguments)]
fn push_strict_fractal(
    bars: &[NewBar],
    indexed: &mut Vec<(FX, usize)>,
    endpoints: &mut Vec<usize>,
    free: &mut Vec<usize>,
    provisional: &mut Option<usize>,
    fx: FX,
    bar_index: usize,
    min_bi_len: usize,
) -> Option<usize> {
    let distance = pen_distance(min_bi_len);
    indexed.push((fx, bar_index));
    let current = indexed.len() - 1;
    if endpoints.is_empty() {
        if let Some(start) = free.iter().copied().find(|start| {
            indexed[*start].0.mark != indexed[current].0.mark
                && strict_pair_is_valid(bars, &indexed[*start], &indexed[current], distance)
        }) {
            endpoints.extend([start, current]);
        } else {
            free.push(current);
        }
        return None;
    }

    let last = *endpoints.last().expect("strict pen has an endpoint");
    if indexed[last].0.mark != indexed[current].0.mark {
        // 已成立的反向笔保留（课程 04.2）：新极值只能从末笔终点接一笔。反向运动已越过末笔起点时，
        // 去包含后 4 根就按强转在分型确认时先画成笔，不等价格回到末笔终点之外（用户 2026-12-08，网宿科技
        // 5 分 17.44→16.50）。这根强转笔在走出下一笔之前是暂定的，被破坏时撤掉，见 [`break_on_raw_bar`]。
        let crosses_start = endpoints
            .iter()
            .rev()
            .nth(1)
            .is_some_and(|&start| beyond(&indexed[current].0, &indexed[start].0));
        let normal = strict_pair_is_valid(bars, &indexed[last], &indexed[current], distance);
        if normal
            || (crosses_start
                && strict_pair_is_valid(
                    bars,
                    &indexed[last],
                    &indexed[current],
                    STRONG_REVERSAL_DISTANCE,
                ))
        {
            endpoints.push(current);
            *provisional = (!normal).then_some(current);
        }
        return None;
    }
    let extends_extreme = match indexed[last].0.mark {
        Mark::G => indexed[current].0.high >= indexed[last].0.high,
        Mark::D => indexed[current].0.low <= indexed[last].0.low,
    };
    if !extends_extreme {
        return None;
    }
    let Some(&start) = endpoints.iter().rev().nth(1) else {
        *endpoints.last_mut().expect("strict pen has an endpoint") = current;
        return None;
    };

    // 笔破坏：末笔起点之后出现过越过起点的反向分型（向下末笔里有高过起点的顶，向上末笔反之），
    // 而它没能从末笔终点接成一笔。末笔若再延伸，起点就不是笔内极值。
    let Some(peak) = peak_beyond(indexed, start, current) else {
        *endpoints.last_mut().expect("strict pen has an endpoint") = current;
        return None;
    };
    let before = endpoints.len();
    match break_last_pen(bars, indexed, endpoints, peak, min_bi_len) {
        PenBreak::Extended => {
            if strict_pair_is_valid(bars, &indexed[peak], &indexed[current], distance) {
                endpoints.push(current);
            }
            Some(before.saturating_sub(3))
        }
        PenBreak::Strong => {
            if strict_pair_is_valid(bars, &indexed[peak], &indexed[current], distance) {
                endpoints.push(current);
            }
            None
        }
        PenBreak::Unchanged => {
            *endpoints.last_mut().expect("strict pen has an endpoint") = current;
            None
        }
    }
}

/// 原始 K 线越过分型：底分型之下或顶分型之上。
fn raw_beyond(raw: &RawBar, fx: &FX) -> bool {
    match fx.mark {
        Mark::D => raw.low < fx.low,
        Mark::G => raw.high > fx.high,
    }
}

/// 笔破坏在价格越过末笔终点的那根原始 K 线上就执行，不等新的分型确认（用户 2026-11-07，雪人集团
/// 11-02）：末笔起点之后已有越过起点的反向分型，这时末笔再延伸，起点就不再是笔内极值。前一笔延伸到
/// 这段极值后回到未完成；从那里起的新笔等分型确认后再核对。返回值同 [`push_strict_fractal`]。
///
/// 分型确认时先画的强转笔（`provisional`）还没走出下一笔，价格就回到它起点之外，强转笔被破坏：撤掉它，
/// 它的起点即末笔终点已被越过，末笔按笔破坏重画（用户 2026-12-09，上证指数 30 分 3649.47→3685.62
/// 之后跌破 3649.47，重画成 3455.04→3685.62）。
fn break_on_raw_bar(
    bars: &[NewBar],
    indexed: &[(FX, usize)],
    endpoints: &mut Vec<usize>,
    provisional: &mut Option<usize>,
    raw: &RawBar,
    min_bi_len: usize,
) -> Option<usize> {
    let undone = match provisional.take() {
        Some(end) if endpoints.last() == Some(&end) => {
            let strong_start = endpoints[endpoints.len() - 2];
            if raw_beyond(raw, &indexed[strong_start].0) {
                endpoints.pop();
                Some(end)
            } else {
                *provisional = Some(end);
                None
            }
        }
        // 强转笔之后已走出下一笔，或终点已延伸成普通笔：不再暂定。
        _ => None,
    };
    let restore = |endpoints: &mut Vec<usize>| {
        if let Some(end) = undone {
            endpoints.push(end);
        }
    };

    let [.., start, last] = endpoints.as_slice() else {
        restore(endpoints);
        return None;
    };
    let (start, last) = (*start, *last);
    if !raw_beyond(raw, &indexed[last].0) {
        restore(endpoints);
        return None;
    }
    let Some(peak) = peak_beyond(indexed, start, indexed.len()) else {
        restore(endpoints);
        return None;
    };
    let before = endpoints.len();
    match break_last_pen(bars, indexed, endpoints, peak, min_bi_len) {
        PenBreak::Extended => Some(before.saturating_sub(3)),
        // 前一笔延伸不成立时按笔破坏的强转重新成笔，此后不再暂定。
        PenBreak::Strong => None,
        PenBreak::Unchanged => {
            restore(endpoints);
            None
        }
    }
}

/// 每次端点变化后同步笔的确认时间：被改写的笔从 `rewrite_from` 起重新计算；除末笔外，后面已有
/// 有效反向笔的笔在此刻确认，末笔保持未完成。
fn sync_confirmations(
    confirmed: &mut Vec<Option<DateTime<Utc>>>,
    rewrite_from: Option<usize>,
    pens: usize,
    now: DateTime<Utc>,
) {
    let old_len = confirmed.len();
    if let Some(index) = rewrite_from {
        confirmed.truncate(index);
    }
    confirmed.resize(pens, None);
    let start = rewrite_from.unwrap_or(old_len.saturating_sub(1));
    for (index, slot) in confirmed.iter_mut().enumerate().skip(start) {
        if index + 1 < pens {
            slot.get_or_insert(now);
        } else {
            *slot = None;
        }
    }
}

/// Complete strict-loop state: keep earlier endpoints so successive pen
/// destruction can rewind. Confirmation is never reconstructed from endpoint time.
#[derive(Debug, Clone)]
pub(crate) struct StrictState {
    pub merged: Vec<NewBar>,
    last_direction: Direction,
    pub indexed: Vec<(FX, usize)>,
    endpoints: Vec<usize>,
    free: Vec<usize>,
    /// 分型确认时先画、还没走出下一笔的强转笔终点（`indexed` 下标）。
    provisional: Option<usize>,
    confirmed_at_by_pen: Vec<Option<DateTime<Utc>>>,
}

impl Default for StrictState {
    fn default() -> Self {
        Self {
            merged: vec![],
            last_direction: Direction::Up,
            indexed: vec![],
            endpoints: vec![],
            free: vec![],
            provisional: None,
            confirmed_at_by_pen: vec![],
        }
    }
}

impl StrictState {
    pub fn advance(&mut self, raw_bars: &[RawBar], min_bi_len: usize) {
        let Self {
            mut merged,
            mut last_direction,
            mut indexed,
            mut endpoints,
            mut free,
            mut provisional,
            mut confirmed_at_by_pen,
        } = std::mem::take(self);
        for raw in raw_bars {
            let appended = if let Some(last) = merged.last_mut() {
                let has_inclusion = (last.high >= raw.high && last.low <= raw.low)
                    || (last.high <= raw.high && last.low >= raw.low);
                if has_inclusion {
                    let one_price_inside = raw.high == raw.low
                        && match last_direction {
                            Direction::Up => raw.high == last.high,
                            Direction::Down => raw.low == last.low,
                        };
                    let (high, low, dt) = if one_price_inside {
                        (last.high, last.low, last.dt)
                    } else {
                        match last_direction {
                            Direction::Up => (
                                last.high.max(raw.high),
                                last.low.max(raw.low),
                                if last.high > raw.high {
                                    last.dt
                                } else {
                                    raw.dt
                                },
                            ),
                            Direction::Down => (
                                last.high.min(raw.high),
                                last.low.min(raw.low),
                                if last.low < raw.low { last.dt } else { raw.dt },
                            ),
                        }
                    };
                    let (open, close) = if raw.open > raw.close {
                        (high, low)
                    } else {
                        (low, high)
                    };
                    last.dt = dt;
                    last.open = open;
                    last.close = close;
                    last.high = high;
                    last.low = low;
                    last.vol += raw.vol;
                    last.amount += raw.amount;
                    last.elements.push(raw.clone());
                    false
                } else {
                    last_direction = if last.high > raw.high && last.low > raw.low {
                        Direction::Down
                    } else {
                        Direction::Up
                    };
                    merged.push(NewBar::new_from_raw(raw));
                    true
                }
            } else {
                merged.push(NewBar::new_from_raw(raw));
                true
            };

            if appended && merged.len() >= 3 {
                let center_index = merged.len() - 2;
                for fx in strict_fxs(
                    &merged[center_index - 1],
                    &merged[center_index],
                    &merged[center_index + 1],
                ) {
                    let rewrite_from = push_strict_fractal(
                        &merged,
                        &mut indexed,
                        &mut endpoints,
                        &mut free,
                        &mut provisional,
                        fx,
                        center_index,
                        min_bi_len,
                    );
                    sync_confirmations(
                        &mut confirmed_at_by_pen,
                        rewrite_from,
                        endpoints.len().saturating_sub(1),
                        raw.dt,
                    );
                }
            }

            // 笔破坏在越过末笔终点的当根原始 K 线执行；延伸后的前一笔回到未完成。
            let rewrite_from = break_on_raw_bar(
                &merged,
                &indexed,
                &mut endpoints,
                &mut provisional,
                raw,
                min_bi_len,
            );
            sync_confirmations(
                &mut confirmed_at_by_pen,
                rewrite_from,
                endpoints.len().saturating_sub(1),
                raw.dt,
            );
        }

        *self = Self {
            merged,
            last_direction,
            indexed,
            endpoints,
            free,
            provisional,
            confirmed_at_by_pen,
        };
    }

    /// 最新结构的笔（用户 2026-12-08：按最新结构展示，后面的 K 线推翻时随重算重画）。最后一根合并
    /// K 线没有右侧 K 线，分型还没确认；它高过（低过）前一根时按分型推一次端点：末笔终点被它越过就
    /// 延伸过去，反向够长就接出新笔，越过末笔起点就按强转或笔破坏处理。只用于展示，状态不变。
    pub fn latest_bis(&self, min_bi_len: usize, now: DateTime<Utc>) -> Vec<BI> {
        let mut state = self.clone();
        let count = state.merged.len();
        if count >= 2 {
            let (previous, last) = (&state.merged[count - 2], &state.merged[count - 1]);
            // 相邻合并 K 线没有包含关系：要么整体更高，要么整体更低。
            let rising = last.high > previous.high;
            let gap = last.high.abs().max(1.0) * 1e-9;
            let mut confirm = last.clone();
            confirm.elements = vec![];
            if rising {
                confirm.high = last.high - gap;
                confirm.low = raw_low(last) - gap;
            } else {
                confirm.low = last.low + gap;
                confirm.high = raw_high(last) + gap;
            }
            confirm.open = confirm.low;
            confirm.close = confirm.high;
            state.merged.push(confirm);
            for fx in strict_fxs(
                &state.merged[count - 2],
                &state.merged[count - 1],
                &state.merged[count],
            ) {
                let rewrite_from = push_strict_fractal(
                    &state.merged,
                    &mut state.indexed,
                    &mut state.endpoints,
                    &mut state.free,
                    &mut state.provisional,
                    fx,
                    count - 1,
                    min_bi_len,
                );
                sync_confirmations(
                    &mut state.confirmed_at_by_pen,
                    rewrite_from,
                    state.endpoints.len().saturating_sub(1),
                    now,
                );
            }
            // 确认用的那根 K 线只参与判断，不进笔的 K 线。
            let mut bis = state.bis(min_bi_len);
            for bi in &mut bis {
                bi.bars.retain(|bar| !bar.elements.is_empty());
            }
            return bis;
        }
        state.bis(min_bi_len)
    }

    pub fn bis(&self, min_bi_len: usize) -> Vec<BI> {
        let bars = &self.merged;
        let indexed = &self.indexed;
        let endpoints = &self.endpoints;
        let confirmed_at_by_pen = &self.confirmed_at_by_pen;
        let distance = pen_distance(min_bi_len);
        let bis = endpoints
            .windows(2)
            .enumerate()
            .map(|(position, pair)| {
                let (fx_a, start_index) = &indexed[pair[0]];
                let (fx_b, end_index) = &indexed[pair[1]];
                let direction = if fx_a.mark == Mark::D {
                    Direction::Up
                } else {
                    Direction::Down
                };
                let inside_fxs = indexed[pair[0]..=pair[1]]
                    .iter()
                    .map(|(fx, _)| fx.clone())
                    .collect::<Vec<_>>();
                // 按普通严格笔不够长、只按强转条件成立的笔。
                let strong_reversal =
                    !strict_pair_is_valid(&bars, &indexed[pair[0]], &indexed[pair[1]], distance);
                BIBuilder::default()
                    .symbol(fx_a.symbol.clone())
                    .fx_a(fx_a.clone())
                    .fx_b(fx_b.clone())
                    .fxs(inside_fxs)
                    .direction(direction)
                    .confirmed_at(confirmed_at_by_pen[position])
                    .strong_reversal(strong_reversal)
                    .bars(bars[start_index - 1..=end_index + 1].to_vec())
                    .build()
                    .expect("validated strict pen is buildable")
            })
            .collect();
        bis
    }
}
