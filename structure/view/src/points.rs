// Ported from chan-product's czsc-buy-sell/4.2.0. See THIRD_PARTY_NOTICES.md.

use std::{
    collections::BTreeMap,
    ops::{Bound::Excluded, Bound::Unbounded, RangeInclusive},
};

use chrono::{DateTime, Utc};
use czsc_core::{
    StructureAnalysis,
    objects::{
        direction::Direction,
        fx::FX,
        mark::Mark,
        segment::LineSegment,
        structure::{
            PenZone, PenZoneDirection, PenZoneLevelPoint, PenZoneThirdPointAttempt, ThirdPointKind,
            ThirdPointState,
        },
    },
};
use serde::Serialize;
use serde_json::{Value, json};
use tidemark_bars::Bar;

use crate::indicators::Macd;

type Time = DateTime<Utc>;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
enum Kind {
    Buy1,
    Buy2,
    Buy2Like,
    Buy3,
    BuyExt,
    Sell1,
    Sell2,
    Sell3,
}

impl From<ThirdPointKind> for Kind {
    fn from(kind: ThirdPointKind) -> Self {
        match kind {
            ThirdPointKind::ThirdBuy => Self::Buy3,
            ThirdPointKind::ThirdSell => Self::Sell3,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
enum View {
    Decompose,
    Maintain,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
enum Scope {
    Pen,
    Segment,
}

#[derive(Clone, Copy, Debug, Serialize)]
#[serde(rename_all = "snake_case")]
enum Subtype {
    Trend,
    Consolidation,
    Quasi,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
enum Strength {
    Weak,
    Standard,
    Strong,
}

#[derive(Clone, Copy, Debug)]
struct ZoneReference {
    id: i64,
    level: u8,
}

#[derive(Debug)]
pub(crate) struct Point {
    kind: Kind,
    view: View,
    scope: Scope,
    zone: Option<ZoneReference>,
    subtype: Option<Subtype>,
    time: Time,
    price: f64,
    confirmed_at: Option<Time>,
    strength: Strength,
    with: Vec<Kind>,
    failed_at: Option<Time>,
    basis: Vec<Basis>,
}

impl Point {
    pub(crate) fn to_json(&self, time: impl Fn(Time) -> String) -> Value {
        let mut output = json!({
            "kind": self.kind, "view": self.view, "scope": self.scope, "subtype": self.subtype,
            "zone": self.zone.map(|zone| zone.id), "zone_level": self.zone.map_or(1, |zone| zone.level),
            "t": time(self.time), "price": self.price, "confirmed_at": self.confirmed_at.map(&time),
            "strength": self.strength, "with": self.with, "failed_at": self.failed_at.map(&time),
        });
        if let Some(Basis::Extension {
            first_touch,
            floor,
            prior_high,
            rebound,
        }) = self.basis.first()
        {
            output["extension"] = json!({
                "first_touch": time(*first_touch), "floor": floor, "prior_high": prior_high,
                "rebound": rebound,
            });
        }
        output
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Rebound {
    BelowUpper,
    AboveUpper,
    TestHigh,
    StrongBreakout,
}

// 诊断时保留各规则的依据。扩展买点另输出落点、前高和反弹情况。
#[allow(
    dead_code,
    reason = "evidence is read when investigating an individual point"
)]
#[derive(Debug)]
enum Basis {
    Divergence {
        chain: Vec<ZoneReference>,
        entry: ForceInterval,
        exit: ForceInterval,
        boundary: f64,
        retest: Option<usize>,
    },
    Second {
        zone: Option<ZoneReference>,
        first: usize,
        rebound: usize,
        retest: usize,
        retained_ratio: f64,
    },
    SecondBuyFollowUp {
        first: usize,
        second: usize,
        rebound: usize,
        first_three: [usize; 3],
        retest: usize,
    },
    Extension {
        first_touch: Time,
        floor: f64,
        prior_high: f64,
        rebound: Option<Rebound>,
    },
    AfterExtension {
        retest: usize,
        upper: f64,
    },
    ThirdPen {
        zone: i64,
        departure: usize,
        retest: usize,
    },
    ThirdSegment {
        departure: usize,
        retest: usize,
    },
    AfterThird {
        third_time: Time,
        departure: RangeInclusive<usize>,
        next: RangeInclusive<usize>,
        force: Option<(ForceInterval, ForceInterval)>,
    },
}

#[derive(Debug)]
struct ForceInterval {
    #[allow(
        dead_code,
        reason = "the exact pen range is retained with its measurements"
    )]
    pens: RangeInclusive<usize>,
    area: f64,
    histogram_peak: f64,
    dif_peak: f64,
    dea_peak: f64,
}

impl ForceInterval {
    fn weakens(&self, exit: &Self) -> Option<Strength> {
        let weaker = |incoming: f64, outgoing: f64| {
            incoming > 0.0 && outgoing < incoming - incoming.max(1.0) * 1e-9
        };
        if !weaker(self.area, exit.area) {
            return None;
        }
        let count = [
            weaker(self.histogram_peak, exit.histogram_peak),
            weaker(self.dif_peak, exit.dif_peak),
            weaker(self.dea_peak, exit.dea_peak),
        ]
        .into_iter()
        .filter(|&value| value)
        .count();
        Some(match count {
            3 => Strength::Strong,
            0 => Strength::Weak,
            _ => Strength::Standard,
        })
    }
}

#[derive(Clone, Copy, Debug)]
struct Pen {
    direction: Direction,
    start: f64,
    end: f64,
    start_bar: usize,
    end_bar: usize,
    time: Time,
    known: Time,
    completed: bool,
    fractal_at: Option<Time>,
}

impl Pen {
    fn touches(&self, zone: &PenZone) -> bool {
        self.start.min(self.end) <= zone.high && self.start.max(self.end) >= zone.low
    }
}

struct Fractal {
    mark: Mark,
    price: f64,
    known: Time,
}

struct Inputs<'a> {
    symbol: &'a str,
    bars: &'a [Bar],
    macd: &'a Macd,
    pens: Vec<Pen>,
}

impl<'a> Inputs<'a> {
    fn new(
        symbol: &'a str,
        bars: &'a [Bar],
        macd: &'a Macd,
        structure: &StructureAnalysis,
    ) -> Result<Self, String> {
        if [&macd.hist, &macd.dif, &macd.dea]
            .into_iter()
            .any(|series| {
                series.len() != bars.len() || series.iter().any(|value| !value.is_finite())
            })
        {
            return Err("买卖点计算的 MACD 必须为有限数并与 K 线对齐".into());
        }
        let fractals = structure
            .fractals
            .iter()
            .map(|fx| {
                (
                    fx.dt,
                    Fractal {
                        mark: fx.mark.clone(),
                        price: fx.fx,
                        known: fractal_time(fx),
                    },
                )
            })
            .collect::<BTreeMap<_, _>>();
        let pens = structure
            .bis
            .iter()
            .enumerate()
            .map(|(index, bi)| {
                let bar_index = |time: Time| {
                    bars.binary_search_by_key(&time.naive_utc(), |bar| bar.end)
                        .map_err(|_| format!("买卖点计算的笔端点 {time} 不在闭合 K 线上"))
                };
                let known = bi.confirmed_at.unwrap_or_else(|| fractal_time(&bi.fx_b));
                let strong = fractals.get(&bi.fx_b.dt).is_some_and(|fx| {
                    fx.mark == bi.fx_b.mark && fx.price == bi.fx_b.fx && bi.fx_b.power_str() == "强"
                });
                let mut pen = Pen {
                    direction: bi.direction,
                    start: bi.fx_a.fx,
                    end: bi.fx_b.fx,
                    start_bar: bar_index(bi.start_dt())?,
                    end_bar: bar_index(bi.end_dt())?,
                    time: bi.end_dt(),
                    known,
                    completed: index < structure.confirmed_pen_count,
                    fractal_at: None,
                };
                pen.fractal_at = fractal_confirmation(&pen, strong, &fractals);
                Ok(pen)
            })
            .collect::<Result<_, String>>()?;
        Ok(Self {
            symbol,
            bars,
            macd,
            pens,
        })
    }

    fn force_interval(&self, start: usize, end: usize) -> ForceInterval {
        let sign = if self.pens[end].direction == Direction::Up {
            1.0
        } else {
            -1.0
        };
        let mut force = ForceInterval {
            pens: start..=end,
            area: 0.0,
            histogram_peak: 0.0,
            dif_peak: 0.0,
            dea_peak: 0.0,
        };
        // A shared endpoint represents one MACD sample, including when a
        // comparison interval spans multiple pens.
        for index in self.pens[start].start_bar..=self.pens[end].end_bar {
            let histogram = (sign * self.macd.hist[index]).max(0.0);
            force.area += histogram;
            force.histogram_peak = force.histogram_peak.max(histogram);
            force.dif_peak = force.dif_peak.max(sign * self.macd.dif[index]);
            force.dea_peak = force.dea_peak.max(sign * self.macd.dea[index]);
        }
        force
    }

    fn pen_exceeded_by(&self, index: usize, known: Time) -> bool {
        let end = self.pens[index];
        self.pens[index + 1..]
            .iter()
            .take_while(|pen| pen.time <= known)
            .any(|pen| {
                pen.direction == end.direction && more_extreme(end.direction, pen.end, end.end)
            })
    }

    fn point_after_third(
        &self,
        anchor: &Point,
        departure: RangeInclusive<usize>,
        next: RangeInclusive<usize>,
        confirmed_at: Option<Time>,
    ) -> Option<Point> {
        let (direction, first, second) = match anchor.kind {
            Kind::Buy3 => (Direction::Up, Kind::Sell1, Kind::Sell2),
            Kind::Sell3 => (Direction::Down, Kind::Buy1, Kind::Buy2),
            _ => return None,
        };
        let departed = self.pens[*departure.end()];
        let end = self.pens[*next.end()];
        if departed.direction != direction || end.direction != direction {
            return None;
        }
        let (kind, strength, subtype, force) = if more_extreme(direction, end.end, departed.end) {
            let entry = self.force_interval(*departure.start(), *departure.end());
            let exit = self.force_interval(*next.start(), *next.end());
            let strength = entry.weakens(&exit)?;
            (first, strength, Some(Subtype::Quasi), Some((entry, exit)))
        } else {
            let amplitude = (departed.end - anchor.price).abs();
            let strength = second_strength((end.end - departed.end).abs() / amplitude);
            (second, strength, None, None)
        };
        Some(Point {
            kind,
            view: anchor.view,
            scope: anchor.scope,
            zone: anchor.zone,
            subtype,
            time: end.time,
            price: end.end,
            confirmed_at,
            strength,
            with: vec![],
            failed_at: None,
            basis: vec![Basis::AfterThird {
                third_time: anchor.time,
                departure,
                next,
                force,
            }],
        })
    }

    // 分钟线和日线都以此前最后一个交易日的收盘价为准。
    // 10% 涨跌停价按分四舍五入。其余板块直接比较 10%，不套用主板的价格取整。
    fn large_move(&self, index: usize, direction: Direction) -> bool {
        let bar = &self.bars[index];
        let date = bar.end.date();
        let first_today = self.bars[..index].partition_point(|b| b.end.date() < date);
        let Some(previous) = first_today.checked_sub(1).map(|i| self.bars[i].row.4) else {
            return false;
        };
        let ten_percent_board = self.symbol.starts_with("sh60")
            || self.symbol.starts_with("sz00")
            || (self.symbol.starts_with("sz30") && bar.row.0.as_str() < "2020-08-24");
        let (price, tenths) = match direction {
            Direction::Down => (bar.row.3, 9.0),
            Direction::Up => (bar.row.2, 11.0),
        };
        let mut boundary = previous * tenths / 10.0;
        if ten_percent_board {
            let cents = (previous * 100.0).round();
            let rounded = (cents * tenths / 10.0).round();
            if cents != rounded {
                boundary = rounded / 100.0;
            }
        }
        match direction {
            Direction::Down => price <= boundary + 1e-9,
            Direction::Up => price >= boundary - 1e-9,
        }
    }

    fn rebound(&self, pen: Pen, upper: f64, prior_high: f64) -> Rebound {
        let mut above = false;
        for i in pen.start_bar + 1..=pen.end_bar {
            let bar = &self.bars[i];
            above |= bar.row.4 > upper;
            if bar.row.2 > prior_high && self.large_move(i, Direction::Up) {
                return Rebound::StrongBreakout;
            }
        }
        if !above {
            Rebound::BelowUpper
        } else if pen.end >= prior_high {
            Rebound::TestHigh
        } else {
            Rebound::AboveUpper
        }
    }

    fn failure(&self, known: Time, zone: &PenZone, kind: Kind) -> Option<Time> {
        let start = self
            .bars
            .partition_point(|bar| bar.end <= known.naive_utc());
        self.bars[start..].iter().find_map(|bar| {
            let returned = if kind == Kind::Buy3 {
                bar.row.3 <= zone.high
            } else {
                bar.row.2 >= zone.low
            };
            returned.then(|| bar.end.and_utc())
        })
    }
}

fn fractal_time(fx: &FX) -> Time {
    fx.elements
        .iter()
        .flat_map(|bar| &bar.elements)
        .map(|bar| bar.dt)
        .max()
        .unwrap_or(fx.dt)
}

fn fractal_confirmation(
    pen: &Pen,
    strong: bool,
    fractals: &BTreeMap<Time, Fractal>,
) -> Option<Time> {
    if strong {
        return Some(pen.known);
    }
    let expected = if pen.direction == Direction::Down {
        Mark::D
    } else {
        Mark::G
    };
    let mut opposite_seen = false;
    for (_, fx) in fractals.range((Excluded(pen.time), Unbounded)) {
        if fx.mark != expected {
            opposite_seen = true;
        } else if more_extreme(pen.direction, fx.price, pen.end) || fx.price == pen.end {
            break;
        } else if opposite_seen {
            return Some(pen.known.max(fx.known));
        }
    }
    None
}

fn more_extreme(direction: Direction, price: f64, boundary: f64) -> bool {
    match direction {
        Direction::Down => price < boundary,
        Direction::Up => price > boundary,
    }
}

#[derive(Clone, Copy)]
struct First {
    pen: usize,
    zone: Option<ZoneReference>,
    confirmed_at: Time,
}

struct Second {
    first: First,
    rebound: usize,
    pen: usize,
    confirmed_at: Time,
}

struct Comparison {
    entry_start: usize,
    entry_end: usize,
    exit_start: usize,
    subtype: Subtype,
    retest: Option<usize>,
}

struct PointSet<'a> {
    input: &'a Inputs<'a>,
    view: View,
    points: BTreeMap<(usize, Kind), Point>,
}

impl<'a> PointSet<'a> {
    fn new(input: &'a Inputs<'a>, view: View) -> Self {
        Self {
            input,
            view,
            points: BTreeMap::new(),
        }
    }

