//! Incremental standard-feature-sequence line segmentation.
//!
//! This module keeps the two lesson-67/71/78 confirmation cases explicit.
//! It is intentionally private; the public immutable value objects and entry
//! points remain in `analyze::segments`.

use crate::analyze::segments::strict_overlap;
use crate::objects::segment::{
    LineSegment, SegmentAnalysis, SegmentConfirmation, SegmentConfirmationKind, SegmentEndpoint,
    SegmentEndpointMark,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PenDirection {
    Up,
    Down,
}

impl PenDirection {
    fn opposite(self) -> Self {
        match self {
            Self::Up => Self::Down,
            Self::Down => Self::Up,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CombineDirection {
    Up,
    Down,
    Combine,
    Included,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FeatureFractal {
    Top,
    Bottom,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum EndState {
    Confirmed,
    Rejected,
    Incomplete,
}

fn pen_direction(points: &[SegmentEndpoint], index: usize) -> PenDirection {
    if points[index].mark == SegmentEndpointMark::Bottom {
        PenDirection::Up
    } else {
        PenDirection::Down
    }
}

fn pen_high(points: &[SegmentEndpoint], index: usize) -> f64 {
    points[index].value.max(points[index + 1].value)
}

fn pen_low(points: &[SegmentEndpoint], index: usize) -> f64 {
    points[index].value.min(points[index + 1].value)
}

fn pen_end(points: &[SegmentEndpoint], index: usize) -> f64 {
    points[index + 1].value
}

fn valid_segment_seed(points: &[SegmentEndpoint]) -> bool {
    if points.len() < 4 || strict_overlap(points).is_none() {
        return false;
    }
    // Lesson05 pp1-2: the initial three pens cannot start inside their
    // counter-pen extreme. Later single-pen breaks are a different case.
    match points[0].mark {
        SegmentEndpointMark::Bottom => points[2].value >= points[0].value,
        SegmentEndpointMark::Top => points[2].value <= points[0].value,
    }
}

fn valid_segment_end(points: &[SegmentEndpoint]) -> bool {
    let sign = if points[0].mark == SegmentEndpointMark::Bottom {
        1.0
    } else {
        -1.0
    };
    let first = sign * points[1].value;
    let last = sign * points.last().unwrap().value;
    if last >= first {
        return true;
    }
    if points.len() < 6 {
        return false;
    }
    let peaks: Vec<_> = points
        .iter()
        .skip(3)
        .step_by(2)
        .map(|p| sign * p.value)
        .collect();
    // Entire long-pen pattern, not merely any pair of rising highs.
    peaks.len() >= 2
        && peaks.iter().all(|value| *value < first)
        && peaks[peaks.len() - 1] > peaks[peaks.len() - 2]
        && points[2..]
            .iter()
            .all(|p| sign * p.value >= sign * points[0].value)
}

fn segment_break_evidence(
    points: &[SegmentEndpoint],
    start_pen: usize,
    end_pen: usize,
    minimum_pen_count: usize,
    allow_equal_break: bool,
    allow_evidence_pen_start_break: bool,
) -> Option<usize> {
    if end_pen.saturating_sub(start_pen) + 1 < minimum_pen_count {
        return None;
    }
    let start = &points[start_pen];
    let first_end = &points[start_pen + 1];
    for end_point in (start_pen + minimum_pen_count..=end_pen + 1).step_by(2) {
        let break_scan_end = if allow_evidence_pen_start_break {
            // The endpoint at `end_point - 1` starts the evidence pen.  A
            // complete reverse segment takes priority when that same pen also
            // breaks the candidate start; only an earlier break rejects it.
            end_point - 1
        } else {
            end_point
        };
        let start_was_broken = points[start_pen + 2..break_scan_end]
            .iter()
            .filter(|point| point.mark == start.mark)
            .any(|point| match start.mark {
                SegmentEndpointMark::Bottom => point.value < start.value,
                SegmentEndpointMark::Top => point.value > start.value,
            });
        if start_was_broken {
            return None;
        }
        let end = &points[end_point];
        let breaks_first_end = match start.mark {
            SegmentEndpointMark::Bottom => {
                end.value > first_end.value || (allow_equal_break && end.value == first_end.value)
            }
            SegmentEndpointMark::Top => {
                end.value < first_end.value || (allow_equal_break && end.value == first_end.value)
            }
        };
        if breaks_first_end {
            return Some(end_point - 1);
        }
        if end_point >= start_pen + 5 {
            let prior_secondary = &points[end_point - 2];
            let long_first_pen_turn = match start.mark {
                SegmentEndpointMark::Bottom => {
                    prior_secondary.value < first_end.value
                        && end.value < first_end.value
                        && end.value > prior_secondary.value
                }
                SegmentEndpointMark::Top => {
                    prior_secondary.value > first_end.value
                        && end.value > first_end.value
                        && end.value < prior_secondary.value
                }
            };
            if long_first_pen_turn {
                return Some(end_point - 1);
            }
        }
    }
    None
}

fn confirmed_extreme_evidence(
    points: &[SegmentEndpoint],
    extreme_pen: usize,
    final_pen: usize,
) -> Option<usize> {
    let opposite_start = extreme_pen + 1;
    let evidence_pen = segment_break_evidence(points, opposite_start, final_pen, 3, true, false)?;
    strict_overlap(&points[opposite_start..=evidence_pen + 1])?;
    Some(evidence_pen)
}

#[derive(Debug, Clone)]
struct Eigen {
    pens: Vec<usize>,
    merge_direction: CombineDirection,
    high: f64,
    low: f64,
    fractal: FeatureFractal,
    gap: bool,
}

impl Eigen {
    fn new(
        points: &[SegmentEndpoint],
        pen_index: usize,
        merge_direction: CombineDirection,
    ) -> Self {
        Self {
            pens: vec![pen_index],
            merge_direction,
            high: pen_high(points, pen_index),
            low: pen_low(points, pen_index),
            fractal: FeatureFractal::Unknown,
            gap: false,
        }
    }

    fn test_combine(
        &self,
        item_high: f64,
        item_low: f64,
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) -> CombineDirection {
        if self.high >= item_high && self.low <= item_low {
            return CombineDirection::Combine;
        }
        if self.high <= item_high && self.low >= item_low {
            if allow_top_equal == Some(1) && self.high == item_high && self.low > item_low {
                return CombineDirection::Down;
            }
            if allow_top_equal == Some(-1) && self.low == item_low && self.high < item_high {
                return CombineDirection::Up;
            }
            return if exclude_included {
                CombineDirection::Included
            } else {
                CombineDirection::Combine
            };
        }
        if self.high > item_high && self.low > item_low {
            CombineDirection::Down
        } else {
            CombineDirection::Up
        }
    }

    fn try_add(
        &mut self,
        points: &[SegmentEndpoint],
        pen_index: usize,
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) -> CombineDirection {
        let item_high = pen_high(points, pen_index);
        let item_low = pen_low(points, pen_index);
        let direction = self.test_combine(item_high, item_low, exclude_included, allow_top_equal);
        if direction == CombineDirection::Combine {
            self.pens.push(pen_index);
            match self.merge_direction {
                CombineDirection::Up => {
                    self.high = self.high.max(item_high);
                    self.low = self.low.max(item_low);
                }
                CombineDirection::Down => {
                    self.high = self.high.min(item_high);
                    self.low = self.low.min(item_low);
                }
                _ => unreachable!("feature elements merge only upward or downward"),
            }
        }
        direction
    }

    fn update_fractal(
        &mut self,
        previous: &Eigen,
        next: &Eigen,
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) {
        self.fractal = FeatureFractal::Unknown;
        if exclude_included {
            if previous.high <= self.high && next.high <= self.high && next.low < self.low {
                if allow_top_equal == Some(1) || next.high < self.high {
                    self.fractal = FeatureFractal::Top;
                }
            } else if next.high > self.high
                && previous.low >= self.low
                && next.low >= self.low
                && (allow_top_equal == Some(-1) || next.low > self.low)
            {
                self.fractal = FeatureFractal::Bottom;
            }
        } else if previous.high < self.high
            && next.high < self.high
            && previous.low < self.low
            && next.low < self.low
        {
            self.fractal = FeatureFractal::Top;
        } else if previous.high > self.high
            && next.high > self.high
            && previous.low > self.low
            && next.low > self.low
        {
            self.fractal = FeatureFractal::Bottom;
        }
        self.gap = (self.fractal == FeatureFractal::Top && previous.high < self.low)
            || (self.fractal == FeatureFractal::Bottom && previous.low > self.high);
    }

    fn peak_end_pen(&self, points: &[SegmentEndpoint]) -> usize {
        let first_pen = self.pens[0];
        let peak_pen = if pen_direction(points, first_pen) == PenDirection::Up {
            self.pens
                .iter()
                .rev()
                .copied()
                .find(|index| pen_low(points, *index) == self.low)
        } else {
            self.pens
                .iter()
                .rev()
                .copied()
                .find(|index| pen_high(points, *index) == self.high)
        }
        .expect("feature peak must belong to its source pens");
        peak_pen.saturating_sub(1)
    }
}

#[derive(Debug, Clone)]
struct EigenFractal {
    segment_direction: PenDirection,
    elements: Vec<Option<Eigen>>,
    pens: Vec<usize>,
    exclude_included: bool,
    last_evidence_pen: Option<usize>,
    peak_override: Option<usize>,
    confirmed_reverse_end: Option<usize>,
    actual_break_flag: bool,
}

impl EigenFractal {
    fn new(segment_direction: PenDirection) -> Self {
        Self {
            segment_direction,
            elements: vec![None, None, None],
            pens: Vec::new(),
            exclude_included: true,
            last_evidence_pen: None,
            peak_override: None,
            confirmed_reverse_end: None,
            actual_break_flag: true,
        }
    }

    fn merge_direction(&self) -> CombineDirection {
        match self.segment_direction {
            PenDirection::Up => CombineDirection::Up,
            PenDirection::Down => CombineDirection::Down,
        }
    }

    fn clear(&mut self) {
        self.elements = vec![None, None, None];
        self.pens.clear();
        self.last_evidence_pen = None;
        self.confirmed_reverse_end = None;
        self.actual_break_flag = true;
    }

    fn reset(&mut self, points: &[SegmentEndpoint]) -> bool {
        let remaining = self.pens.iter().copied().skip(1).collect::<Vec<_>>();
        if self.exclude_included {
            self.clear();
            for pen in remaining {
                if self.add(points, pen) {
                    return true;
                }
            }
        } else {
            let center_start = self.elements[1]
                .as_ref()
                .expect("center feature exists")
                .pens[0];
            self.elements[0] = self.elements[1].take();
            self.elements[1] = self.elements[2].take();
            self.elements[2] = None;
            self.pens.retain(|index| *index >= center_start);
        }
        false
    }

    fn actual_break(&mut self, points: &[SegmentEndpoint]) -> bool {
        if !self.exclude_included {
            return true;
        }
        let center = self.elements[1].as_ref().expect("center feature exists");
        let right = self.elements[2].as_ref().expect("right feature exists");
        let center_last = *center.pens.last().expect("center feature has a pen");
        if (self.segment_direction == PenDirection::Up && right.low < pen_low(points, center_last))
            || (self.segment_direction == PenDirection::Down
                && right.high > pen_high(points, center_last))
        {
            return true;
        }

        let right_pen = right.pens[0];
        let pen_count = points.len().saturating_sub(1);
        if right_pen + 2 < pen_count {
            match pen_direction(points, right_pen) {
                PenDirection::Down
                    if pen_low(points, right_pen + 2) < pen_low(points, right_pen) =>
                {
                    self.last_evidence_pen = Some(right_pen + 2);
                    return true;
                }
                PenDirection::Up
                    if pen_high(points, right_pen + 2) > pen_high(points, right_pen) =>
                {
                    self.last_evidence_pen = Some(right_pen + 2);
                    return true;
                }
                _ if right_pen + 3 >= pen_count => {
                    self.actual_break_flag = false;
                    return true;
                }
                _ => {}
            }
        } else if right_pen + 1 < pen_count {
            let next = right_pen + 1;
            let already_broken = (self.segment_direction == PenDirection::Up
                && pen_high(points, next) > center.high)
                || (self.segment_direction == PenDirection::Down
                    && pen_low(points, next) < center.low);
            if !already_broken {
                self.actual_break_flag = false;
                return true;
            }
        } else {
            self.actual_break_flag = false;
            return true;
        }
        false
    }

    fn add(&mut self, points: &[SegmentEndpoint], pen_index: usize) -> bool {
        debug_assert_eq!(
            pen_direction(points, pen_index),
            self.segment_direction.opposite()
        );
        self.pens.push(pen_index);
        if self.elements[0].is_none() {
            self.elements[0] = Some(Eigen::new(points, pen_index, self.merge_direction()));
            return false;
        }
        if self.elements[1].is_none() {
            let direction = self.elements[0]
                .as_mut()
                .expect("first feature exists")
                .try_add(points, pen_index, self.exclude_included, None);
            if direction != CombineDirection::Combine {
                self.elements[1] = Some(Eigen::new(points, pen_index, self.merge_direction()));
                let first = self.elements[0].as_ref().expect("first feature exists");
                let second = self.elements[1].as_ref().expect("second feature exists");
                if (self.segment_direction == PenDirection::Up && second.high < first.high)
                    || (self.segment_direction == PenDirection::Down && second.low > first.low)
                {
                    return self.reset(points);
                }
            }
            return false;
        }
        if self.elements[2].is_none() {
            self.last_evidence_pen = Some(pen_index);
            let allow_top_equal = Some(if pen_direction(points, pen_index) == PenDirection::Down {
                1
            } else {
                -1
            });
            let direction = self.elements[1]
                .as_mut()
                .expect("center feature exists")
                .try_add(points, pen_index, false, allow_top_equal);
            if direction == CombineDirection::Combine {
                return false;
            }
            self.elements[2] = Some(Eigen::new(points, pen_index, direction));
            if !self.actual_break(points) {
                return self.reset(points);
            }
            let left = self.elements[0]
                .as_ref()
                .expect("left feature exists")
                .clone();
            let right = self.elements[2]
                .as_ref()
                .expect("right feature exists")
                .clone();
            self.elements[1]
                .as_mut()
                .expect("center feature exists")
                .update_fractal(&left, &right, self.exclude_included, allow_top_equal);
            let fractal = self.elements[1]
                .as_ref()
                .expect("center feature exists")
                .fractal;
            let expected = match self.segment_direction {
                PenDirection::Up => FeatureFractal::Top,
                PenDirection::Down => FeatureFractal::Bottom,
            };
            return if fractal == expected {
                true
            } else {
                self.reset(points)
            };
        }
        unreachable!("a complete feature fractal must be consumed before adding more pens")
    }

    fn peak_end_pen(&self, points: &[SegmentEndpoint]) -> usize {
        self.peak_override.unwrap_or_else(|| {
            self.elements[1]
                .as_ref()
                .expect("center feature exists")
                .peak_end_pen(points)
        })
    }

    fn has_gap(&self) -> bool {
        self.elements[1]
            .as_ref()
            .expect("center feature exists")
            .gap
    }

    fn find_revert_fractal(&mut self, points: &[SegmentEndpoint], begin_pen: usize) -> EndState {
        let pen_count = points.len().saturating_sub(1);
        if begin_pen >= pen_count {
            return EndState::Incomplete;
        }
        let candidate_end_pen = self.peak_end_pen(points);
        let candidate_value = pen_end(points, candidate_end_pen);
        let mut best_extreme = None;
        let mut best_extreme_value = candidate_value;
        let mut reverse = EigenFractal::new(pen_direction(points, begin_pen).opposite());
        for pen in (begin_pen..pen_count).step_by(2) {
            if let Some(extreme_pen) = best_extreme
                && let Some(evidence_pen) =
                    confirmed_extreme_evidence(points, extreme_pen, pen.saturating_sub(1))
            {
                self.last_evidence_pen = Some(evidence_pen);
                self.peak_override = Some(extreme_pen);
                return EndState::Confirmed;
            }
            // A reverse segment and a same-direction new extreme can become
            // visible on the same evidence pen.  The reverse structure must
            // be consumed first: once it yields an accepted result, the old
            // endpoint is no longer allowed to move to that later extreme.
            if reverse.add(points, pen) {
                loop {
                    // M19：连续两次有缺口，第三段成段就同时确认前两段，无须等第三段结束。
                    // 单笔越过原极值、反向段无重叠或起点被破坏时，仍走原来的延伸判断。
                    if self.actual_break_flag
                        && reverse.has_gap()
                        && reverse.actual_break_flag
                        && best_extreme.is_none()
                    {
                        let reverse_end = reverse.peak_end_pen(points);
                        let middle = &points[candidate_end_pen + 1..=reverse_end + 1];
                        let evidence = reverse.last_evidence_pen.unwrap_or(pen);
                        if valid_segment_seed(middle)
                            && valid_segment_end(middle)
                            && confirmed_extreme_evidence(points, reverse_end, evidence).is_some()
                        {
                            self.confirmed_reverse_end = Some(reverse_end);
                            self.last_evidence_pen = Some(evidence);
                            return EndState::Confirmed;
                        }
                    }
                    let mut state = reverse.can_be_end(points);
                    if !reverse.actual_break_flag {
                        state = EndState::Incomplete;
                    }
                    if state != EndState::Rejected {
                        self.last_evidence_pen = reverse.last_evidence_pen.or(Some(pen));
                        return state;
                    }
                    if !reverse.reset(points) {
                        break;
                    }
                }
            }
            let value = pen_end(points, pen);
            let makes_new_extreme = match self.segment_direction {
                PenDirection::Up => value > best_extreme_value,
                PenDirection::Down => value < best_extreme_value,
            };
            if makes_new_extreme {
                let reverse_start = candidate_end_pen + 1;
                let reverse_end = pen.saturating_sub(1);
                let reverse_three_is_possible = reverse_end >= reverse_start + 2
                    && strict_overlap(&points[reverse_start..=reverse_end + 1]).is_some();
                if !reverse_three_is_possible {
                    self.last_evidence_pen = Some(pen);
                    self.peak_override = Some(pen);
                    return EndState::Confirmed;
                }
                best_extreme = Some(pen);
                best_extreme_value = value;
            }
        }
        if let Some(extreme_pen) = best_extreme {
            let final_pen = pen_count - 1;
            if let Some(evidence_pen) = confirmed_extreme_evidence(points, extreme_pen, final_pen) {
                self.last_evidence_pen = Some(evidence_pen);
                self.peak_override = Some(extreme_pen);
                return EndState::Confirmed;
            }
        }
        EndState::Incomplete
    }

    fn can_be_end(&mut self, points: &[SegmentEndpoint]) -> EndState {
        if self.has_gap() {
            let end_pen = self.peak_end_pen(points);
            self.find_revert_fractal(points, end_pen + 2)
        } else if self.actual_break_flag {
            EndState::Confirmed
        } else {
            EndState::Incomplete
        }
    }
}

#[derive(Debug, Clone)]
struct CandidateSegment {
    start_pen: usize,
    end_pen: usize,
    completed: bool,
    confirmation_kind: SegmentConfirmationKind,
    evidence_start_pen: usize,
    evidence_pen: usize,
    has_gap: bool,
}

#[derive(Debug)]
struct SegmentDeriver<'a> {
    points: &'a [SegmentEndpoint],
    segments: Vec<CandidateSegment>,
}

impl<'a> SegmentDeriver<'a> {
    fn new(points: &'a [SegmentEndpoint]) -> Self {
        Self {
            points,
            segments: Vec::new(),
        }
    }

    fn push_segment(
        &mut self,
        end_pen: usize,
        completed: bool,
        kind: SegmentConfirmationKind,
        evidence_pen: usize,
        has_gap: bool,
    ) -> bool {
        let start_pen = self
            .segments
            .last()
            .map_or(0, |segment| segment.end_pen + 1);
        let direction = pen_direction(self.points, end_pen);
        if end_pen < start_pen
            || end_pen - start_pen + 1 < 3
            || (end_pen - start_pen + 1).is_multiple_of(2)
        {
            return false;
        }
        if !valid_segment_seed(&self.points[start_pen..=end_pen + 1]) {
            return false;
        }
        if completed && !valid_segment_end(&self.points[start_pen..=end_pen + 1]) {
            return false;
        }
        if completed {
            let start_value = self.points[start_pen].value;
            let end_value = self.points[end_pen + 1].value;
            if (direction == PenDirection::Up && start_value > end_value)
                || (direction == PenDirection::Down && start_value < end_value)
            {
                return false;
            }
        }
        self.segments.push(CandidateSegment {
            start_pen,
            end_pen,
            completed,
            confirmation_kind: kind,
            evidence_start_pen: start_pen,
            evidence_pen,
            has_gap,
        });
        true
    }

    fn treat_fractal(&mut self, mut feature: EigenFractal) {
        let state = feature.can_be_end(self.points);
        let end_pen = feature.peak_end_pen(self.points);
        if state != EndState::Rejected {
            let completed = state == EndState::Confirmed;
            let kind = if feature.has_gap() {
                SegmentConfirmationKind::SecondFeatureSequenceBreak
            } else {
                SegmentConfirmationKind::FirstFeatureSequenceBreak
            };
            let evidence_pen = feature.last_evidence_pen.unwrap_or(end_pen);
            if !self.push_segment(end_pen, completed, kind, evidence_pen, feature.has_gap()) {
                self.calculate_confirmed(end_pen + 1);
                return;
            }
            if let Some(reverse_end) = feature.confirmed_reverse_end
                && self.push_segment(reverse_end, true, kind, evidence_pen, true)
            {
                self.calculate_confirmed(reverse_end + 1);
            } else if completed {
                self.calculate_confirmed(end_pen + 1);
            }
        } else {
            let restart = feature.pens.get(1).copied().unwrap_or(end_pen + 1);
            self.calculate_confirmed(restart);
        }
    }

    fn calculate_confirmed(&mut self, begin_pen: usize) {
        let pen_count = self.points.len().saturating_sub(1);
        if begin_pen >= pen_count {
            return;
        }
        let mut up = EigenFractal::new(PenDirection::Up);
        let mut down = EigenFractal::new(PenDirection::Down);
        let last_direction = self
            .segments
            .last()
            .map(|segment| pen_direction(self.points, segment.end_pen))
            .or_else(|| Some(pen_direction(self.points, begin_pen).opposite()));
        for pen in begin_pen..pen_count {
            let mut triggered = None;
            let direction = pen_direction(self.points, pen);
            if direction == PenDirection::Down && last_direction != Some(PenDirection::Up) {
                if up.add(self.points, pen) {
                    triggered = Some(up.clone());
                }
            } else if direction == PenDirection::Up
                && last_direction != Some(PenDirection::Down)
                && down.add(self.points, pen)
            {
                triggered = Some(down.clone());
            }

            if let Some(feature) = triggered {
                self.treat_fractal(feature);
                return;
            }
        }
    }

    fn collect_tail(&mut self) {
        let pen_count = self.points.len().saturating_sub(1);
        while self
            .segments
            .last()
            .is_some_and(|segment| !segment.completed)
        {
            self.segments.pop();
        }
        let start_pen = self
            .segments
            .last()
            .map_or(0, |segment| segment.end_pen + 1);
        if start_pen >= pen_count || pen_count - start_pen < 3 {
            return;
        }
        let direction = pen_direction(self.points, start_pen);
        let desired_end_direction = direction;
        let mut candidates = (start_pen + 2..pen_count)
            .filter(|index| pen_direction(self.points, *index) == desired_end_direction)
            .collect::<Vec<_>>();
        if candidates.is_empty() {
            return;
        }
        candidates.sort_unstable();
        let end_pen = match direction {
            PenDirection::Up => candidates.into_iter().max_by(|left, right| {
                pen_end(self.points, *left)
                    .partial_cmp(&pen_end(self.points, *right))
                    .expect("finite endpoint prices")
            }),
            PenDirection::Down => candidates.into_iter().min_by(|left, right| {
                pen_end(self.points, *left)
                    .partial_cmp(&pen_end(self.points, *right))
                    .expect("finite endpoint prices")
            }),
        };
        let Some(end_pen) = end_pen else {
            return;
        };
        let start_value = self.points[start_pen].value;
        let end_value = self.points[end_pen + 1].value;
        if (direction == PenDirection::Up && end_value <= start_value)
            || (direction == PenDirection::Down && end_value >= start_value)
        {
            return;
        }
        if valid_segment_seed(&self.points[start_pen..=end_pen + 1]) {
            self.segments.push(CandidateSegment {
                start_pen,
                end_pen,
                completed: false,
                confirmation_kind: SegmentConfirmationKind::OppositeThreePenSegment,
                evidence_start_pen: start_pen,
                evidence_pen: end_pen,
                has_gap: false,
            });
        }
    }

    fn finish(mut self) -> SegmentAnalysis {
        self.calculate_confirmed(0);
        self.collect_tail();

        let mut finished = Vec::new();
        let mut running = None;
        for segment in self.segments {
            let Some(overlap) =
                strict_overlap(&self.points[segment.start_pen..=segment.end_pen + 1])
            else {
                continue;
            };
            let confirmation = segment.completed.then(|| SegmentConfirmation {
                confirmation_type: segment.confirmation_kind,
                confirmation_time: self.points[segment.evidence_pen + 1].time,
                source_positions: self.points
                    [segment.evidence_start_pen..=segment.evidence_pen + 1]
                    .iter()
                    .map(|point| point.position)
                    .collect(),
                has_gap: segment.has_gap,
            });
            let item = LineSegment {
                start: self.points[segment.start_pen].clone(),
                end: self.points[segment.end_pen + 1].clone(),
                component_start: segment.start_pen,
                component_end: segment.end_pen,
                first_three_overlap: overlap,
                confirmation,
                completed: segment.completed,
            };
            if item.completed {
                finished.push(item);
            } else {
                running = Some(item);
            }
        }
        SegmentAnalysis { finished, running }
    }
}

fn derive_initial_phase_analysis(points: &[SegmentEndpoint]) -> SegmentAnalysis {
    let mut candidates = Vec::new();
    for start in 0..points.len().saturating_sub(3) {
        if !valid_segment_seed(&points[start..]) {
            continue;
        }
        let mut candidate = SegmentDeriver::new(&points[start..]).finish();
        shift_analysis_components(&mut candidate, start);
        candidates.push((start, candidate));
    }
    // Before the first segment only, discard prefixes whose first three pens
    // can never form a segment. Freeze the first causally confirmed origin.
    let best = candidates
        .iter()
        .enumerate()
        .filter_map(|(i, (start, a))| {
            a.finished
                .first()
                .and_then(|s| s.confirmation.as_ref())
                .map(|c| (c.confirmation_time, *start, i))
        })
        .min();
    if let Some((_, _, index)) = best {
        return candidates.swap_remove(index).1;
    }
    candidates
        .into_iter()
        .find(|(_, a)| a.running.is_some())
        .map(|(_, a)| a)
        .unwrap_or_default()
}

pub(crate) fn derive_chan_segments(points: &[SegmentEndpoint]) -> SegmentAnalysis {
    if points.len() < 4 {
        return SegmentAnalysis::default();
    }

    // Feature-element containment is tail-sensitive: a much later pen can
    // otherwise merge old feature elements and make an already confirmed
    // endpoint disappear. Replay prefixes and freeze a completed segment at
    // the first prefix that confirms it. Only the tail after the last frozen
    // endpoint is recalculated.
    let mut finished = Vec::new();
    for prefix_end in 4..=points.len() {
        loop {
            let tail_start = finished
                .last()
                .map_or(0, |segment: &LineSegment| segment.component_end + 1);
            if prefix_end.saturating_sub(tail_start) < 4 {
                break;
            }

            let analysis = if finished.is_empty() {
                derive_initial_phase_analysis(&points[..prefix_end])
            } else {
                let mut tail = SegmentDeriver::new(&points[tail_start..prefix_end]).finish();
                shift_analysis_components(&mut tail, tail_start);
                tail
            };
            let newly_finished = analysis.finished;
            if newly_finished.is_empty() {
                break;
            }

            let before = finished.len();
            for mut segment in newly_finished {
                if finished
                    .last()
                    .is_some_and(|last| segment.component_start != last.component_end + 1)
                {
                    break;
                }
                if let Some(confirmation) = &mut segment.confirmation {
                    // First prefix that can actually produce the conclusion,
                    // not a retrospectively selected evidence endpoint.
                    confirmation.confirmation_time = points[prefix_end - 1].time;
                    if !confirmation
                        .source_positions
                        .contains(&points[prefix_end - 1].position)
                    {
                        confirmation
                            .source_positions
                            .push(points[prefix_end - 1].position);
                    }
                }
                finished.push(segment);
            }
            if finished.len() == before {
                break;
            }
        }
    }

    let tail_start = finished
        .last()
        .map_or(0, |segment: &LineSegment| segment.component_end + 1);
    let mut tail = if points.len().saturating_sub(tail_start) >= 4 {
        if finished.is_empty() {
            derive_initial_phase_analysis(points)
        } else {
            SegmentDeriver::new(&points[tail_start..]).finish()
        }
    } else {
        SegmentAnalysis::default()
    };
    if !finished.is_empty() {
        shift_analysis_components(&mut tail, tail_start);
    }
    debug_assert!(tail.finished.is_empty());
    SegmentAnalysis {
        finished,
        running: tail.running,
    }
}

fn shift_analysis_components(analysis: &mut SegmentAnalysis, offset: usize) {
    for segment in analysis
        .finished
        .iter_mut()
        .chain(analysis.running.iter_mut())
    {
        segment.component_start += offset;
        segment.component_end += offset;
    }
}
