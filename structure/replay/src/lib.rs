//! 开发工具：逐根回放结构，按“到落点就买”给落点打分（用户 2026-12-10）。
//! 只用来评估结构算法，不在产品链路里，不给仓位或交易指令。

use std::collections::{BTreeMap, HashMap, HashSet};

use chrono::{Duration, NaiveDate, NaiveDateTime};
use czsc_core::{HigherLevelPen, objects::structure::PenZoneDirection};
use serde::{Deserialize, Serialize};
use tidemark_bars::{Bar, Period, Row, closed_bars};
use tidemark_structure::{LevelStructure, calculation_start, compute_level};

/// `tidemark-cli structure … --full` 输出数组里的一项，只取回放要用的字段。
#[derive(Deserialize)]
pub struct View {
    pub symbol: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub levels: BTreeMap<Period, Level>,
}

#[derive(Deserialize, Default)]
pub struct Level {
    #[serde(default)]
    pub bars: Vec<Row>,
    pub calc_from: Option<String>,
}

/// 一个落点分几批买。用户只说了分批；三批、等距是 Claude 定的。
pub const BATCHES: usize = 3;

/// 一个落点：上涨中枢的下轨和低点之间，分批买（用户 2026-12-10）。
#[derive(Clone, Debug, PartialEq)]
pub struct Plan {
    /// 参照的中枢。
    pub reference: String,
    /// 上轨。买了之后反弹到这里遇阻就卖。
    pub top: f64,
    /// 下轨，从这里开始买。
    pub rail: f64,
    /// 中枢的低点。跌破之后这个落点作废，没买的批次不再买。
    pub floor: f64,
}

impl Plan {
    /// 第 `batch` 批（从 0 起）的买入价：从下轨起向低点等距排开，低点本身不挂。
    pub fn level(&self, batch: usize) -> f64 {
        self.rail - (self.rail - self.floor) * batch as f64 / BATCHES as f64
    }
}

/// 一个卖点，候选的也算：卖点在上涨中产生，不等它确认（用户 2026-12-10）。
/// `top` 是它所在笔端点的时间，和 K 线时间同一格式；`price` 是端点的价。
#[derive(Clone, Debug, PartialEq)]
pub struct Sell {
    pub id: String,
    /// 卖点的类型，如 `sell3`。
    pub kind: String,
    /// 它参照的中枢；类盘背的一卖没有参照中枢。
    pub zone: Option<String>,
    pub top: String,
    pub price: f64,
}

/// 某一根 K 线收盘时，按当时的结构能定出来的落点和已经出现的卖点。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Snapshot {
    pub plans: Vec<Plan>,
    pub sells: Vec<Sell>,
}

/// 买到的一批。
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Trade {
    pub reference: String,
    /// 第几批，从 1 起。
    pub batch: usize,
    pub top: f64,
    pub rail: f64,
    pub floor: f64,
    /// 这一批挂的价。
    pub buy: f64,
    pub entry_time: String,
    pub entry: f64,
    /// 持有期间第一次跌破低点的时间。
    pub broke: Option<String>,
    /// 还持有时为空。
    pub exit_time: Option<String>,
    pub exit: Option<f64>,
    /// 卖出的依据：类型、参照的中枢、价。类型是卖点的种类（如 `sell3`），
    /// 或者反弹遇阻的那条线：`upper` 是中枢上轨，`ma5` 是 5 日线。
    pub sell_kind: Option<String>,
    pub sell_zone: Option<String>,
    pub sell_point: Option<f64>,
    /// 持有的 K 线根数，还持有时算到最后一根。
    pub bars: usize,
    /// 了结的收益，还持有时是按最后一根收盘算的浮动收益。
    pub ret: f64,
    /// 收益减去同一只票、同一级别、同样持有根数的平均涨幅。
    pub excess: Option<f64>,
}

#[derive(Debug, Default, PartialEq)]
pub struct Outcome {
    pub trades: Vec<Trade>,
    /// 定出过多少个落点（一个中枢算一个）。
    pub armed: usize,
    /// 各批里，开盘就在低点之下、没有买的。
    pub gapped: [usize; BATCHES],
}

struct Position {
    trade: Trade,
    index: usize,
    day: NaiveDate,
    /// 买入当天出的卖点，下一个交易日开盘走。
    pending: Option<Sell>,
    /// 买入之后收盘站上过上轨：反弹已经出了中枢，不再按遇阻卖，只按卖点管。
    passed: bool,
}

