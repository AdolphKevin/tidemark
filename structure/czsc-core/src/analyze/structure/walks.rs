use std::{collections::BTreeMap, ops::Range};

use super::{PenAsSegment, end_value, intersects, start_value};
use crate::objects::{
    bi::BI,
    direction::Direction,
    structure::{PenZone, Walk, WalkKind, WalkPoint},
};

/// 按已成立的中枢分解走势，候选只用于尚未完成的尾段（用户 2026-12-09，课程 07、09.1）。
pub(super) fn derive_walks(
    bis: &[BI],
    zones: &[PenZone],
    forming: &[PenZone],
    pen_segments: &[PenAsSegment],
) -> Vec<Walk> {
    if zones.is_empty() && forming.len() != 1 {
        return vec![];
    }
    // 同时出现多个候选时，它们可能方向相反。等任一候选先成立，再确立走势边界。
    let candidate = match forming {
        [candidate] => Some(candidate),
        _ => None,
    };

    // 第 i 个端点是第 i 根笔的起点，也是第 i-1 根的终点。
    let mut points = vec![WalkPoint {
        time: bis[0].start_dt(),
        price: start_value(&bis[0]),
    }];
    points.extend(bis.iter().map(|pen| WalkPoint {
        time: pen.end_dt(),
        price: end_value(pen),
    }));

    let mut walks = Vec::new();
    let mut previous = None;
    let mut first = 0;
    while first < zones.len() {
        let mut last = first;
        while let Some(next) = zones.get(last + 1)
            && joins_walk(bis, &zones[last], next)
        {
            last += 1;
        }
        let start_zone = &zones[first];
        let end_zone = &zones[last];
        let direction = start_zone.evidence.entry_direction;
        let from = walk_start(&mut walks, bis, &points, previous, start_zone, pen_segments);
        let next = zones.get(last + 1);
        // 候选也可承接同一段走势，例如它的进入笔就是上一中枢的出中枢笔。
        let continuation =
            candidate.filter(|zone| next.is_none() && joins_walk(bis, end_zone, zone));
        let (to, completed) = if continuation.is_some() {
            (bis.len(), false)
        } else {
            walk_end(bis, &points, end_zone, next.or(candidate))
        };
        let zone_ids: Vec<_> = zones[first..=last]
            .iter()
            .chain(continuation)
            .map(PenZone::id)
            .collect();
        walks.push(Walk {
            kind: if zone_ids.len() == 1 {
                WalkKind::Consolidation
            } else {
                WalkKind::Trend
            },
            direction,
            zone_ids,
            from: points[from].clone(),
            to: points[to].clone(),
            completed,
            forming: continuation.is_some(),
            pen_as_segment: false,
        });
        if continuation.is_some() {
            return walks;
        }
        previous = completed.then_some((to, end_zone.id()));
        first = last + 1;
    }

    if let Some(zone) = candidate {
        let from = walk_start(&mut walks, bis, &points, previous, zone, pen_segments);
        walks.push(Walk {
            kind: WalkKind::Consolidation,
            direction: zone.evidence.entry_direction,
            zone_ids: vec![zone.id()],
            from: points[from].clone(),
            to: points[bis.len()].clone(),
            completed: false,
            forming: true,
            pen_as_segment: false,
        });
    } else if let Some((from, zone)) = previous {
        push_no_zone(
            &mut walks,
            bis,
            &points,
            from..bis.len(),
            zone,
            false,
            pen_segments,
        );
    }
    walks
}

fn joins_walk(bis: &[BI], previous: &PenZone, next: &PenZone) -> bool {
    let direction = previous.evidence.entry_direction;
    direction == next.evidence.entry_direction
        && match direction {
            Direction::Up => next.low > previous.high,
            Direction::Down => next.high < previous.low,
        }
        && return_to_core(bis, previous, next.evidence.entry_component).is_none()
}

