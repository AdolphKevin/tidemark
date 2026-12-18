// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

//! Canonical pen, line-segment, and pen-zone derivation.

use crate::analyze::segments::{SegmentError, derive_line_segments};
use crate::objects::bi::BI;
use crate::objects::direction::Direction;
use crate::objects::segment::{LineSegment, SegmentAnalysis};
use crate::objects::structure::{
    ExpectedComponent, ExpectedPen, ExpectedStructure, ExpectedZone, ExpectedZoneExtension,
    PenZone, PenZoneDirection, PenZoneEvidence, PenZoneExtension, PenZoneLevelPoint,
    PenZoneLifecycle, PenZoneLifecycleState, PenZoneMaintenance, PenZoneMaintenanceExit,
    PenZonePhaseTransition, PenZoneThirdPointAttempt, STRUCTURE_ALGORITHM_VERSION,
    StructureAnalysis, ThirdPointKind, ThirdPointState,
};
use chrono::{DateTime, Utc};
use thiserror::Error;

mod walks;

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
        || crosses_entry_origin(entry, first)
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

fn ranges_intersect(low: f64, high: f64, a: f64, b: f64) -> bool {
    a <= high && b >= low
}

fn intersects(low: f64, high: f64, bi: &BI) -> bool {
    ranges_intersect(low, high, component_low(bi), component_high(bi))
}

/// 大一级别的一笔，端点各用所在那根大级别 K 线的时间范围（前一根的结束时间，本根的结束时间] 表示。
/// 用来判断本级别的一笔是不是同时也是大一级别的一笔。
#[derive(Debug, Clone, PartialEq)]
pub struct HigherLevelPen {
    pub direction: Direction,
    pub start: (DateTime<Utc>, DateTime<Utc>),
    pub end: (DateTime<Utc>, DateTime<Utc>),
}

impl HigherLevelPen {
    fn is(&self, pen: &BI) -> bool {
        let within =
            |window: (DateTime<Utc>, DateTime<Utc>), time| window.0 < time && time <= window.1;
        self.direction == pen.direction
            && within(self.start, pen.start_dt())
            && within(self.end, pen.end_dt())
    }
}

struct PenAsSegment {
    first_start: usize,
    second_start: usize,
    pen: usize,
}

impl PenAsSegment {
    /// A、B、C 的四个笔端点；笔 i 连接端点 i 和 i+1。
    fn endpoints(&self) -> [usize; 4] {
        [self.first_start, self.second_start, self.pen, self.pen + 1]
    }
}

/// 线段 A、线段 B 之后的第一根笔 C 同时也是大一级别的一笔时，C 看成线段（用户 2026-12-09：
/// “这一笔既是 15 分钟一笔，也是更大级别的一笔”，大级别围绕这三段形成中枢）。没有大一级别的笔时不判。
fn pens_as_segments(
    bis: &[BI],
    finished: &[LineSegment],
    higher: &[HigherLevelPen],
) -> Vec<PenAsSegment> {
    finished
        .windows(2)
        .filter_map(|pair| {
            let a = &pair[0];
            let b = &pair[1];
            let pen = b.component_end + 1;
            let c = bis.get(pen)?;
            (b.component_start == a.component_end + 1 && higher.iter().any(|item| item.is(c)))
                .then_some(PenAsSegment {
                    first_start: a.component_start,
                    second_start: b.component_start,
                    pen,
                })
        })
        .collect()
}

/// 在整条笔序列的最终线段（含未完成段）中找第 3 条穿过核心的线段。
/// 段内首根穿过核心的笔给出升级位置。级别按组成计算（用户 2026-12-09，课程 08.2、08.6）。
fn level_upgrade_pen(zone: &PenZone, bis: &[BI], segments: &SegmentAnalysis) -> Option<usize> {
    let segment = segments
        .finished
        .iter()
        .chain(&segments.running)
        .filter(|segment| {
            let a = segment.start.value;
            let b = segment.end.value;
            segment.component_start >= zone.evidence.first_three[0]
                && ranges_intersect(zone.low, zone.high, a.min(b), a.max(b))
        })
        .nth(2)?;
    (segment.component_start..=segment.component_end)
        .find(|&index| intersects(zone.low, zone.high, &bis[index]))
}