impl Position {
    fn close(mut self, index: usize, time: &str, price: f64, sell: Sell) -> Trade {
        self.trade.exit_time = Some(time.to_owned());
        self.trade.exit = Some(price);
        self.trade.sell_kind = Some(sell.kind);
        self.trade.sell_zone = sell.zone;
        self.trade.sell_point = Some(sell.price);
        self.trade.bars = index - self.index;
        self.trade.ret = price / self.trade.entry - 1.0;
        self.trade
    }
}

/// 每根 K 线收盘时的 5 日线：前四个交易日的收盘加这一根的收盘，不够五天时为空。
fn five_day_line(bars: &[Bar]) -> Vec<Option<f64>> {
    let mut closes: Vec<f64> = Vec::new();
    let mut day = None;
    let mut last = None;
    bars.iter()
        .map(|bar| {
            let date = bar.end.date();
            if day != Some(date) {
                closes.extend(last);
                day = Some(date);
            }
            let close = bar.row.4;
            last = Some(close);
            (closes.len() >= 4)
                .then(|| (closes[closes.len() - 4..].iter().sum::<f64>() + close) / 5.0)
        })
        .collect()
}

/// 从下方反弹到一条线上遇阻：上一根收在线下，这一根最高碰到了线，收盘又回到线下。
fn stalls_at(line: f64, before: (f64, f64), high: f64, close: f64) -> bool {
    before.0 < before.1 && high >= line && close < line
}