    fn pen_point(
        &self,
        kind: Kind,
        index: usize,
        zone: Option<ZoneReference>,
        confirmed_at: Option<Time>,
        strength: Strength,
        basis: Basis,
    ) -> Point {
        let pen = self.input.pens[index];
        Point {
            kind,
            view: self.view,
            scope: Scope::Pen,
            zone,
            subtype: None,
            time: pen.time,
            price: pen.end,
            confirmed_at: confirmed_at.filter(|_| pen.completed),
            strength,
            with: vec![],
            failed_at: None,
            basis: vec![basis],
        }
    }

    fn put(&mut self, index: usize, mut point: Point) {
        use std::collections::btree_map::Entry;
        match self.points.entry((index, point.kind)) {
            Entry::Vacant(entry) => {
                entry.insert(point);
            }
            Entry::Occupied(mut entry) => {
                // Several rules can yield the same kind at one endpoint in one view.
                // Keep the first formal source, earliest confirmation and best strength.
                let existing = entry.get_mut();
                if existing.confirmed_at.is_none() && point.confirmed_at.is_some() {
                    std::mem::swap(existing, &mut point);
                }
                if let Some(time) = point.confirmed_at {
                    existing.confirmed_at =
                        Some(existing.confirmed_at.map_or(time, |known| known.min(time)));
                }
                existing.strength = existing.strength.max(point.strength);
                existing.basis.append(&mut point.basis);
            }
        }
    }

