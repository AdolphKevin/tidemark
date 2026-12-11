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
        json!({
            "kind": self.kind, "view": self.view, "scope": self.scope, "subtype": self.subtype,
            "zone": self.zone.map(|zone| zone.id), "zone_level": self.zone.map_or(1, |zone| zone.level),
            "t": time(self.time), "price": self.price, "confirmed_at": self.confirmed_at.map(&time),
            "strength": self.strength, "with": self.with, "failed_at": self.failed_at.map(&time),
        })
    }
}

// Keep the rule inputs available in Rust for diagnosis, outside the view schema.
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
    ThirdBuyFollowUp {
        third: usize,
        original_zone: i64,
        original_high: f64,
        first_three: [usize; 3],
        retest: usize,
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
    bars: &'a [Bar],
    macd: &'a Macd,
    pens: Vec<Pen>,
}

impl<'a> Inputs<'a> {
    fn new(bars: &'a [Bar], macd: &'a Macd, structure: &StructureAnalysis) -> Result<Self, String> {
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
        Ok(Self { bars, macd, pens })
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
struct First<'a> {
    pen: usize,
    zone: Option<&'a PenZone>,
    confirmed_at: Time,
}

struct Second<'a> {
    first: First<'a>,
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
        zone: Option<&PenZone>,
        confirmed_at: Option<Time>,
        strength: Strength,
        basis: Basis,
    ) -> Point {
        let pen = self.input.pens[index];
        Point {
            kind,
            view: self.view,
            scope: Scope::Pen,
            zone: zone.map(zone_reference),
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

    fn first_points(&mut self, zones: &[&'a PenZone], end: usize) -> Vec<First<'a>> {
        let pens = &self.input.pens;
        let mut first = Vec::new();
        for index in 2..end {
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
                    zone,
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
                if let Some(confirmed_at) = point.confirmed_at {
                    first.push(First {
                        pen: index,
                        zone,
                        confirmed_at,
                    });
                }
                self.put(index, point);
                break;
            }
        }
        first
    }

    fn second_points(&mut self, first_points: Vec<First<'a>>) -> Vec<Second<'a>> {
        let pens = &self.input.pens;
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
                    zone: first.zone.map(zone_reference),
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

    fn second_like_points(&mut self, zones: &[&PenZone], seconds: Vec<Second<'_>>) {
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
            let seed_end = first_three[2];
            let first_extension = first_pullback(pens, seed_end);
            let rebound = pens[second.rebound].end;
            let tolerance = first.end.abs().max(rebound.abs()).max(1.0) * 1e-9;
            for (kind, index) in [
                (Kind::Buy2Like, Some(seed_end)),
                (Kind::BuyExt, first_extension),
            ] {
                let Some(index) = index else { continue };
                let candidate = pens[index];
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
                    kind,
                    index,
                    Some(zone),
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
                Some(zone),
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

    fn third_buy_extensions(&mut self, zones: &[&PenZone]) {
        let pens = &self.input.pens;
        let rails: BTreeMap<_, _> = zones.iter().map(|zone| (zone.id(), zone.high)).collect();
        for zone in zones.iter().copied() {
            if zone.evidence.direction != PenZoneDirection::Up {
                continue;
            }
            let first_three = zone.evidence.first_three;
            let Some(index) = first_pullback(pens, first_three[2]) else {
                continue;
            };
            let candidate = pens[index];
            if !is_component(zone, index) || !candidate.touches(zone) {
                continue;
            }
            let Some(fractal_at) = candidate.fractal_at else {
                continue;
            };
            for third in first_three {
                let Some(anchor) = self.points.get(&(third, Kind::Buy3)) else {
                    continue;
                };
                let (Some(third_at), Some(original)) = (anchor.confirmed_at, anchor.zone) else {
                    continue;
                };
                let rail = rails[&original.id];
                if original.id == zone.id() || candidate.end <= rail {
                    continue;
                }
                let known = third_at
                    .max(zone.evidence.completion_time)
                    .max(candidate.known)
                    .max(fractal_at);
                let tolerance = anchor.price.abs().max(1.0) * 1e-9;
                let strength = follow_up_strength(candidate.end, zone.low, anchor.price, tolerance);
                let point = self.pen_point(
                    Kind::BuyExt,
                    index,
                    Some(zone),
                    pens[zone.evidence.completion_component]
                        .completed
                        .then_some(known),
                    strength,
                    Basis::ThirdBuyFollowUp {
                        third,
                        original_zone: original.id,
                        original_high: rail,
                        first_three,
                        retest: index,
                    },
                );
                let key = (index, point.kind);
                if self.points.get(&key).is_none_or(|existing| {
                    point
                        .confirmed_at
                        .is_some_and(|time| existing.confirmed_at.is_none_or(|old| time < old))
                }) {
                    self.points.insert(key, point);
                }
            }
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

fn first_pullback(pens: &[Pen], seed_end: usize) -> Option<usize> {
    (seed_end + 1..pens.len()).find(|&i| pens[i].direction == Direction::Down)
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
    let first = decompose.first_points(zones, input.pens.len());
    let second = decompose.second_points(first);
    decompose.second_like_points(zones, second);
    for zone in zones {
        decompose.third_points(zone, &zone.lifecycle.third_point_attempts)?;
    }
    decompose.third_buy_extensions(zones);
    for (index, point) in decompose.pen_third_follow_ups() {
        decompose.put(index, point);
    }
    Ok(decompose.points.into_values().collect())
}

pub(crate) fn build_points(
    bars: &[Bar],
    macd: &Macd,
    structure: &StructureAnalysis,
) -> Result<Vec<Point>, String> {
    let input = Inputs::new(bars, macd, structure)?;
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