/// 逐根撮合。`snapshot(k)` 给出第 k 根收盘时的落点和卖点，只能用到第 k 根为止的 K 线；
/// 它定的落点从第 k+1 根开始生效。还没有结构时返回 `None`。
///
/// - 到落点就买：收盘在某一批的价位之上，之后最低价跌到这个价位就买这一批，
///   成交价取它和开盘价里低的那个；开盘已在低点之下的不买。
/// - 跌破低点后落点作废，没买的批次不再买；买了的不在下跌里卖。
/// - 买了之后的反弹在中枢上轨或 5 日线遇阻，按当根收盘卖，套利出局（用户 2026-12-10）：
///   只在赚着的时候卖；收盘站上过上轨之后不再按遇阻卖。
/// - 卖在上涨里：买入之后形成的卖点一出现（候选的也算），按当根收盘卖。
///   三卖是最后一次出局的机会，和别的卖点一样在出现时卖。
/// - 一个落点只试一次（user-method 五）：卖出之后再回到这个落点不买。
/// - 买入当天不能卖（T+1）：当天该卖的，下一个交易日开盘卖。
pub fn simulate(
    period: Period,
    bars: &[Bar],
    mut snapshot: impl FnMut(usize) -> Option<Snapshot>,
) -> Outcome {
    let mut outcome = Outcome::default();
    let mut plans: Vec<Plan> = Vec::new();
    let mut armed: Vec<(Plan, usize)> = Vec::new();
    let mut ever_armed: HashSet<String> = HashSet::new();
    let mut used: HashSet<(String, usize)> = HashSet::new();
    let mut dead: HashSet<String> = HashSet::new();
    let mut known_sells: Option<HashSet<String>> = None;
    let mut open: Vec<Position> = Vec::new();
    let ma5 = five_day_line(bars);

    for (index, bar) in bars.iter().enumerate() {
        let (open_price, high, low, close) = (bar.row.1, bar.row.2, bar.row.3, bar.row.4);
        let day = bar.end.date();
        let time = period.format(bar.end);

        for mut position in std::mem::take(&mut open) {
            match position.pending.take() {
                Some(sell) if day > position.day => {
                    dead.insert(position.trade.reference.clone());
                    outcome
                        .trades
                        .push(position.close(index, &time, open_price, sell));
                }
                pending => {
                    position.pending = pending;
                    if low < position.trade.floor && position.trade.broke.is_none() {
                        position.trade.broke = Some(time.clone());
                    }
                    open.push(position);
                }
            }
        }

        for (plan, batch) in std::mem::take(&mut armed) {
            let key = (plan.reference.clone(), batch);
            if dead.contains(&plan.reference) || used.contains(&key) {
                continue;
            }
            let buy = plan.level(batch);
            if open_price < plan.floor {
                used.insert(key);
                outcome.gapped[batch] += 1;
            } else if low <= buy {
                used.insert(key);
                open.push(Position {
                    trade: Trade {
                        reference: plan.reference,
                        batch: batch + 1,
                        top: plan.top,
                        rail: plan.rail,
                        floor: plan.floor,
                        buy,
                        entry_time: time.clone(),
                        entry: open_price.min(buy),
                        broke: (low < plan.floor).then(|| time.clone()),
                        exit_time: None,
                        exit: None,
                        sell_kind: None,
                        sell_zone: None,
                        sell_point: None,
                        bars: 0,
                        ret: 0.0,
                        excess: None,
                    },
                    index,
                    day,
                    pending: None,
                    passed: false,
                });
            }
        }
        for plan in &plans {
            if low < plan.floor {
                dead.insert(plan.reference.clone());
            }
        }

        // 买入次日起，赚着的时候反弹在中枢上轨或 5 日线遇阻就卖。
        let before = index
            .checked_sub(1)
            .map(|last| (bars[last].row.4, ma5[last]));
        for mut position in std::mem::take(&mut open) {
            let top = position.trade.top;
            let watching = day > position.day
                && position.pending.is_none()
                && !position.passed
                && close > position.trade.entry;
            let stalled = before.filter(|_| watching).and_then(|(last, line_before)| {
                if stalls_at(top, (last, top), high, close) {
                    return Some(("upper", top));
                }
                let line = ma5[index]?;
                stalls_at(line, (last, line_before?), high, close).then_some(("ma5", line))
            });
            position.passed |= close >= top;
            match stalled {
                Some((kind, line)) => {
                    dead.insert(position.trade.reference.clone());
                    let sell = Sell {
                        id: String::new(),
                        kind: kind.to_owned(),
                        zone: (kind == "upper").then(|| position.trade.reference.clone()),
                        top: time.clone(),
                        price: line,
                    };
                    outcome
                        .trades
                        .push(position.close(index, &time, close, sell));
                }
                None => open.push(position),
            }
        }

        let Some(snapshot) = snapshot(index) else {
            plans.clear();
            continue;
        };
        match known_sells.as_mut() {
            // 第一次有结构时，之前的卖点都算已知，不触发卖出。
            None => known_sells = Some(snapshot.sells.into_iter().map(|sell| sell.id).collect()),
            Some(known) => {
                for sell in snapshot.sells {
                    if !known.insert(sell.id.clone()) {
                        continue;
                    }
                    for mut position in std::mem::take(&mut open) {
                        // 买入之前的高点后来被认成卖点，不是这次买入的卖点。
                        if sell.top <= position.trade.entry_time || position.pending.is_some() {
                            open.push(position);
                        } else if day <= position.day {
                            position.pending = Some(sell.clone());
                            open.push(position);
                        } else {
                            dead.insert(position.trade.reference.clone());
                            outcome
                                .trades
                                .push(position.close(index, &time, close, sell.clone()));
                        }
                    }
                }
            }
        }

        plans = snapshot
            .plans
            .into_iter()
            .filter(|plan| plan.floor < plan.rail && !dead.contains(&plan.reference))
            .collect();
        for plan in &plans {
            let before = armed.len();
            armed.extend(
                (0..BATCHES)
                    .filter(|batch| {
                        close > plan.level(*batch)
                            && !used.contains(&(plan.reference.clone(), *batch))
                    })
                    .map(|batch| (plan.clone(), batch)),
            );
            if armed.len() > before && ever_armed.insert(plan.reference.clone()) {
                outcome.armed += 1;
            }
        }
    }

    if let Some(last) = bars.last() {
        for mut position in open {
            position.trade.bars = bars.len() - 1 - position.index;
            position.trade.ret = last.row.4 / position.trade.entry - 1.0;
            outcome.trades.push(position.trade);
        }
    }
    outcome
        .trades
        .sort_by(|a, b| (&a.entry_time, a.batch).cmp(&(&b.entry_time, b.batch)));
    outcome
}