    fn first_points(&mut self, zones: &[&PenZone]) {
        let pens = &self.input.pens;
        for index in 2..pens.len() {
            let pen = pens[index];
            let visible: Vec<_> = zones
                .iter()
                .copied()
                .filter(|zone| zone.evidence.completion_time <= pen.known)
                .collect();
            let chain = completed_zone_chain(&visible, index, pen.direction);
            let zone = chain.last().copied();
            let (boundary, comparisons) = if let Some(zone) = zone {
                let Some((boundary, comparisons)) =
                    zone_comparisons(pens, index, &visible, &chain, zone)
                else {
                    continue;
                };
                (boundary, comparisons)
            } else {
                if visible
                    .last()
                    .is_some_and(|zone| pens[index - 2..=index].iter().any(|p| p.touches(zone)))
                    || zone_formed_between(&visible, index - 2, index)
                {
                    continue;
                }
                (
                    pens[index - 2].end,
                    vec![Comparison {
                        entry_start: index - 2,
                        entry_end: index - 2,
                        exit_start: index,
                        subtype: Subtype::Quasi,
                        retest: None,
                    }],
                )
            };
            if !more_extreme(pen.direction, pen.end, boundary) {
                continue;
            }
            // A candidate from the full intervals already has priority over the two-pen comparison.
            for comparison in comparisons {
                if pens[comparison.entry_start].direction != pen.direction
                    || (zone.is_some()
                        && comparison.retest.is_none()
                        && !more_extreme(pen.direction, pen.end, pens[comparison.entry_start].end))
                {
                    continue;
                }
                let entry = self
                    .input
                    .force_interval(comparison.entry_start, comparison.entry_end);
                let exit = self.input.force_interval(comparison.exit_start, index);
                let Some(strength) = entry.weakens(&exit) else {
                    continue;
                };
                let confirmed = pen.fractal_at.map(|time| {
                    chain.iter().fold(time.max(pen.known), |known, zone| {
                        known.max(zone.evidence.completion_time)
                    })
                });
                let kind = if pen.direction == Direction::Down {
                    Kind::Buy1
                } else {
                    Kind::Sell1
                };
                let mut point = self.pen_point(
                    kind,
                    index,
                    zone.map(zone_reference),
                    confirmed,
                    strength,
                    Basis::Divergence {
                        chain: chain.iter().map(|zone| zone_reference(zone)).collect(),
                        entry,
                        exit,
                        boundary,
                        retest: comparison.retest,
                    },
                );
                point.subtype = Some(comparison.subtype);
                self.put(index, point);
                break;
            }
        }
    }

