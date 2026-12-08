// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

//! Canonical pen, line-segment, and pen-zone derivation.

use crate::analyze::segments::{SegmentError, derive_line_segments};
use crate::objects::bi::BI;
use crate::objects::direction::Direction;
use crate::objects::structure::{
    ExpectedComponent, ExpectedPen, ExpectedStructure, ExpectedZone, ExpectedZoneExtension,
    PenZone, PenZoneDirection, PenZoneEvidence, PenZoneExtension, PenZoneLifecycle,
    PenZoneLifecycleState, PenZonePhaseTransition, PenZoneThirdPointAttempt,
    STRUCTURE_ALGORITHM_VERSION, StructureAnalysis, ThirdPointKind, ThirdPointState,
};
use thiserror::Error;

/// Caller-supplied BI values are declared complete; raw-K analysis additionally
/// supplies the exact reverse-pen confirmation time.
pub(crate) fn pen_confirmation_time(bi: &BI) -> chrono::DateTime<chrono::Utc> {
    bi.confirmed_at.unwrap_or_else(|| {
        bi.fx_b
            .elements
            .iter()
            .flat_map(|bar| &bar.elements)
            .map(|bar| bar.dt)
            .max()
            .unwrap_or(bi.end_dt())
    })
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum StructureError {
    #[error("统一结构输入笔非法：{0}")]
    InvalidBis(String),
    #[error(transparent)]
    Segment(#[from] SegmentError),
}

#[derive(Debug, Clone)]
struct SeedEvidence {
    entry_component: usize,
    entry_direction: Direction,
    direction: PenZoneDirection,
    first_three: [usize; 3],
    upper_points: [f64; 2],
    lower_points: [f64; 2],
}

fn start_value(bi: &BI) -> f64 {
    bi.fx_a.fx
}

fn end_value(bi: &BI) -> f64 {
    bi.fx_b.fx
}

fn component_low(bi: &BI) -> f64 {
    start_value(bi).min(end_value(bi))
}

fn component_high(bi: &BI) -> f64 {
    start_value(bi).max(end_value(bi))
}

fn validate_bis(bis: &[BI]) -> Result<(), StructureError> {
    if bis.iter().any(|bi| {
        !start_value(bi).is_finite()
            || !end_value(bi).is_finite()
            || bi.start_dt() >= bi.end_dt()
            || start_value(bi) == end_value(bi)
    }) {
        return Err(StructureError::InvalidBis(
            "笔端点时间必须递增，且价格必须为不同的有限数".to_string(),
        ));
    }
    if bis.windows(2).any(|pair| {
        pair[0].direction == pair[1].direction
            || pair[0].end_dt() != pair[1].start_dt()
            || end_value(&pair[0]) != start_value(&pair[1])
    }) {
        return Err(StructureError::InvalidBis(
            "笔必须方向交替并在时间和价格上首尾相接".to_string(),
        ));
    }
    Ok(())
}

fn pen_zone_seed(bis: &[BI], start: usize) -> Option<((f64, f64), SeedEvidence)> {
    if start < 1 || start + 2 >= bis.len() {
        return None;
    }
    let entry = &bis[start - 1];
    let first = &bis[start];
    let second = &bis[start + 1];
    let third = &bis[start + 2];
    if first.direction == entry.direction
        || second.direction == first.direction
        || third.direction != first.direction
    {
        return None;
    }

    let points = [
        start_value(first),
        end_value(first),
        end_value(second),
        end_value(third),
    ];
    let (direction, upper_points, lower_points) = if entry.direction == Direction::Up {
        (
            PenZoneDirection::Up,
            [points[0], points[2]],
            [points[1], points[3]],
        )
    } else {
        (
            PenZoneDirection::Down,
            [points[1], points[3]],
            [points[0], points[2]],
        )
    };
    let low = lower_points[0].max(lower_points[1]);
    let high = upper_points[0].min(upper_points[1]);
    if low >= high || component_high(entry) < low || component_low(entry) > high {
        return None;
    }
    Some((
        (low, high),
        SeedEvidence {
            entry_component: start - 1,
            entry_direction: entry.direction,
            direction,
            first_three: [start, start + 1, start + 2],
            upper_points,
            lower_points,
        },
    ))
}

fn intersects(low: f64, high: f64, bi: &BI) -> bool {
    component_low(bi) <= high && component_high(bi) >= low
}

/// 已有中枢接收第 `current` 根已完成笔：与核心相交的笔延长构件范围；离开笔收在核心外、紧接的
/// 回试笔整体在核心外时追加三类点。`evidence` 是让事件为人所知的那根笔，`now` 是它的确认时间。
fn advance_zone(
    zone: &mut PenZone,
    bis: &[BI],
    current: usize,
    evidence: usize,
    now: chrono::DateTime<chrono::Utc>,
) {
    if intersects(zone.low, zone.high, &bis[current]) {
        zone.component_end = current;
        zone.end_time = bis[current].end_dt();
        let low = bis[current - 2..=current]
            .iter()
            .map(component_low)
            .fold(f64::NEG_INFINITY, f64::max)
            .max(zone.low);
        let high = bis[current - 2..=current]
            .iter()
            .map(component_high)
            .fold(f64::INFINITY, f64::min)
            .min(zone.high);
        if low < high {
            zone.extensions.push(PenZoneExtension {
                components: [current - 2, current - 1, current],
                low,
                high,
                confirmation_time: now,
                reason: "fixed_rail_overlap".into(),
            });
        }
    }
    let departure = &bis[current - 1];
    let retest = &bis[current];
    let kind = if intersects(zone.low, zone.high, departure)
        && departure.direction == Direction::Up
        && end_value(departure) > zone.high
        && component_low(retest) > zone.high
    {
        Some(ThirdPointKind::ThirdBuy)
    } else if intersects(zone.low, zone.high, departure)
        && departure.direction == Direction::Down
        && end_value(departure) < zone.low
        && component_high(retest) < zone.low
    {
        Some(ThirdPointKind::ThirdSell)
    } else {
        None
    };
    if let Some(kind) = kind {
        zone.lifecycle
            .third_point_attempts
            .push(PenZoneThirdPointAttempt {
                kind,
                state: ThirdPointState::Confirmed,
                departure_component: current - 1,
                retest_component: current,
                resolution_component: Some(evidence),
                resolution_time: Some(now),
                basis: "completed_first_retest_outside_fixed_core".into(),
                confirmed_segment_index: None,
                confirmed_segment_start: None,
                confirmed_segment_end: None,
            });
        zone.lifecycle.termination_type = Some(kind);
        zone.lifecycle.departure_component = Some(current - 1);
        zone.lifecycle.retest_component = Some(current);
        zone.lifecycle.confirmation_time = Some(now);
    }
}

/// 进入笔被首组三笔推翻：向上进入的，三笔里的向下笔跌破进入笔起点；向下进入的反之。被推翻说明
/// 这三笔跨了两段走势（课程 06.3），进入笔并没有进入中枢。
fn entry_undone(bis: &[BI], entry: usize) -> bool {
    let origin = start_value(&bis[entry]);
    bis[entry + 1..=entry + 3]
        .iter()
        .any(|bi| match bis[entry].direction {
            Direction::Up => bi.direction == Direction::Down && end_value(bi) < origin,
            Direction::Down => bi.direction == Direction::Up && end_value(bi) > origin,
        })
}

/// 中枢候选：进入笔和首组三笔已定，核心固定，等同向的出中枢笔。
#[derive(Debug, Clone)]
struct ZoneCandidate {
    low: f64,
    high: f64,
    /// 构件（首组三笔及之后与核心相交的笔）的最低价、最高价。
    bottom: f64,
    top: f64,
    component_end: usize,
    extensions: Vec<PenZoneExtension>,
    evidence: SeedEvidence,
}

enum CandidateStep {
    Pending,
    /// 出中枢笔的位置；`third_point` 为真时，第 `current` 根是留在核心外的回试笔。
    Established {
        exit: usize,
        third_point: bool,
    },
}

fn extension_of(
    low: f64,
    high: f64,
    bis: &[BI],
    current: usize,
    now: chrono::DateTime<chrono::Utc>,
) -> Option<PenZoneExtension> {
    let ext_low = bis[current - 2..=current]
        .iter()
        .map(component_low)
        .fold(f64::NEG_INFINITY, f64::max)
        .max(low);
    let ext_high = bis[current - 2..=current]
        .iter()
        .map(component_high)
        .fold(f64::INFINITY, f64::min)
        .min(high);
    (ext_low < ext_high).then(|| PenZoneExtension {
        components: [current - 2, current - 1, current],
        low: ext_low,
        high: ext_high,
        confirmation_time: now,
        reason: "fixed_rail_overlap".into(),
    })
}

/// 中枢的形成要有进中枢的一笔和出中枢的一笔，两笔同向，中间至少三笔（用户 2026-11-08）。出中枢：
/// 与进入笔同向的笔越过整个中枢的最低（最高）点；或同向笔离开核心后，紧接的回试笔整体留在核心之外。
/// 反向离开核心不作废候选：先确定进入方向（课程 06.2），价格回到核心仍是这一组的震荡。
fn step_candidate(
    candidate: &mut ZoneCandidate,
    bis: &[BI],
    current: usize,
    now: chrono::DateTime<chrono::Utc>,
) -> CandidateStep {
    let pen = &bis[current];
    let entry_direction = candidate.evidence.entry_direction;
    if pen.direction == entry_direction {
        let beyond = match entry_direction {
            Direction::Down => end_value(pen) < candidate.bottom,
            Direction::Up => end_value(pen) > candidate.top,
        };
        if beyond {
            return CandidateStep::Established {
                exit: current,
                third_point: false,
            };
        }
    }
    if intersects(candidate.low, candidate.high, pen) {
        candidate.component_end = current;
        candidate.bottom = candidate.bottom.min(component_low(pen));
        candidate.top = candidate.top.max(component_high(pen));
        if let Some(extension) = extension_of(candidate.low, candidate.high, bis, current, now) {
            candidate.extensions.push(extension);
        }
        return CandidateStep::Pending;
    }
    let departure = &bis[current - 1];
    let left_on_entry_side = match entry_direction {
        Direction::Down => {
            end_value(departure) < candidate.low && component_high(pen) < candidate.low
        }
        Direction::Up => {
            end_value(departure) > candidate.high && component_low(pen) > candidate.high
        }
    };
    if departure.direction == entry_direction && left_on_entry_side {
        return CandidateStep::Established {
            exit: current - 1,
            third_point: true,
        };
    }
    CandidateStep::Pending
}

fn third_point_attempt(
    kind: ThirdPointKind,
    departure: usize,
    retest: usize,
    now: chrono::DateTime<chrono::Utc>,
) -> PenZoneThirdPointAttempt {
    PenZoneThirdPointAttempt {
        kind,
        state: ThirdPointState::Confirmed,
        departure_component: departure,
        retest_component: retest,
        resolution_component: Some(retest),
        resolution_time: Some(now),
        basis: "completed_first_retest_outside_fixed_core".into(),
        confirmed_segment_index: None,
        confirmed_segment_start: None,
        confirmed_segment_end: None,
    }
}

/// Append-only formation decisions: a later return can extend a fixed core,
/// but cannot remove an already published independent zone or third point.
#[derive(Debug, Clone, Default)]
struct PenZoneState {
    zones: Vec<PenZone>,
    candidates: Vec<ZoneCandidate>,
}

impl PenZoneState {
    fn from_bis(bis: &[BI]) -> Self {
        let mut state = Self::default();
        for current in 3..bis.len() {
            state.advance(bis, current);
        }
        state
    }

    fn advance(&mut self, bis: &[BI], current: usize) {
        if current < 3 {
            return;
        }
        let Self { zones, candidates } = self;
        let now = pen_confirmation_time(&bis[current]);
        if let Some(zone) = zones.last_mut()
            && current > zone.component_end
            && current > zone.evidence.completion_component
        {
            advance_zone(zone, bis, current, current, now);
        }

        // 候选逐笔前进，出中枢即成立；同一根笔上有多个候选成立时取进入笔最早的。
        // 首组三笔与更早待定核心的归属在创建时检查；后续笔回到老核心不妨碍本候选成立。
        let mut established = None;
        let mut pending = Vec::with_capacity(candidates.len());
        for mut candidate in candidates.drain(..) {
            if current <= candidate.evidence.first_three[2] {
                pending.push(candidate);
                continue;
            }
            match step_candidate(&mut candidate, bis, current, now) {
                CandidateStep::Pending => pending.push(candidate),
                CandidateStep::Established { exit, third_point } => {
                    if established.is_none() {
                        established = Some((candidate, exit, third_point));
                    }
                }
            }
        }
        *candidates = pending;
        if let Some((candidate, exit, third_point)) = established {
            candidates.clear();
            let first_three = candidate.evidence.first_three;
            let component_end = if candidate.component_end >= exit {
                exit - 1
            } else {
                candidate.component_end
            };
            let extensions = candidate
                .extensions
                .into_iter()
                .filter(|extension| extension.components[2] < exit)
                .collect();
            if let Some(previous) = zones.last_mut() {
                previous.lifecycle.state = PenZoneLifecycleState::Terminated;
                previous.lifecycle.phase_transition = Some(PenZonePhaseTransition {
                    restart_component: candidate.evidence.entry_component,
                    locked_direction: Some(candidate.evidence.entry_direction),
                    confirmation_limit: Some(current),
                    basis: "independent_three_pen_core".into(),
                    confirmed_segment_index: None,
                    confirmed_segment_start: None,
                    confirmed_segment_end: None,
                });
                previous.lifecycle.confirmation_time = Some(now);
            }
            let mut lifecycle = PenZoneLifecycle {
                state: PenZoneLifecycleState::Active,
                termination_type: None,
                departure_component: None,
                retest_component: None,
                confirmation_time: None,
                third_point_attempts: vec![],
                phase_transition: None,
            };
            if third_point {
                let kind = match candidate.evidence.entry_direction {
                    Direction::Up => ThirdPointKind::ThirdBuy,
                    Direction::Down => ThirdPointKind::ThirdSell,
                };
                lifecycle
                    .third_point_attempts
                    .push(third_point_attempt(kind, exit, current, now));
                lifecycle.termination_type = Some(kind);
                lifecycle.departure_component = Some(exit);
                lifecycle.retest_component = Some(current);
                lifecycle.confirmation_time = Some(now);
            }
            zones.push(PenZone {
                index: zones.len(),
                component_start: first_three[0],
                component_end,
                start_time: bis[first_three[0]].start_dt(),
                end_time: bis[component_end].end_dt(),
                low: candidate.low,
                high: candidate.high,
                extensions,
                evidence: PenZoneEvidence {
                    entry_component: candidate.evidence.entry_component,
                    entry_direction: candidate.evidence.entry_direction,
                    direction: candidate.evidence.direction,
                    first_three,
                    upper_points: candidate.evidence.upper_points,
                    lower_points: candidate.evidence.lower_points,
                    completion_component: current,
                    completion_time: now,
                    completion_basis: "same_direction_entry_and_exit".into(),
                },
                lifecycle,
            });
        }

        // 第 current 根补齐了以 current-3 为进入笔的首组三笔：记为候选。之后三笔核心与旧核心重叠只算旧中枢
        // 延伸（课程 07.3）；新中枢须与旧核心分离，且旧中枢已有三类点的离开笔不晚于新进入笔。
        let entry = current - 3;
        if entry_undone(bis, entry) {
            return;
        }
        let Some(((low, high), evidence)) = pen_zone_seed(bis, entry + 1) else {
            return;
        };
        if let Some(previous) = zones.last() {
            let detached = low > previous.high || high < previous.low;
            // Reusing the preceding departure is legitimate; reusing an
            // in-core entry to manufacture a detached zone is not.
            if !detached
                || previous
                    .lifecycle
                    .third_point_attempts
                    .iter()
                    .all(|attempt| attempt.departure_component > entry)
            {
                return;
            }
        }
        let components = &bis[entry + 1..=entry + 3];
        // 只检查后起候选自己的首组三笔；药明康德日线 87.18→106.99 属于这三笔。
        let inside_older = candidates.iter().any(|older| {
            (low > older.high || high < older.low)
                && components
                    .iter()
                    .any(|bi| intersects(older.low, older.high, bi))
        });
        if inside_older {
            return;
        }
        candidates.push(ZoneCandidate {
            low,
            high,
            bottom: components
                .iter()
                .map(component_low)
                .fold(f64::INFINITY, f64::min),
            top: components
                .iter()
                .map(component_high)
                .fold(f64::NEG_INFINITY, f64::max),
            component_end: entry + 3,
            extensions: vec![],
            evidence,
        });
    }
}

/// 已成立的中枢，以及还在等同向出中枢笔的候选（核心已由首组三笔固定）。候选按最新的笔展示，
/// 后面的笔推翻时随重算重画（用户 2026-12-08）；后起的候选与更早候选的核心重叠，只算那个核心的
/// 延伸（课程 07.3），不另列。
fn derive_pen_zones(bis: &[BI]) -> (Vec<PenZone>, Vec<PenZone>) {
    let PenZoneState { zones, candidates } = PenZoneState::from_bis(bis);
    let mut forming = Vec::new();
    let mut shown: Vec<(f64, f64)> = Vec::new();
    for candidate in candidates {
        if shown
            .iter()
            .any(|&(low, high)| candidate.low <= high && candidate.high >= low)
        {
            continue;
        }
        shown.push((candidate.low, candidate.high));
        let first_three = candidate.evidence.first_three;
        let component_end = candidate.component_end;
        let now = pen_confirmation_time(&bis[component_end]);
        forming.push(PenZone {
            index: zones.len() + forming.len(),
            component_start: first_three[0],
            component_end,
            start_time: bis[first_three[0]].start_dt(),
            end_time: bis[component_end].end_dt(),
            low: candidate.low,
            high: candidate.high,
            extensions: candidate.extensions,
            evidence: PenZoneEvidence {
                entry_component: candidate.evidence.entry_component,
                entry_direction: candidate.evidence.entry_direction,
                direction: candidate.evidence.direction,
                first_three,
                upper_points: candidate.evidence.upper_points,
                lower_points: candidate.evidence.lower_points,
                completion_component: component_end,
                completion_time: now,
                completion_basis: "awaiting_same_direction_exit".into(),
            },
            lifecycle: PenZoneLifecycle {
                state: PenZoneLifecycleState::Forming,
                termination_type: None,
                departure_component: None,
                retest_component: None,
                confirmation_time: None,
                third_point_attempts: vec![],
                phase_transition: None,
            },
        });
    }
    (zones, forming)
}

/// Continue a private copy of the confirmed zone state; no hypothetical zone,
/// lifecycle change or third point escapes into the formal structures.
pub(crate) fn derive_expected_structure(
    fixed: &[BI],
    pens: Vec<ExpectedPen>,
    cutoff: chrono::DateTime<chrono::Utc>,
) -> ExpectedStructure {
    use crate::objects::{bi::BIBuilder, fx::FXBuilder, mark::Mark};
    let mut state = PenZoneState::from_bis(fixed);
    let formal_zones = state.zones.len();
    let mut bis = fixed.to_vec();
    let mut departures = Vec::new();
    for pen in &pens {
        let symbol = fixed
            .last()
            .expect("expected pens require a fixed origin")
            .symbol
            .clone();
        let fx = |dt, value, mark| {
            FXBuilder::default()
                .symbol(symbol.clone())
                .dt(dt)
                .mark(mark)
                .high(value)
                .low(value)
                .fx(value)
                .build()
                .expect("display endpoint is buildable")
        };
        let up = pen.direction == Direction::Up;
        bis.push(
            BIBuilder::default()
                .symbol(symbol.clone())
                .fx_a(fx(
                    pen.start_time,
                    pen.start_value,
                    if up { Mark::D } else { Mark::G },
                ))
                .fx_b(fx(
                    pen.end_time,
                    pen.end_value,
                    if up { Mark::G } else { Mark::D },
                ))
                .direction(pen.direction)
                .fxs(vec![])
                .bars(vec![])
                .build()
                .expect("display movement is buildable"),
        );
        let previous_count = state.zones.len();
        state.advance(&bis, bis.len() - 1);
        if state.zones.len() > previous_count {
            let formed = state.zones.last().expect("new expected zone exists");
            departures.push(
                formed
                    .lifecycle
                    .departure_component
                    .unwrap_or(formed.evidence.completion_component),
            );
        }
    }
    let component = |index| ExpectedComponent {
        id: format!("B{index}"),
        expected: index >= fixed.len(),
    };
    let extensions = |items: &[PenZoneExtension]| {
        items
            .iter()
            .map(|e| ExpectedZoneExtension {
                components: e.components.iter().copied().map(component).collect(),
                low: e.low,
                high: e.high,
            })
            .collect()
    };
    let mut zones = Vec::new();
    for (zone, exit) in state.zones[formal_zones..].iter().zip(departures) {
        zones.push(ExpectedZone {
            low: zone.low,
            high: zone.high,
            entry_direction: zone.evidence.entry_direction,
            entry_component: component(zone.evidence.entry_component),
            first_three: zone
                .evidence
                .first_three
                .iter()
                .copied()
                .map(component)
                .collect(),
            extensions: extensions(&zone.extensions),
            start_time: zone.start_time,
            end_time: cutoff,
            status: "预期成立".into(),
            departure_component: Some(component(exit)),
        });
    }
    for candidate in state.candidates {
        let expected = candidate.component_end >= fixed.len();
        zones.push(ExpectedZone {
            low: candidate.low,
            high: candidate.high,
            entry_direction: candidate.evidence.entry_direction,
            entry_component: component(candidate.evidence.entry_component),
            first_three: candidate
                .evidence
                .first_three
                .iter()
                .copied()
                .map(component)
                .collect(),
            extensions: extensions(&candidate.extensions),
            start_time: bis[candidate.evidence.first_three[0]].start_dt(),
            end_time: cutoff,
            status: if expected {
                "含预期笔、待同向离开"
            } else {
                "已确认三笔、待同向离开"
            }
            .into(),
            departure_component: None,
        });
    }
    ExpectedStructure { pens, zones }
}

/// Derive all reusable structures from one immutable, completed-pen sequence.
pub fn derive_structure_analysis(bis: &[BI]) -> Result<StructureAnalysis, StructureError> {
    validate_bis(bis)?;
    let segments = derive_line_segments(bis)?;
    let (zones, forming_zones) = derive_pen_zones(bis);
    Ok(StructureAnalysis {
        algorithm_version: STRUCTURE_ALGORITHM_VERSION.to_string(),
        bis: bis.to_vec(),
        fractals: bis.iter().flat_map(|bi| bi.fxs.clone()).collect(),
        segments,
        zones,
        forming_zones,
        expected_structure: Default::default(),
    })
}