/// 从一个级别当时的结构定落点，并列出已经出现的卖点。
///
/// 落点只取上涨中枢：当前走势的最后一个中枢和还在维持的旧中枢（已成立的，不含候选）；
/// 走势被打穿、又不在维持里的中枢不再当参照。低点取中枢构件的最低点。
pub fn snapshot(level: &LevelStructure) -> Snapshot {
    let analysis = &level.analysis;
    let mut plans = Vec::new();
    let last = analysis.zones.len().checked_sub(1);
    for (index, zone) in analysis.zones.iter().enumerate() {
        let maintained = zone
            .maintenance
            .as_ref()
            .is_some_and(|kept| kept.to.is_none());
        let current = Some(index) == last && zone.break_component.is_none();
        if zone.evidence.direction != PenZoneDirection::Up || (!current && !maintained) {
            continue;
        }
        let floor = analysis
            .bis
            .get(zone.component_start..=zone.component_end)
            .into_iter()
            .flatten()
            .map(|pen| pen.fx_a.fx.min(pen.fx_b.fx))
            .fold(f64::INFINITY, f64::min);
        plans.push(Plan {
            reference: zone.id().to_string(),
            top: zone.high,
            rail: zone.low,
            floor,
        });
    }

    let sells = level
        .points
        .iter()
        .filter_map(|point| {
            let kind = point["kind"]
                .as_str()
                .filter(|kind| kind.starts_with("sell"))?;
            let time = point["t"].as_str()?;
            Some(Sell {
                id: format!(
                    "{time}|{kind}|{}|{}|{}",
                    point["view"], point["scope"], point["zone"]
                ),
                kind: kind.to_owned(),
                zone: point["zone"].as_i64().map(|zone| zone.to_string()),
                top: time.to_owned(),
                price: point["price"].as_f64()?,
            })
        })
        .collect();
    Snapshot { plans, sells }
}

#[derive(Clone, Copy, Debug)]
pub struct Options {
    /// 每个级别至少有这么多根 K 线之后才开始定落点。
    pub warmup: usize,
}

impl Default for Options {
    fn default() -> Self {
        Self { warmup: 120 }
    }
}

pub struct LevelReport {
    pub symbol: String,
    pub name: String,
    pub period: Period,
    pub bars: usize,
    /// 结构或买卖点算不出来的根数，这些根上不定落点。
    pub errors: usize,
    pub outcome: Outcome,
}

/// 一只票的各个级别从大到小逐根回放。每根 K 线收盘时只用当时已收盘的 K 线算结构，
/// 小级别用到的大一级别的笔也取当时的。
pub fn replay(mut view: View, options: Options) -> Result<Vec<LevelReport>, String> {
    let mut levels = Vec::new();
    for period in Period::ALL {
        if let Some(level) = view.levels.remove(&period) {
            let context = |error: String| format!("{} {}：{error}", view.symbol, period.label());
            let mut bars = closed_bars(level.bars, period, NaiveDateTime::MAX).map_err(context)?;
            let start = calculation_start(&bars, level.calc_from.as_deref()).map_err(context)?;
            if !bars.is_empty() {
                bars.drain(..start);
                levels.push((period, bars));
            }
        }
    }

    let mut reports = Vec::new();
    let mut higher: Vec<(NaiveDateTime, Vec<HigherLevelPen>)> = Vec::new();
    for (position, (period, bars)) in levels.iter().enumerate() {
        // 只留小级别用得到的那一段，日线全历史不必都留。
        let keep_from = levels[position + 1..]
            .iter()
            .filter_map(|(_, lower)| lower.first())
            .map(|bar| bar.end - Duration::days(30))
            .min();
        let mut own = Vec::new();
        let mut errors = 0;
        let mut outcome = simulate(*period, bars, |index| {
            if index + 1 < options.warmup {
                return None;
            }
            let end = bars[index].end;
            let known = higher.partition_point(|(time, _)| *time <= end);
            let pens = known
                .checked_sub(1)
                .map_or(&[][..], |last| higher[last].1.as_slice());
            match compute_level(*period, &view.symbol, &bars[..=index], pens) {
                Ok(level) => {
                    let result = snapshot(&level);
                    if keep_from.is_some_and(|from| end >= from) {
                        own.push((end, level.pens));
                    }
                    Some(result)
                }
                Err(_) => {
                    errors += 1;
                    None
                }
            }
        });
        add_excess(&mut outcome.trades, bars, options.warmup);
        reports.push(LevelReport {
            symbol: view.symbol.clone(),
            name: view.name.clone(),
            period: *period,
            bars: bars.len(),
            errors,
            outcome,
        });
        higher = own;
    }
    Ok(reports)
}

fn add_excess(trades: &mut [Trade], bars: &[Bar], warmup: usize) {
    let mut drift: HashMap<usize, Option<f64>> = HashMap::new();
    for trade in trades.iter_mut().filter(|trade| trade.exit.is_some()) {
        let held = trade.bars;
        let average = *drift.entry(held).or_insert_with(|| {
            let returns: Vec<f64> = (warmup.min(bars.len())..bars.len().saturating_sub(held))
                .map(|index| bars[index + held].row.4 / bars[index].row.4 - 1.0)
                .collect();
            (!returns.is_empty()).then(|| returns.iter().sum::<f64>() / returns.len() as f64)
        });
        trade.excess = average.map(|average| trade.ret - average);
    }
}