    fn second_points(&mut self) -> Vec<Second> {
        let pens = &self.input.pens;
        // 普通背驰和三类点后的背驰可能落在同一笔。合并后只从已确认的一类点接着判一次。
        let first_points: Vec<_> = self
            .points
            .iter()
            .filter_map(|(&(pen, kind), point)| {
                if !matches!(kind, Kind::Buy1 | Kind::Sell1) {
                    return None;
                }
                Some(First {
                    pen,
                    zone: point.zone,
                    confirmed_at: point.confirmed_at?,
                })
            })
            .collect();
        let mut second = Vec::new();
        for first in first_points {
            let origin = pens[first.pen];
            let Some(rebound_start) =
                (first.pen + 1..pens.len()).find(|&i| pens[i].direction != origin.direction)
            else {
                continue;
            };
            let mut best = None;
            for index in rebound_start + 1..pens.len() {
                let retest = pens[index];
                if retest.direction != origin.direction {
                    continue;
                }
                if more_extreme(origin.direction, retest.end, origin.end) {
                    break;
                }
                let Some(fractal_at) = retest.fractal_at else {
                    continue;
                };
                let known = retest.known.max(first.confirmed_at).max(fractal_at);
                if self.input.pen_exceeded_by(index, known) {
                    continue;
                }
                if best.is_none_or(|previous| (known, index) < previous) {
                    best = Some((known, index));
                }
            }
            let Some((confirmed_at, index)) = best else {
                continue;
            };
            let rebound = (rebound_start..index)
                .filter(|&i| pens[i].direction != origin.direction)
                .fold(rebound_start, |best, i| {
                    if more_extreme(pens[i].direction, pens[i].end, pens[best].end) {
                        i
                    } else {
                        best
                    }
                });
            let amplitude = (pens[rebound].end - origin.end).abs();
            if amplitude == 0.0 {
                continue;
            }
            let retained_ratio = (pens[index].end - origin.end).abs() / amplitude;
            let strength = second_strength(retained_ratio);
            let kind = if origin.direction == Direction::Down {
                Kind::Buy2
            } else {
                Kind::Sell2
            };
            let point = self.pen_point(
                kind,
                index,
                first.zone,
                Some(confirmed_at),
                strength,
                Basis::Second {
                    zone: first.zone,
                    first: first.pen,
                    rebound,
                    retest: index,
                    retained_ratio,
                },
            );
            if let Some(confirmed_at) = point.confirmed_at {
                second.push(Second {
                    first,
                    rebound,
                    pen: index,
                    confirmed_at,
                });
            }
            self.put(index, point);
        }
        second
    }