fn segment_range(bis: &[BI], segment: &LineSegment) -> (f64, f64) {
    bis[segment.component_start..=segment.component_end]
        .iter()
        .fold((f64::INFINITY, f64::NEG_INFINITY), |(low, high), pen| {
            (low.min(component_low(pen)), high.max(component_high(pen)))
        })
}

/// 本级三类点取已完成的反向回试段，且其全部构件笔都留在核心外（用户 2026-12-09，课程 09.4、16.1）。
fn level_point(
    zone: &PenZone,
    bis: &[BI],
    finished: &[LineSegment],
    retest_index: usize,
) -> Option<PenZoneLevelPoint> {
    let upgraded = zone.level_up?;
    let departure_index = retest_index - 1;
    let departure = &finished[departure_index];
    let retest = &finished[retest_index];
    // 升级笔的结束端点也是下一笔的起点，离开段可以从这个端点开始。
    if departure.start.time < upgraded {
        return None;
    }
    let (departure_low, departure_high) = segment_range(bis, departure);
    if !ranges_intersect(zone.low, zone.high, departure_low, departure_high) {
        return None;
    }
    let (retest_low, retest_high) = segment_range(bis, retest);
    let kind = if departure.end.value > zone.high
        && departure.end.value > departure.start.value
        && retest.end.value < retest.start.value
        && retest_low > zone.high
    {
        ThirdPointKind::ThirdBuy
    } else if departure.end.value < zone.low
        && departure.end.value < departure.start.value
        && retest.end.value > retest.start.value
        && retest_high < zone.low
    {
        ThirdPointKind::ThirdSell
    } else {
        return None;
    };
    Some(PenZoneLevelPoint {
        kind,
        time: retest.end.time,
        price: retest.end.value,
        departure_segment: departure_index,
        retest_segment: retest_index,
    })
}

/// 末中枢逐笔记下走势打穿、核心延伸和三类点。`now` 是当前笔的确认时间。
/// 当前笔给出回试笔已确认的三类点时返回真。
fn advance_zone(zone: &mut PenZone, bis: &[BI], current: usize, now: DateTime<Utc>) -> bool {
    let pen = &bis[current];
    if zone.break_component.is_none()
        && zone
            .evidence
            .exit_component
            .is_some_and(|exit| current > exit)
        && pen.direction != zone.evidence.entry_direction
        && zone
            .formation_far_end
            .is_some_and(|far_end| match pen.direction {
                Direction::Down => end_value(pen) < far_end,
                Direction::Up => end_value(pen) > far_end,
            })
    {
        zone.break_component = Some(current);
    }
    if intersects(zone.low, zone.high, &bis[current]) {
        zone.component_end = current;
        zone.end_time = bis[current].end_dt();
        if let Some(extension) = extension_of(zone.low, zone.high, bis, current, now) {
            zone.extensions.push(extension);
        }
    }
    let Some(attempt) = zone_retest(zone.low, zone.high, bis, current, now) else {
        return false;
    };
    zone.lifecycle.termination_type = Some(attempt.kind);
    zone.lifecycle.departure_component = Some(attempt.departure_component);
    zone.lifecycle.retest_component = Some(attempt.retest_component);
    zone.lifecycle.confirmation_time = Some(now);
    zone.lifecycle.third_point_attempts.push(attempt);
    bis[current].confirmed_at.is_some()
}

fn zone_retest(
    low: f64,
    high: f64,
    bis: &[BI],
    current: usize,
    now: DateTime<Utc>,
) -> Option<PenZoneThirdPointAttempt> {
    let departure = &bis[current - 1];
    let retest = &bis[current];
    if !intersects(low, high, departure) {
        return None;
    }
    let kind = match departure.direction {
        Direction::Up if end_value(departure) > high && component_low(retest) > high => {
            ThirdPointKind::ThirdBuy
        }
        Direction::Down if end_value(departure) < low && component_high(retest) < low => {
            ThirdPointKind::ThirdSell
        }
        _ => return None,
    };
    Some(third_point_attempt(kind, current - 1, current, now))
}