/// 一个级别上某一批（或各批合计）的汇总。比率和均值在没有样本时为空。
#[derive(Debug, PartialEq, Serialize)]
pub struct Summary {
    pub level: &'static str,
    /// 第几批，从 1 起；合计行为空。
    pub batch: Option<usize>,
    /// 这个级别定出过的落点数（一个中枢算一个），各行相同。
    pub armed: usize,
    /// 买到的批数。
    pub reached: usize,
    pub gapped: usize,
    /// 已卖出的。
    pub closed: usize,
    pub win_rate: Option<f64>,
    pub average_win: Option<f64>,
    pub average_loss: Option<f64>,
    pub expectancy: Option<f64>,
    pub excess: Option<f64>,
    /// 买到的里面，持有期间跌破过低点的比例。
    pub broke_rate: Option<f64>,
    /// 已卖出的里面，反弹在中枢上轨或 5 日线遇阻卖出的比例。
    pub stalled_rate: Option<f64>,
    /// 已卖出的里面，卖在三卖上的比例：跌出中枢、反抽回不到中枢内的（用户 2026-12-10）。
    pub third_sell_rate: Option<f64>,
    /// 卖出价比所依据的卖点的价低多少。
    pub below_sell_point: Option<f64>,
    pub average_bars: Option<f64>,
    /// 还持有的。
    pub open: usize,
}