    fn second_like_points(&mut self, zones: &[&PenZone], seconds: Vec<Second>) {
        let pens = &self.input.pens;
        for second in seconds {
            let first = pens[second.first.pen];
            if first.direction != Direction::Down {
                continue;
            }
            let Some(zone) = zones
                .iter()
                .copied()
                .filter(|z| {
                    z.evidence.direction == PenZoneDirection::Up
                        && z.evidence.entry_component > second.first.pen
                })
                .min_by_key(|z| z.evidence.entry_component)
            else {
                continue;
            };
            if !is_component(zone, second.pen) || !pens[second.pen].touches(zone) {
                continue;
            }
            let first_three = zone.evidence.first_three;
            let index = first_three[2];
            let candidate = pens[index];
            let rebound = pens[second.rebound].end;
            let tolerance = first.end.abs().max(rebound.abs()).max(1.0) * 1e-9;
            if index <= second.pen
                || !is_component(zone, index)
                || candidate.direction != Direction::Down
                || !candidate.touches(zone)
                || candidate.end < first.end - tolerance
                || candidate.end > rebound + tolerance
            {
                continue;
            }
            let Some(fractal_at) = candidate.fractal_at else {
                continue;
            };
            let strength =
                follow_up_strength(candidate.end, zone.low, pens[second.pen].end, tolerance);
            let known = second
                .confirmed_at
                .max(zone.evidence.completion_time)
                .max(candidate.known)
                .max(fractal_at);
            let point = self.pen_point(
                Kind::Buy2Like,
                index,
                Some(zone_reference(zone)),
                pens[zone.evidence.completion_component]
                    .completed
                    .then_some(known),
                strength,
                Basis::SecondBuyFollowUp {
                    first: second.first.pen,
                    second: second.pen,
                    rebound: second.rebound,
                    first_three,
                    retest: index,
                },
            );
            self.put(index, point);
        }
    }

    fn third_points(
        &mut self,
        zone: &PenZone,
        attempts: &[PenZoneThirdPointAttempt],
    ) -> Result<(), String> {
        let pens = &self.input.pens;
        for attempt in attempts {
            if attempt.state == ThirdPointState::Revoked {
                continue;
            }
            let index = attempt.retest_component;
            let retest = point_pen(pens, index)?;
            point_pen(pens, attempt.departure_component)?;
            let kind = Kind::from(attempt.kind);
            let outside = match attempt.kind {
                ThirdPointKind::ThirdBuy => {
                    retest.direction == Direction::Down && retest.end.min(retest.start) > zone.high
                }
                ThirdPointKind::ThirdSell => {
                    retest.direction == Direction::Up && retest.end.max(retest.start) < zone.low
                }
            };
            if !outside {
                continue;
            }
            let resolved = match attempt.resolution_component {
                Some(component) => point_pen(pens, component)?.completed,
                None => true,
            };
            let known = retest
                .known
                .max(zone.evidence.completion_time)
                .max(attempt.resolution_time.unwrap_or(retest.known));
            let mut point = self.pen_point(
                kind,
                index,
                Some(zone_reference(zone)),
                (attempt.state == ThirdPointState::Confirmed && resolved).then_some(known),
                Strength::Standard,
                Basis::ThirdPen {
                    zone: zone.id(),
                    departure: attempt.departure_component,
                    retest: index,
                },
            );
            point.failed_at = self.input.failure(known, zone, kind);
            self.put(index, point);
        }
        Ok(())
    }