/// 记下保留期间的延伸和三类点；回试笔已确认的三类点出现时返回真，维持到此结束。
fn advance_maintenance(zone: &mut PenZone, bis: &[BI], current: usize, now: DateTime<Utc>) -> bool {
    let maintenance = zone.maintenance.as_mut().expect("维持保留中的中枢有记录");
    if intersects(zone.low, zone.high, &bis[current]) {
        maintenance.extension_components.push(current);
        maintenance.end = bis[current].end_dt();
    }
    let Some(attempt) = zone_retest(zone.low, zone.high, bis, current, now) else {
        return false;
    };
    maintenance.third_point_attempts.push(attempt);
    bis[current].confirmed_at.is_some()
}

/// 同向出中枢前，任一笔越过进入笔起点就推翻候选（用户 2026-12-10）。
fn crosses_entry_origin(entry: &BI, pen: &BI) -> bool {
    let origin = start_value(entry);
    match entry.direction {
        Direction::Up => component_low(pen) < origin,
        Direction::Down => component_high(pen) > origin,
    }
}

/// 中枢候选：进入笔和首组三笔已定，核心固定，等同向的出中枢笔。
#[derive(Debug, Clone)]
struct ZoneCandidate {
    low: f64,
    high: f64,
    /// 同一段走势中，建候选时用来判定核心分离的末中枢编号。
    same_walk_zone: Option<usize>,
    /// 构件（首组三笔及之后与核心相交的笔）的最低价、最高价。
    bottom: f64,
    top: f64,
    component_end: usize,
    extensions: Vec<PenZoneExtension>,
    evidence: SeedEvidence,
}

impl ZoneCandidate {
    fn formation_far_end(&self, bis: &[BI], exit: usize) -> f64 {
        // 三类点成立时，离开笔上一步可能已经计入候选。固定远端时只取离开之前的构件。
        let components = bis[self.evidence.first_three[0]..exit]
            .iter()
            .filter(|pen| intersects(self.low, self.high, pen));
        match self.evidence.entry_direction {
            Direction::Up => components.map(component_low).fold(f64::INFINITY, f64::min),
            Direction::Down => components
                .map(component_high)
                .fold(f64::NEG_INFINITY, f64::max),
        }
    }
}