pub fn summarize(reports: &[LevelReport]) -> Vec<Summary> {
    let mut rows = Vec::new();
    for period in Period::ALL {
        let level: Vec<_> = reports.iter().filter(|r| r.period == period).collect();
        let armed: usize = level.iter().map(|r| r.outcome.armed).sum();
        if armed == 0 {
            continue;
        }
        for batch in (1..=BATCHES).map(Some).chain([None]) {
            let trades: Vec<_> = level
                .iter()
                .flat_map(|r| &r.outcome.trades)
                .filter(|trade| batch.is_none_or(|batch| trade.batch == batch))
                .collect();
            let gapped = level
                .iter()
                .flat_map(|r| r.outcome.gapped.iter().enumerate())
                .filter(|(index, _)| batch.is_none_or(|batch| index + 1 == batch))
                .map(|(_, count)| count)
                .sum();
            let closed: Vec<_> = trades.iter().filter(|t| t.exit.is_some()).collect();
            let mean = |values: Vec<f64>| {
                (!values.is_empty()).then(|| values.iter().sum::<f64>() / values.len() as f64)
            };
            rows.push(Summary {
                level: period.label(),
                batch,
                armed,
                reached: trades.len(),
                gapped,
                closed: closed.len(),
                win_rate: mean(
                    closed
                        .iter()
                        .map(|t| f64::from(u8::from(t.ret > 0.0)))
                        .collect(),
                ),
                average_win: mean(closed.iter().map(|t| t.ret).filter(|r| *r > 0.0).collect()),
                average_loss: mean(closed.iter().map(|t| t.ret).filter(|r| *r <= 0.0).collect()),
                expectancy: mean(closed.iter().map(|t| t.ret).collect()),
                excess: mean(closed.iter().filter_map(|t| t.excess).collect()),
                broke_rate: mean(
                    trades
                        .iter()
                        .map(|t| f64::from(u8::from(t.broke.is_some())))
                        .collect(),
                ),
                stalled_rate: mean(
                    closed
                        .iter()
                        .map(|t| {
                            let stalled = matches!(t.sell_kind.as_deref(), Some("upper" | "ma5"));
                            f64::from(u8::from(stalled))
                        })
                        .collect(),
                ),
                third_sell_rate: mean(
                    closed
                        .iter()
                        .map(|t| f64::from(u8::from(t.sell_kind.as_deref() == Some("sell3"))))
                        .collect(),
                ),
                below_sell_point: mean(
                    closed
                        .iter()
                        .filter_map(|t| Some(t.exit? / t.sell_point? - 1.0))
                        .collect(),
                ),
                average_bars: mean(closed.iter().map(|t| t.bars as f64).collect()),
                open: trades.len() - closed.len(),
            });
        }
    }
    rows
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 每天一根：`(开, 高, 低, 收)`，从 2026-01-05 起逐日。
    fn days(prices: &[(f64, f64, f64, f64)]) -> Vec<Bar> {
        let start = NaiveDate::from_ymd_opt(2026, 1, 5).unwrap();
        let rows = prices
            .iter()
            .enumerate()
            .map(|(index, &(open, high, low, close))| {
                let day = start + Duration::days(index as i64);
                Row(
                    day.format("%Y-%m-%d").to_string(),
                    open,
                    high,
                    low,
                    close,
                    100.0,
                )
            })
            .collect();
        closed_bars(rows, Period::Daily, NaiveDateTime::MAX).unwrap()
    }

    /// 上轨 12.0、下轨 10.0、低点 9.1：三批挂在 10.0、9.7、9.4。
    fn plan() -> Plan {
        Plan {
            reference: "z".into(),
            top: 12.0,
            rail: 10.0,
            floor: 9.1,
        }
    }

    /// 每根都给同一个落点，卖点按 `sells` 里的 `(第几根出现, 卖点所在的日期)`，价都记 11.2。
    fn run(bars: &[Bar], sells: &[(usize, &str)]) -> Outcome {
        simulate(Period::Daily, bars, |index| {
            Some(Snapshot {
                plans: vec![plan()],
                sells: sells
                    .iter()
                    .filter(|(seen, _)| *seen <= index)
                    .map(|(seen, top)| Sell {
                        id: format!("{seen}"),
                        kind: "sell1".into(),
                        zone: None,
                        top: (*top).to_owned(),
                        price: 11.2,
                    })
                    .collect(),
            })
        })
    }

    fn entries(outcome: &Outcome) -> Vec<(usize, &str, f64)> {
        outcome
            .trades
            .iter()
            .map(|trade| {
                (
                    trade.batch,
                    trade.entry_time.as_str(),
                    (trade.entry * 100.0).round() / 100.0,
                )
            })
            .collect()
    }

    #[test]
    fn buys_each_batch_when_the_price_falls_to_it() {
        let bars = days(&[
            (10.6, 10.8, 10.4, 10.5),
            (10.3, 10.4, 9.6, 9.8),
            (9.8, 9.9, 9.3, 9.5),
        ]);
        let outcome = run(&bars, &[]);
        assert_eq!(outcome.armed, 1);
        assert_eq!(
            entries(&outcome),
            [
                (1, "2026-01-06", 10.0),
                (2, "2026-01-06", 9.7),
                (3, "2026-01-07", 9.4)
            ]
        );
        // 没有卖点：都还持有，收益按最后一根收盘算。
        let first = &outcome.trades[0];
        assert_eq!((first.exit, first.broke.as_deref()), (None, None));
        assert!((first.ret - (9.5 / 10.0 - 1.0)).abs() < 1e-12);
        assert_eq!(first.bars, 1);
    }

    #[test]
    fn fills_at_the_open_when_it_gaps_into_the_range() {
        let bars = days(&[(10.6, 10.8, 10.4, 10.5), (9.6, 9.9, 9.5, 9.8)]);
        assert_eq!(
            entries(&run(&bars, &[])),
            [(1, "2026-01-06", 9.6), (2, "2026-01-06", 9.6)]
        );
    }

    #[test]
    fn only_arms_the_batches_the_close_is_above() {
        // 收盘 9.8 已经在下轨之下：第一批不挂，之后最低 9.65 只买到第二批。
        let bars = days(&[(10.1, 10.2, 9.75, 9.8), (9.8, 10.3, 9.65, 10.2)]);
        assert_eq!(entries(&run(&bars, &[])), [(2, "2026-01-06", 9.7)]);
    }

    #[test]
    fn voids_the_landing_when_it_opens_below_the_low() {
        let bars = days(&[
            (10.6, 10.8, 10.4, 10.5),
            (9.0, 10.6, 8.9, 10.5),
            (10.4, 10.5, 9.5, 9.8),
        ]);
        let outcome = run(&bars, &[]);
        assert!(outcome.trades.is_empty());
        assert_eq!(outcome.gapped, [1, 1, 1]);
    }

    #[test]
    fn stops_buying_once_the_low_breaks_and_sells_in_the_next_rise() {
        let bars = days(&[
            (10.6, 10.8, 10.4, 10.5),
            (10.3, 10.4, 9.8, 9.9),
            (9.9, 9.95, 9.72, 9.75),
            (9.0, 9.3, 8.8, 9.2),
            (9.3, 10.2, 9.2, 10.1),
            (10.0, 10.1, 9.3, 9.5),
        ]);
        // 第一批买在 10.0；01-08 开盘就在低点之下，后两批作废，第一批不在下跌里卖。
        // 01-09 反弹里出了卖点，按那天收盘卖；之后再跌回区间也不买。
        let outcome = run(&bars, &[(4, "2026-01-09")]);
        assert_eq!(outcome.gapped, [0, 1, 1]);
        let [trade] = outcome.trades.as_slice() else {
            panic!("{:?}", outcome.trades)
        };
        assert_eq!((trade.batch, trade.entry), (1, 10.0));
        assert_eq!(trade.broke.as_deref(), Some("2026-01-08"));
        assert_eq!(trade.exit_time.as_deref(), Some("2026-01-09"));
        assert_eq!((trade.exit, trade.sell_point), (Some(10.1), Some(11.2)));
        assert_eq!(trade.sell_kind.as_deref(), Some("sell1"));
        assert_eq!(trade.bars, 3);
        assert!((trade.ret - 0.01).abs() < 1e-9);
    }

    #[test]
    fn tries_a_landing_once() {
        let bars = days(&[
            (10.6, 10.8, 10.4, 10.5),
            (10.3, 10.4, 9.8, 9.9),
            (10.0, 11.2, 9.9, 11.0),
            (11.0, 11.1, 10.4, 10.5),
            (10.3, 10.4, 9.3, 9.6),
        ]);
        // 买入之前的高点（01-05）后来被认成卖点，不算；01-07 的卖点当根出现，按当根收盘卖。
        let outcome = run(&bars, &[(1, "2026-01-05"), (2, "2026-01-07")]);
        let [trade] = outcome.trades.as_slice() else {
            panic!("{:?}", outcome.trades)
        };
        assert_eq!(trade.exit_time.as_deref(), Some("2026-01-07"));
        assert_eq!(trade.exit, Some(11.0));

        // 回放开始时已经有的卖点不触发卖出：三批都买到，都还持有。
        let known = run(&bars, &[(0, "2026-01-07")]);
        assert_eq!(known.trades.len(), 3);
        assert!(known.trades.iter().all(|trade| trade.exit.is_none()));
    }

    /// 高位三天之后急跌，第 4 根买到第一批 10.0，收 10.05，5 日线在 10.65。
    fn slide() -> Vec<(f64, f64, f64, f64)> {
        vec![
            (10.7, 10.9, 10.6, 10.8),
            (10.8, 11.0, 10.7, 10.9),
            (10.9, 11.1, 10.8, 11.0),
            (11.0, 11.0, 10.4, 10.5),
            (10.4, 10.5, 9.9, 10.05),
        ]
    }

    fn exits(outcome: &Outcome) -> Vec<(Option<&str>, Option<&str>, Option<f64>)> {
        outcome
            .trades
            .iter()
            .map(|trade| {
                (
                    trade.exit_time.as_deref(),
                    trade.sell_kind.as_deref(),
                    trade.exit,
                )
            })
            .collect()
    }

    #[test]
    fn sells_when_the_rebound_stalls_at_the_five_day_line() {
        // 第 5 根的 5 日线是 10.55：最高 10.7 碰到了，收 10.3 没站上，比买入价高。
        let mut prices = slide();
        prices.push((10.1, 10.7, 10.0, 10.3));
        let outcome = run(&days(&prices), &[]);
        assert_eq!(
            exits(&outcome),
            [(Some("2026-01-10"), Some("ma5"), Some(10.3))]
        );
        let line = outcome.trades[0].sell_point.unwrap();
        assert_eq!((line * 100.0).round(), 1055.0);
    }

    #[test]
    fn holds_when_it_closes_above_the_five_day_line() {
        let mut prices = slide();
        prices.push((10.1, 10.8, 10.0, 10.7));
        assert_eq!(exits(&run(&days(&prices), &[])), [(None, None, None)]);
    }

    #[test]
    fn holds_when_the_rebound_stalls_below_the_entry() {
        // 碰到 5 日线 10.47 又收不上去，但收 9.9 在买入价之下：不是套利，不卖。
        let mut prices = slide();
        prices.push((10.05, 10.6, 9.8, 9.9));
        assert_eq!(exits(&run(&days(&prices), &[])), [(None, None, None)]);
    }

    #[test]
    fn sells_when_the_rebound_stalls_at_the_upper_rail() {
        let mut prices = slide();
        prices.extend([(10.1, 10.8, 10.0, 10.7), (10.7, 12.1, 10.6, 11.8)]);
        let outcome = run(&days(&prices), &[]);
        assert_eq!(
            exits(&outcome),
            [(Some("2026-01-11"), Some("upper"), Some(11.8))]
        );
    }

    #[test]
    fn stops_selling_on_stalls_once_it_has_closed_above_the_upper_rail() {
        // 第 6 根收 12.2 站上了上轨；之后跌回 5 日线下方再反弹遇阻，也不按遇阻卖。
        let mut prices = slide();
        prices.extend([
            (10.1, 10.8, 10.0, 10.7),
            (10.7, 12.3, 10.6, 12.2),
            (12.0, 12.1, 10.4, 10.5),
            (10.5, 11.4, 10.4, 10.6),
        ]);
        assert_eq!(exits(&run(&days(&prices), &[])), [(None, None, None)]);
    }

    #[test]
    fn cannot_sell_on_the_day_it_buys() {
        let rows = [
            ("2026-01-05 10:00", 10.6, 10.8, 10.4, 10.5),
            ("2026-01-05 10:30", 10.3, 10.4, 9.8, 10.2),
            ("2026-01-05 11:00", 10.2, 10.9, 10.2, 10.8),
            ("2026-01-05 11:30", 10.8, 10.9, 10.6, 10.7),
            ("2026-01-06 10:00", 10.5, 10.6, 10.4, 10.5),
        ]
        .map(|(time, open, high, low, close)| Row(time.into(), open, high, low, close, 100.0));
        let bars = closed_bars(rows.to_vec(), Period::ThirtyMinutes, NaiveDateTime::MAX).unwrap();
        let outcome = simulate(Period::ThirtyMinutes, &bars, |index| {
            Some(Snapshot {
                plans: vec![plan()],
                sells: (index >= 3)
                    .then(|| Sell {
                        id: "top".into(),
                        kind: "sell1".into(),
                        zone: None,
                        top: "2026-01-05 11:00".into(),
                        price: 10.9,
                    })
                    .into_iter()
                    .collect(),
            })
        });
        let trade = &outcome.trades[0];
        assert_eq!(trade.entry_time, "2026-01-05 10:30");
        assert_eq!(trade.exit_time.as_deref(), Some("2026-01-06 10:00"));
        assert_eq!((trade.exit, trade.sell_point), (Some(10.5), Some(10.9)));
    }

    fn fixture(count: usize) -> View {
        let rows: Vec<Row> =
            include_str!("../../czsc-core/tests/fixtures/sz300017_30m_qfq_20261208.csv")
                .lines()
                .skip(1)
                .take(count)
                .map(|line| {
                    let cells: Vec<&str> = line.split(',').collect();
                    let price = |index: usize| cells[index].parse::<f64>().unwrap();
                    // dt,symbol,open,close,high,low,vol,amount
                    Row(
                        cells[0][..16].to_owned(),
                        price(2),
                        price(4),
                        price(5),
                        price(3),
                        price(6),
                    )
                })
                .collect();
        View {
            symbol: "sz300017".into(),
            name: "网宿科技".into(),
            levels: BTreeMap::from([(
                Period::ThirtyMinutes,
                Level {
                    bars: rows,
                    calc_from: None,
                },
            )]),
        }
    }

    /// 回放只能用当时已有的 K 线：截短之后，截点之前的买入要和完整回放的一模一样。
    #[test]
    fn replays_the_same_entries_when_later_bars_are_cut_off() {
        let options = Options { warmup: 120 };
        let entries = |count: usize| -> Vec<(String, usize, String, f64, f64, f64)> {
            let reports = replay(fixture(count), options).unwrap();
            assert_eq!(reports.len(), 1);
            assert_eq!(reports[0].errors, 0);
            reports[0]
                .outcome
                .trades
                .iter()
                .map(|trade| {
                    assert!(
                        trade.floor <= trade.entry
                            && trade.entry <= trade.buy
                            && trade.buy <= trade.rail,
                        "{trade:?}"
                    );
                    if let Some(exit) = &trade.exit_time {
                        assert!(exit[..10] > trade.entry_time[..10], "{trade:?}");
                    }
                    (
                        trade.reference.clone(),
                        trade.batch,
                        trade.entry_time.clone(),
                        trade.entry,
                        trade.rail,
                        trade.floor,
                    )
                })
                .collect()
        };
        let full = entries(FULL);
        let cut = entries(CUT);
        assert!(!cut.is_empty(), "截短后的回放没有买入，测不出东西");
        let cutoff = cut.last().unwrap().2.clone();
        let before: Vec<_> = full
            .iter()
            .filter(|entry| entry.2 <= cutoff)
            .cloned()
            .collect();
        assert_eq!(before, cut);
    }

    const FULL: usize = 520;
    const CUT: usize = 400;
}