    fn pen_third_follow_ups(&self) -> Vec<(usize, Point)> {
        let pens = &self.input.pens;
        self.points
            .values()
            .filter_map(|anchor| {
                let Basis::ThirdPen {
                    departure, retest, ..
                } = *anchor.basis.first()?
                else {
                    return None;
                };
                let index = retest + 1;
                let next = pens.get(index)?;
                let known = next.fractal_at.map(|time| {
                    let known = time.max(next.known);
                    anchor.confirmed_at.map_or(known, |third| known.max(third))
                });
                let confirmed_at =
                    known.filter(|_| next.completed && anchor.confirmed_at.is_some());
                let point = self.input.point_after_third(
                    anchor,
                    departure..=departure,
                    index..=index,
                    confirmed_at,
                )?;
                if point.subtype.is_none() {
                    let known = known?;
                    if self.input.pen_exceeded_by(index, known) {
                        return None;
                    }
                }
                Some((index, point))
            })
            .collect()
    }

    // 扩展买只认上涨中枢本身。先选第一次到下轨的笔，再做排除，不能顺延到第二次。
    fn extension_points(&mut self, zone: &PenZone) {
        if zone.evidence.direction != PenZoneDirection::Up {
            return;
        }
        let (Some(exit), Some(floor)) = (zone.evidence.exit_component, zone.formation_far_end)
        else {
            return;
        };
        let pens = &self.input.pens;
        let Some(index) = (exit + 1..=zone.component_end)
            .find(|&i| pens[i].direction == Direction::Down && pens[i].end <= zone.low)
        else {
            return;
        };
        let pen = pens[index];
        if pen.end < floor || zone.break_component.is_some_and(|broken| broken <= index) {
            return;
        }
        // 起点 K 线的低价可能发生在出中枢的高点之前，不能当作回踩。
        let Some(touch) =
            (pen.start_bar + 1..=pen.end_bar).find(|&i| self.input.bars[i].row.3 <= zone.low)
        else {
            return;
        };
        if [touch, pen.end_bar]
            .into_iter()
            .any(|i| self.input.large_move(i, Direction::Down))
        {
            return;
        }

        let prior_high = pens[zone.component_start..exit]
            .iter()
            .filter(|p| p.touches(zone))
            .map(|p| p.start.max(p.end))
            .fold(zone.high, f64::max);
        let rebound = pens
            .get(index + 1)
            .map(|next| self.input.rebound(*next, zone.high, prior_high));
        let confirmed = pen
            .fractal_at
            .filter(|_| pen.completed && pens[zone.evidence.completion_component].completed)
            .map(|at| at.max(pen.known).max(zone.evidence.completion_time));
        let point = self.pen_point(
            Kind::BuyExt,
            index,
            Some(zone_reference(zone)),
            confirmed,
            Strength::Standard,
            Basis::Extension {
                first_touch: self.input.bars[touch].end.and_utc(),
                floor,
                prior_high,
                rebound,
            },
        );
        self.put(index, point);

        // 正在上涨、还没过上轨时不能提前判二卖。与三买后的二卖一样，等顶分型确认。
        if rebound == Some(Rebound::BelowUpper)
            && let Some(fractal_at) = pens[index + 1].fractal_at
        {
            let next = pens[index + 1];
            let known = fractal_at
                .max(next.known)
                .max(confirmed.unwrap_or(pen.known));
            if self.input.pen_exceeded_by(index + 1, known) {
                return;
            }
            let sell = self.pen_point(
                Kind::Sell2,
                index + 1,
                Some(zone_reference(zone)),
                confirmed.map(|_| known),
                Strength::Standard,
                Basis::AfterExtension {
                    retest: index,
                    upper: zone.high,
                },
            );
            self.put(index + 1, sell);
        }
    }
}

fn zone_reference(zone: &PenZone) -> ZoneReference {
    ZoneReference {
        id: zone.id(),
        level: zone.level(),
    }
}

fn point_pen(pens: &[Pen], index: usize) -> Result<Pen, String> {
    pens.get(index)
        .copied()
        .ok_or_else(|| format!("买卖点的参照笔 B{index} 不在结构中"))
}

fn is_component(zone: &PenZone, index: usize) -> bool {
    (zone.component_start..=zone.component_end).contains(&index)
}

fn second_strength(retained_ratio: f64) -> Strength {
    if retained_ratio >= 0.618 {
        Strength::Strong
    } else if retained_ratio >= 0.5 {
        Strength::Standard
    } else {
        Strength::Weak
    }
}

fn follow_up_strength(price: f64, low: f64, anchor: f64, tolerance: f64) -> Strength {
    if price < low - tolerance {
        Strength::Weak
    } else if price > anchor + tolerance {
        Strength::Strong
    } else {
        Strength::Standard
    }
}

fn completed_zone_chain<'a>(
    zones: &[&'a PenZone],
    index: usize,
    direction: Direction,
) -> Vec<&'a PenZone> {
    let mut chain: Vec<&PenZone> = Vec::new();
    for zone in zones
        .iter()
        .copied()
        .rev()
        .filter(|z| z.evidence.completion_component <= index)
    {
        if zone.evidence.entry_direction != direction {
            break;
        }
        if let Some(later) = chain.last() {
            let progresses = match direction {
                Direction::Down => later.high < zone.low,
                Direction::Up => later.low > zone.high,
            };
            // 走势被打穿之后才进入的中枢属于新走势，不和旧走势的中枢连成趋势（用户 2026-12-09）。
            let same_walk = zone
                .break_component
                .is_none_or(|broken| broken > later.evidence.entry_component);
            if !progresses || !same_walk {
                break;
            }
        }
        chain.push(zone);
    }
    chain.reverse();
    chain
}