enum CandidateStep {
    Pending,
    Invalidated,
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
/// 反向离开核心后继续等同向出中枢，直到进入笔起点被越过或形成新的反向核心（用户 2026-12-10）。
fn step_candidate(
    candidate: &mut ZoneCandidate,
    last_zone: Option<&PenZone>,
    bis: &[BI],
    current: usize,
    now: chrono::DateTime<chrono::Utc>,
) -> CandidateStep {
    let pen = &bis[current];
    if last_zone.is_some_and(|zone| {
        candidate.same_walk_zone == Some(zone.index) && intersects(zone.low, zone.high, pen)
    }) {
        return CandidateStep::Invalidated;
    }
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
    if crosses_entry_origin(&bis[candidate.evidence.entry_component], pen) {
        return CandidateStep::Invalidated;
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
    retained: Option<RetainedZone>,
    latest_upgrade: Option<usize>,
    /// 末中枢最近的三类点（笔级或本级）之后还没有笔回到核心：已经离开，新中枢成立时不保留（用户 2026-12-10）。
    latest_left: bool,
}

#[derive(Debug, Clone, Copy)]
struct RetainedZone {
    index: usize,
    /// 进入保留时还是笔中枢，最终线段已经给出之后的升级笔。
    upgrade: Option<usize>,
    /// 从开始维持或上次确认延续起，第一个反向中枢的进入笔。
    first_opposite_entry: Option<usize>,
}

impl RetainedZone {
    /// 相邻核心连续重叠时，看整段走势最开始的同向中枢（用户 2026-12-11）。
    fn continues_with(&mut self, first: &PenZone, new_zone: &PenZone, bis: &[BI]) -> bool {
        if !ranges_intersect(first.low, first.high, new_zone.low, new_zone.high) {
            return false;
        }
        let direction = first.evidence.entry_direction;
        if new_zone.evidence.entry_direction != direction {
            self.first_opposite_entry
                .get_or_insert(new_zone.evidence.entry_component);
            return true;
        }
        let Some(opposite) = self.first_opposite_entry.take() else {
            return true;
        };
        // Claude 的读法：反向中枢进入笔之后，须严格越过此前整段的同向极值，才算延续。
        let before = &bis[first.evidence.entry_component..=opposite];
        let after = &bis[opposite + 1..=new_zone.evidence.completion_component];
        match direction {
            Direction::Up => {
                let high = before
                    .iter()
                    .map(component_high)
                    .fold(f64::NEG_INFINITY, f64::max);
                after.iter().any(|pen| component_high(pen) > high)
            }
            Direction::Down => {
                let low = before
                    .iter()
                    .map(component_low)
                    .fold(f64::INFINITY, f64::min);
                after.iter().any(|pen| component_low(pen) < low)
            }
        }
    }
}

impl PenZoneState {
    fn from_bis(bis: &[BI], segments: &SegmentAnalysis, pen_segments: &[PenAsSegment]) -> Self {
        let mut state = Self::default();
        for current in 3..bis.len() {
            state.advance(bis, current, segments, pen_segments);
        }
        state
    }

    /// 新中枢成立时，核心不再连续重叠或整段走势已经转向，旧中枢的维持到这根笔结束。
    fn close_retained(
        zones: &mut [PenZone],
        retained: &mut Option<RetainedZone>,
        time: DateTime<Utc>,
    ) {
        if let Some(holder) = retained.take() {
            let maintenance = zones[holder.index]
                .maintenance
                .as_mut()
                .expect("维持保留中的中枢有记录");
            maintenance.to = Some(time);
            maintenance.reason = Some(PenZoneMaintenanceExit::NewZone);
        }
    }

    fn advance(
        &mut self,
        bis: &[BI],
        current: usize,
        segments: &SegmentAnalysis,
        pen_segments: &[PenAsSegment],
    ) {
        if current < 3 {
            return;
        }
        let Self {
            zones,
            candidates,
            retained,
            latest_upgrade,
            latest_left,
        } = self;
        let now = pen_confirmation_time(&bis[current]);
        let pen_end = bis[current].end_dt();
        let finished = &segments.finished;
        let retest = finished
            .binary_search_by_key(&current, |segment| segment.component_end)
            .ok()
            .filter(|&index| index > 0);
        let current_level_point =
            |zone: &PenZone| retest.and_then(|index| level_point(zone, bis, finished, index));
        if let Some(holder) = retained.as_mut() {
            let zone = &mut zones[holder.index];
            if holder.upgrade == Some(current) {
                zone.level_up = Some(pen_end);
                holder.upgrade = None;
            }
            let pen_third_point = advance_maintenance(zone, bis, current, now);
            let level_point = current_level_point(zone);
            if pen_third_point || level_point.is_some() {
                let maintenance = zone.maintenance.as_mut().expect("维持保留中的中枢有记录");
                maintenance.to = Some(pen_end);
                maintenance.reason = Some(PenZoneMaintenanceExit::ThirdPoint);
                maintenance.level_point = level_point;
                *retained = None;
            }
        }
        if let Some(zone) = zones.last_mut() {
            if current > zone.component_end
                && current > zone.evidence.completion_component
                && advance_zone(zone, bis, current, now)
            {
                *latest_left = true;
            }
            // 三类点之后又回到核心，是末中枢在延伸，还没有离开。
            if *latest_left && intersects(zone.low, zone.high, &bis[current]) {
                *latest_left = false;
            }
            if let Some(point) = current_level_point(zone) {
                zone.latest_level_points.push(point);
                *latest_left = true;
            }
        }
        // 有保留对象时末中枢不排升级（见下），这里升级的末中枢前面没有保留中的旧中枢。
        if *latest_upgrade == Some(current)
            && let Some(zone) = zones.last_mut()
        {
            zone.level_up = Some(pen_end);
            *latest_upgrade = None;
        }

        // 第三笔可能先完成反向重叠，再越过进入笔起点，甚至越过旧候选的极值。
        // 第一笔未越过起点时，重叠区受第一笔限制，第三笔延伸越过起点也不改变它。
        // 先用这段重叠淘汰反向旧候选，再判断同一笔能否出中枢（春秋电子 30 分 B40）。
        let entry = current - 3;
        let seed = pen_zone_seed(bis, entry + 1);
        if let Some(((low, high), ref evidence)) = seed {
            candidates.retain(|older| {
                older.evidence.entry_direction == evidence.entry_direction
                    || ranges_intersect(older.low, older.high, low, high)
            });
        }

        // 候选逐笔前进，出中枢即成立；同一根笔上有多个候选成立时取进入笔最早的。
        let mut established = None;
        let mut pending = Vec::with_capacity(candidates.len());
        for mut candidate in candidates.drain(..) {
            if current <= candidate.evidence.first_three[2] {
                pending.push(candidate);
                continue;
            }
            match step_candidate(&mut candidate, zones.last(), bis, current, now) {
                CandidateStep::Pending => pending.push(candidate),
                CandidateStep::Invalidated => {}
                CandidateStep::Established { exit, third_point } => {
                    // 三类点成立时，检查实际的离开笔，回试笔只提供确认。
                    if pen_segments
                        .binary_search_by_key(&exit, |item| item.pen)
                        .is_ok()
                    {
                        continue;
                    }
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
            let formation_far_end = candidate.formation_far_end(bis, exit);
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
            let mut zone = PenZone {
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
                    exit_component: Some(exit),
                    completion_component: current,
                    completion_time: now,
                    completion_basis: "same_direction_entry_and_exit".into(),
                },
                lifecycle,
                formation_far_end: Some(formation_far_end),
                break_component: None,
                level_up: None,
                latest_level_points: vec![],
                maintenance: None,
            };
            let previous_upgrade = *latest_upgrade;
            *latest_upgrade = level_upgrade_pen(&zone, bis, segments);
            if let Some(index) = *latest_upgrade
                && index <= current
            {
                zone.level_up = Some(bis[index].end_dt());
                *latest_upgrade = None;
            }
            let overlaps_previous = zones.last().is_some_and(|previous| {
                ranges_intersect(previous.low, previous.high, zone.low, zone.high)
            });
            if let Some(holder) = retained.as_mut()
                && (!overlaps_previous || !holder.continues_with(&zones[holder.index], &zone, bis))
            {
                Self::close_retained(zones, retained, pen_end);
            }
            if retained.is_none()
                && overlaps_previous
                && !*latest_left
                && let Some(previous) = zones.last_mut()
            {
                previous.maintenance = Some(PenZoneMaintenance {
                    from: pen_end,
                    to: None,
                    reason: None,
                    end: pen_end,
                    extension_components: vec![],
                    third_point_attempts: vec![],
                    level_point: None,
                });
                *retained = Some(RetainedZone {
                    index: previous.index,
                    upgrade: previous_upgrade,
                    first_opposite_entry: (previous.evidence.entry_direction
                        != zone.evidence.entry_direction)
                        .then_some(zone.evidence.entry_component),
                });
            }
            // 进入或继续维持时，只取消新中枢尚未发生的升级。
            if retained.is_some() {
                *latest_upgrade = None;
            }
            zone.latest_level_points.extend(current_level_point(&zone));
            *latest_left = !zone.latest_level_points.is_empty()
                || (third_point && bis[current].confirmed_at.is_some());
            zones.push(zone);
        }

        let Some(((low, high), evidence)) = seed else {
            return;
        };
        // 第二笔与进入笔同向。第一笔已在找重叠时检查，第三笔越过起点只推翻新候选。
        if crosses_entry_origin(&bis[entry], &bis[current]) {
            return;
        }
        let components = &bis[entry + 1..=entry + 3];
        // 同向的旧候选仍按新候选首组三笔是否回到旧核心判断归属。
        let inside_older = candidates.iter().any(|older| {
            older.evidence.entry_direction == evidence.entry_direction
                && !ranges_intersect(older.low, older.high, low, high)
                && components
                    .iter()
                    .any(|bi| intersects(older.low, older.high, bi))
        });
        if inside_older {
            return;
        }
        // 用户 2026-12-11：先按定义分解，再看相邻核心是否重叠、是否维持。
        // 把末中枢出中枢后的反方向进入视为另一段走势，是 Claude 的读法，待用户确认。
        let reverse_walk = zones.last().is_some_and(|previous| {
            evidence.entry_direction != previous.evidence.entry_direction
                && previous
                    .evidence
                    .exit_component
                    .is_some_and(|exit| entry > exit)
        });
        // 其余情况在打穿之前要求独立核心和旧中枢的离开证据，
        // 打穿之后的新走势可以另立重叠中枢（课程 30.3）。
        let same_walk_zone = zones.last().filter(|previous| {
            !reverse_walk
                && previous
                    .break_component
                    .is_none_or(|broken_at| entry < broken_at)
        });
        if let Some(previous) = same_walk_zone {
            let detached = low > previous.high || high < previous.low;
            // 用户于 2026-12-11 指出瑞芯微 30 分的“趋势上 2 枢”画错了。Claude 按
            // review/user-method.md 的现行读法补查：进入笔可复用旧离开笔，构件碰到旧核心算延伸。
            if !detached
                || previous
                    .lifecycle
                    .third_point_attempts
                    .iter()
                    .all(|attempt| attempt.departure_component > entry)
                || components
                    .iter()
                    .any(|pen| intersects(previous.low, previous.high, pen))
            {
                return;
            }
        }
        candidates.push(ZoneCandidate {
            low,
            high,
            same_walk_zone: same_walk_zone.map(|zone| zone.index),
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
fn derive_pen_zones(
    bis: &[BI],
    segments: &SegmentAnalysis,
    pen_segments: &[PenAsSegment],
) -> (Vec<PenZone>, Vec<PenZone>) {
    let PenZoneState {
        zones, candidates, ..
    } = PenZoneState::from_bis(bis, segments, pen_segments);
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
                exit_component: None,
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
            formation_far_end: None,
            break_component: None,
            level_up: None,
            latest_level_points: vec![],
            maintenance: None,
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
    // 预期笔是现有的假设数据。只由实际输出的线段决定正式中枢的级别与维持。
    let segments = SegmentAnalysis::default();
    let mut state = PenZoneState::from_bis(fixed, &segments, &[]);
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
        state.advance(&bis, bis.len() - 1, &segments, &[]);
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
    derive_structure_analysis_with(bis, &[])
}

/// 同上，另给出大一级别的笔，用来认出看成线段的一笔。
pub fn derive_structure_analysis_with(
    bis: &[BI],
    higher: &[HigherLevelPen],
) -> Result<StructureAnalysis, StructureError> {
    validate_bis(bis)?;
    let segments = derive_line_segments(bis)?;
    let pen_segments = pens_as_segments(bis, &segments.finished, higher);
    let (zones, forming_zones) = derive_pen_zones(bis, &segments, &pen_segments);
    let walks = walks::derive_walks(bis, &zones, &forming_zones, &pen_segments);
    Ok(StructureAnalysis {
        algorithm_version: STRUCTURE_ALGORITHM_VERSION.to_string(),
        bis: bis.to_vec(),
        confirmed_pen_count: bis.len(),
        fractals: bis.iter().flat_map(|bi| bi.fxs.clone()).collect(),
        segments,
        zones,
        forming_zones,
        walks,
        expected_structure: Default::default(),
    })
}