fn return_to_core(bis: &[BI], zone: &PenZone, before: usize) -> Option<usize> {
    let exit = zone.evidence.exit_component.expect("成立中枢有出中枢笔");
    (exit + 1..before).find(|&index| {
        let pen = &bis[index];
        pen.direction != zone.evidence.entry_direction && intersects(zone.low, zone.high, pen)
    })
}

fn more_extreme(direction: Direction, price: f64, best: f64) -> bool {
    match direction {
        Direction::Up => price > best,
        Direction::Down => price < best,
    }
}

fn walk_end(
    bis: &[BI],
    points: &[WalkPoint],
    zone: &PenZone,
    next: Option<&PenZone>,
) -> (usize, bool) {
    // 打穿或下一段的进入笔给出检索边界。只有回到核心时，标为已完成，极值仍取到末笔。
    let stop = zone
        .break_component
        .into_iter()
        .chain(next.map(|next| next.evidence.entry_component))
        .min();
    let completed = stop.is_some() || return_to_core(bis, zone, bis.len()).is_some();
    let exit = zone.evidence.exit_component.expect("成立中枢有出中枢笔");
    let mut to = exit + 1;
    for index in to..stop.unwrap_or(bis.len()) {
        if bis[index].direction == zone.evidence.entry_direction
            && more_extreme(
                zone.evidence.entry_direction,
                points[index + 1].price,
                points[to].price,
            )
        {
            to = index + 1;
        }
    }
    (to, completed)
}

fn walk_start(
    walks: &mut Vec<Walk>,
    bis: &[BI],
    points: &[WalkPoint],
    previous: Option<(usize, i64)>,
    zone: &PenZone,
    pen_segments: &[PenAsSegment],
) -> usize {
    let entry = zone.evidence.entry_component;
    let Some((end, reference)) = previous else {
        return entry;
    };
    let opposite = match zone.evidence.entry_direction {
        Direction::Up => Direction::Down,
        Direction::Down => Direction::Up,
    };
    let mut from = end;
    for index in end + 1..=entry {
        if more_extreme(opposite, points[index].price, points[from].price) {
            from = index;
        }
    }
    push_no_zone(walks, bis, points, end..from, reference, true, pen_segments);
    from
}

fn push_no_zone(
    walks: &mut Vec<Walk>,
    bis: &[BI],
    points: &[WalkPoint],
    gap: Range<usize>,
    zone: i64,
    completed: bool,
    pen_segments: &[PenAsSegment],
) {
    if gap.is_empty() {
        return;
    }

    // 只有 C 的两个端点都在这里，才切 A、B、C。贴着分解边界被截断的片仍为无新中枢。
    let mut cuts = vec![gap.start, gap.end];
    let mut segments = BTreeMap::new();
    let first = pen_segments.partition_point(|item| item.pen < gap.start);
    for item in pen_segments[first..]
        .iter()
        .take_while(|item| item.pen < gap.end)
    {
        let endpoints = item.endpoints();
        cuts.extend(
            endpoints
                .into_iter()
                .filter(|&i| gap.start < i && i < gap.end),
        );
        for (index, pair) in endpoints.windows(2).enumerate() {
            segments.insert((pair[0], pair[1]), index == 2);
        }
    }
    cuts.sort_unstable();
    cuts.dedup();
    for pair in cuts.windows(2) {
        let (from, to) = (pair[0], pair[1]);
        let direction = if points[to].price > points[from].price {
            Direction::Up
        } else if points[to].price < points[from].price {
            Direction::Down
        } else {
            bis[from].direction
        };
        let segment = segments.get(&(from, to));
        walks.push(Walk {
            kind: if segment.is_some() {
                WalkKind::Segment
            } else {
                WalkKind::NoZone
            },
            direction,
            zone_ids: vec![zone],
            from: points[from].clone(),
            to: points[to].clone(),
            completed: completed || to < gap.end,
            forming: false,
            pen_as_segment: segment == Some(&true),
        });
    }
}