fn zone_formed_between(zones: &[&PenZone], first: usize, last: usize) -> bool {
    zones
        .iter()
        .any(|zone| (first..=last).contains(&zone.evidence.completion_component))
}

fn zone_comparisons(
    pens: &[Pen],
    index: usize,
    visible: &[&PenZone],
    chain: &[&PenZone],
    zone: &PenZone,
) -> Option<(f64, Vec<Comparison>)> {
    let current = pens[index];
    let entry_end = zone.evidence.entry_component;
    if entry_end >= index {
        return None;
    }
    let older = visible
        .iter()
        .copied()
        .filter(|z| z.evidence.completion_component < entry_end);
    let mut floor = older
        .clone()
        .map(|z| z.component_start + 3)
        .max()
        .unwrap_or(0);
    if let Some(previous) = older.last()
        && let Some(contact) = (floor..entry_end)
            .rev()
            .find(|&i| (previous.low..=previous.high).contains(&pens[i].end))
    {
        floor = contact + 1;
    }
    let entry_start = (floor..=entry_end)
        .filter(|&i| pens[i].direction == current.direction)
        .reduce(|best, i| {
            if more_extreme(current.direction, pens[best].start, pens[i].start) {
                i
            } else {
                best
            }
        })?;
    let center_start = zone.component_start;
    let exit_floor = (center_start..index)
        .rev()
        .find(|&i| (zone.low..=zone.high).contains(&pens[i].end))
        .map_or(center_start + 3, |i| i + 1);
    let exit_start = (exit_floor..=index).find(|&i| pens[i].direction == current.direction)?;
    // A return restarts the force comparison, while the price boundary still includes prior excursions.
    let boundary = pens[center_start..index]
        .iter()
        .fold(pens[center_start].start, |best, pen| {
            if more_extreme(current.direction, pen.end, best) {
                pen.end
            } else {
                best
            }
        });
    let subtype = if chain.len() >= 2 {
        Subtype::Trend
    } else {
        Subtype::Consolidation
    };
    let mut comparisons = vec![Comparison {
        entry_start,
        entry_end,
        exit_start,
        subtype,
        retest: None,
    }];
    // Local divergence predates the third-point follow-up rule. It can
    // already seed a first-to-second chain even without a recorded third point.
    let previous = index - 2;
    let retest = index - 1;
    let rail = if current.direction == Direction::Down {
        zone.low
    } else {
        zone.high
    };
    if previous >= exit_start
        && more_extreme(current.direction, pens[retest].end, rail)
        && !zone_formed_between(visible, previous, index)
    {
        comparisons.push(Comparison {
            entry_start: previous,
            entry_end: previous,
            exit_start: index,
            subtype: Subtype::Quasi,
            retest: Some(retest),
        });
    }
    Some((boundary, comparisons))
}

fn segment_confirmation(
    input: &Inputs<'_>,
    segment: &LineSegment,
    index: usize,
) -> Result<(Time, bool), String> {
    let evidence = segment
        .confirmation
        .as_ref()
        .ok_or_else(|| format!("本级三类点缺少线段 {index} 的确认依据"))?;
    let mut completed = true;
    for pen in evidence
        .source_positions
        .iter()
        .filter_map(|position| position.checked_sub(1))
    {
        completed &= point_pen(&input.pens, pen)?.completed;
    }
    Ok((evidence.confirmation_time, completed))
}

fn segment_point(
    input: &Inputs<'_>,
    structure: &StructureAnalysis,
    zone: &PenZone,
    event: &PenZoneLevelPoint,
) -> Result<Point, String> {
    let mut known = zone.evidence.completion_time;
    let mut completed = true;
    // Segment analysis already translates its source endpoints to K-line
    // confirmation times. A projected pen in that evidence keeps the point provisional.
    for index in [event.departure_segment, event.retest_segment] {
        let segment = structure
            .segments
            .finished
            .get(index)
            .ok_or_else(|| format!("本级三类点缺少线段 {index} 的确认依据"))?;
        let (confirmed_at, sources_completed) = segment_confirmation(input, segment, index)?;
        known = known.max(confirmed_at);
        completed &= sources_completed;
    }
    let kind = Kind::from(event.kind);
    Ok(Point {
        kind,
        view: View::Maintain,
        scope: Scope::Segment,
        zone: Some(zone_reference(zone)),
        subtype: None,
        time: event.time,
        price: event.price,
        confirmed_at: completed.then_some(known),
        strength: Strength::Standard,
        with: vec![],
        failed_at: input.failure(known, zone, kind),
        basis: vec![Basis::ThirdSegment {
            departure: event.departure_segment,
            retest: event.retest_segment,
        }],
    })
}

fn segment_third_follow_up(
    input: &Inputs<'_>,
    structure: &StructureAnalysis,
    event: &PenZoneLevelPoint,
    anchor: &Point,
) -> Result<Option<(usize, Point)>, String> {
    let index = event.retest_segment + 1;
    let finished = &structure.segments.finished;
    let (Some(third_at), Some(next)) = (anchor.confirmed_at, finished.get(index)) else {
        return Ok(None);
    };
    let retest = &finished[event.retest_segment];
    if next.component_start != retest.component_end + 1 {
        return Ok(None);
    }
    let (next_at, completed) = segment_confirmation(input, next, index)?;
    if !completed {
        return Ok(None);
    }
    let departure = &finished[event.departure_segment];
    let known = next_at.max(third_at);
    let point = input.point_after_third(
        anchor,
        departure.component_start..=departure.component_end,
        next.component_start..=next.component_end,
        Some(known),
    );
    Ok(point.and_then(|point| {
        let direction = input.pens[next.component_end].direction;
        let exceeded = point.subtype.is_none()
            && finished[index + 1..]
                .iter()
                .chain(structure.segments.running.iter())
                .take_while(|segment| segment.end.time <= known)
                .any(|segment| {
                    more_extreme(direction, segment.end.value, segment.start.value)
                        && more_extreme(direction, segment.end.value, point.price)
                });
        (!exceeded).then_some((next.component_end, point))
    }))
}

fn annotate_overlaps(points: &mut [Point]) {
    for same_time in points.chunk_by_mut(|a, b| a.time == b.time) {
        let endpoints: Vec<_> = same_time
            .iter()
            .map(|point| (point.view, point.price, point.kind))
            .collect();
        for point in same_time {
            point.with = endpoints
                .iter()
                .filter_map(|&(view, price, kind)| {
                    (view == point.view && price == point.price && kind != point.kind)
                        .then_some(kind)
                })
                .collect();
            point.with.sort_unstable();
            point.with.dedup();
        }
    }
}

fn decompose_points(input: &Inputs<'_>, zones: &[&PenZone]) -> Result<Vec<Point>, String> {
    let mut decompose = PointSet::new(input, View::Decompose);
    decompose.first_points(zones);
    for zone in zones {
        decompose.third_points(zone, &zone.lifecycle.third_point_attempts)?;
    }
    // 三卖后的一买、三买后的一卖也能接出二类点。直接由三类点产生的二类点仍按原顺序合并。
    let mut direct_seconds = Vec::new();
    for (index, point) in decompose.pen_third_follow_ups() {
        if matches!(point.kind, Kind::Buy1 | Kind::Sell1) {
            decompose.put(index, point);
        } else {
            direct_seconds.push((index, point));
        }
    }
    let second = decompose.second_points();
    decompose.second_like_points(zones, second);
    for (index, point) in direct_seconds {
        decompose.put(index, point);
    }
    for zone in zones {
        decompose.extension_points(zone);
    }
    Ok(decompose.points.into_values().collect())
}

pub(crate) fn build_points(
    symbol: &str,
    bars: &[Bar],
    macd: &Macd,
    structure: &StructureAnalysis,
) -> Result<Vec<Point>, String> {
    let input = Inputs::new(symbol, bars, macd, structure)?;
    let zones: Vec<_> = structure.zones.iter().collect();
    let mut points = decompose_points(&input, &zones)?;

    // 笔级和线段级的后续点分开合并：同一笔端点上两个范围的点各自显示（维·、维·段）。
    let mut pen_follow_ups = PointSet::new(&input, View::Maintain);
    let mut segment_follow_ups = PointSet::new(&input, View::Maintain);
    for zone in zones.iter().copied() {
        if let Some(retained) = &zone.maintenance {
            let mut maintain = PointSet::new(&input, View::Maintain);
            maintain.third_points(zone, &retained.third_point_attempts)?;
            for (index, point) in maintain.pen_third_follow_ups() {
                pen_follow_ups.put(index, point);
            }
            points.extend(maintain.points.into_values());
        }
        for event in zone.level_points() {
            let anchor = segment_point(&input, structure, zone, event)?;
            if let Some((index, point)) =
                segment_third_follow_up(&input, structure, event, &anchor)?
            {
                segment_follow_ups.put(index, point);
            }
            points.push(anchor);
        }
    }
    points.extend(pen_follow_ups.points.into_values());
    points.extend(segment_follow_ups.points.into_values());

    points.sort_by_key(|point| {
        (
            point.time,
            point.view,
            point.kind,
            point.scope,
            point.zone.map(|zone| zone.id),
        )
    });
    annotate_overlaps(&mut points);
    Ok(points)
}
