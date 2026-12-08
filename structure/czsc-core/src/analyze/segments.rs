// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

//! Standard feature-sequence line-segment analysis.
//!
//! The implementation follows the completed-structure contract used by
//! `chan_product`: completed pens are the only inputs; an endpoint is frozen by
//! one of the two feature-sequence break forms or by a subsequently completed
//! opposite three-pen segment; the tail may contain at most one running
//! segment.  The incremental organization of `Vespa314/chan.py`'s MIT-licensed
//! `SegListChan` / `EigenFX` implementation was used as an independent design
//! reference.  This module is an original Rust implementation and preserves
//! CZSC's existing, prefix-stable golden behavior.

use crate::objects::bi::BI;
use crate::objects::direction::Direction;
#[cfg(test)]
use crate::objects::segment::{
    ConfirmedSegmentTurn, FeatureElement, SegmentConfirmation, SegmentConfirmationKind,
};
use crate::objects::segment::{SegmentAnalysis, SegmentEndpoint, SegmentEndpointMark};
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum SegmentError {
    #[error("线段端点非法：{0}")]
    InvalidEndpoints(String),
    #[error("线段输入笔非法：{0}")]
    InvalidBis(String),
}

pub(crate) fn validate_endpoints(points: &[SegmentEndpoint]) -> Result<(), SegmentError> {
    if points.iter().any(|point| !point.value.is_finite()) {
        return Err(SegmentError::InvalidEndpoints(
            "端点价格必须为有限数".to_string(),
        ));
    }
    if points
        .windows(2)
        .any(|pair| pair[0].position >= pair[1].position || pair[0].time >= pair[1].time)
    {
        return Err(SegmentError::InvalidEndpoints(
            "端点必须按位置和时间严格递增".to_string(),
        ));
    }
    if points.windows(2).any(|pair| pair[0].mark == pair[1].mark) {
        return Err(SegmentError::InvalidEndpoints(
            "端点必须顶底交替".to_string(),
        ));
    }
    Ok(())
}

#[cfg(test)]
fn contains(left: &FeatureElement, right: &FeatureElement) -> bool {
    (right.high <= left.high && right.low >= left.low)
        || (right.high >= left.high && right.low <= left.low)
}

#[cfg(test)]
fn push_unique(target: &mut Vec<usize>, values: impl IntoIterator<Item = usize>) {
    for value in values {
        if !target.contains(&value) {
            target.push(value);
        }
    }
}

#[cfg(test)]
pub fn standardize_feature_sequence(
    points: &[SegmentEndpoint],
) -> Result<Vec<FeatureElement>, SegmentError> {
    validate_endpoints(points)?;
    if points.len() < 2 {
        return Ok(Vec::new());
    }
    let rising = points[0].mark == SegmentEndpointMark::Bottom;
    let mut raw = Vec::new();
    for index in (1..points.len().saturating_sub(1)).step_by(2) {
        let left = &points[index];
        let right = &points[index + 1];
        raw.push(FeatureElement {
            start_time: left.time,
            end_time: right.time,
            high: left.value.max(right.value),
            low: left.value.min(right.value),
            source_positions: vec![left.position, right.position],
        });
    }

    let mut sequence: Vec<FeatureElement> = Vec::new();
    for item in raw {
        if sequence
            .last()
            .is_none_or(|previous| !contains(previous, &item))
        {
            sequence.push(item);
            continue;
        }
        let previous = sequence.pop().expect("the previous feature element exists");
        let (high, low) = if rising {
            (previous.high.max(item.high), previous.low.max(item.low))
        } else {
            (previous.high.min(item.high), previous.low.min(item.low))
        };
        let mut source_positions = previous.source_positions;
        push_unique(&mut source_positions, item.source_positions);
        sequence.push(FeatureElement {
            start_time: previous.start_time,
            end_time: item.end_time,
            high,
            low,
            source_positions,
        });
    }
    Ok(sequence)
}

#[cfg(test)]
fn endpoint_source_positions(groups: &[&[SegmentEndpoint]]) -> Vec<usize> {
    let mut positions = Vec::new();
    for group in groups {
        push_unique(&mut positions, group.iter().map(|item| item.position));
    }
    positions
}

#[cfg(test)]
pub fn classify_segment_turn(
    before: &[SegmentEndpoint],
    middle: &[SegmentEndpoint],
    after: &[SegmentEndpoint],
) -> Result<Option<SegmentConfirmation>, SegmentError> {
    if before.is_empty() || middle.is_empty() || after.is_empty() {
        return Ok(None);
    }
    validate_endpoints(before)?;
    validate_endpoints(middle)?;
    validate_endpoints(after)?;
    if before.last().map(|item| item.time) != middle.first().map(|item| item.time)
        || middle.last().map(|item| item.time) != after.first().map(|item| item.time)
    {
        return Err(SegmentError::InvalidEndpoints(
            "线段候选的三组笔必须首尾相接".to_string(),
        ));
    }

    let standard_before = standardize_feature_sequence(before)?;
    if standard_before.is_empty() || middle.len() < 4 {
        return Ok(None);
    }
    let before_low = standard_before
        .iter()
        .map(|item| item.low)
        .fold(f64::INFINITY, f64::min);
    let before_high = standard_before
        .iter()
        .map(|item| item.high)
        .fold(f64::NEG_INFINITY, f64::max);
    let starts_from_bottom = middle[0].mark == SegmentEndpointMark::Bottom;
    let has_gap = if starts_from_bottom {
        middle[1].value < before_low
    } else {
        middle[1].value > before_high
    };
    if !has_gap {
        let recovered = if starts_from_bottom {
            middle.last().expect("middle is non-empty").value >= middle[1].value
        } else {
            middle.last().expect("middle is non-empty").value <= middle[1].value
        };
        if !recovered {
            return Ok(None);
        }
        return Ok(Some(SegmentConfirmation {
            confirmation_type: SegmentConfirmationKind::FirstFeatureSequenceBreak,
            confirmation_time: middle.last().expect("middle is non-empty").time,
            source_positions: endpoint_source_positions(&[before, middle]),
            has_gap: false,
        }));
    }

    let mut combined_middle = middle.to_vec();
    combined_middle.extend_from_slice(&after[1..]);
    let standard_middle = standardize_feature_sequence(&combined_middle)?;
    if standard_middle.len() < 3 {
        return Ok(None);
    }
    let mut matched: Option<&FeatureElement> = None;
    for window in standard_middle.windows(3) {
        let left = &window[0];
        let center = &window[1];
        let right = &window[2];
        if starts_from_bottom && left.high < center.high && center.high > right.high {
            if left.low.min(center.low).min(right.low) < middle[0].value {
                return Ok(None);
            }
            matched.get_or_insert(right);
        } else if !starts_from_bottom && left.low > center.low && center.low < right.low {
            if left.high.max(center.high).max(right.high) > middle[0].value {
                return Ok(None);
            }
            matched.get_or_insert(right);
        }
    }
    let Some(matched) = matched else {
        return Ok(None);
    };
    let mut source_positions = endpoint_source_positions(&[before]);
    for item in &standard_middle {
        push_unique(&mut source_positions, item.source_positions.iter().copied());
    }
    Ok(Some(SegmentConfirmation {
        confirmation_type: SegmentConfirmationKind::SecondFeatureSequenceBreak,
        confirmation_time: matched.end_time,
        source_positions,
        has_gap: true,
    }))
}

pub fn strict_overlap(points: &[SegmentEndpoint]) -> Option<(f64, f64)> {
    if points.len() < 4 {
        return None;
    }
    let mut low = f64::NEG_INFINITY;
    let mut high = f64::INFINITY;
    for index in 0..3 {
        low = low.max(points[index].value.min(points[index + 1].value));
        high = high.min(points[index].value.max(points[index + 1].value));
    }
    (low < high).then_some((low, high))
}

#[cfg(test)]
pub fn derive_confirmed_turns(
    points: &[SegmentEndpoint],
) -> Result<Vec<ConfirmedSegmentTurn>, SegmentError> {
    validate_endpoints(points)?;
    let analysis = super::segments_chan::derive_chan_segments(points);
    let Some(first) = analysis.finished.first() else {
        return Ok(Vec::new());
    };
    let mut turns = vec![ConfirmedSegmentTurn {
        endpoint: first.start.clone(),
        confirmation: None,
    }];
    turns.extend(
        analysis
            .finished
            .into_iter()
            .map(|segment| ConfirmedSegmentTurn {
                endpoint: segment.end,
                confirmation: segment.confirmation,
            }),
    );
    Ok(turns)
}

pub fn derive_line_segments_from_endpoints(
    points: &[SegmentEndpoint],
) -> Result<SegmentAnalysis, SegmentError> {
    validate_endpoints(points)?;
    Ok(super::segments_chan::derive_chan_segments(points))
}

pub fn endpoints_from_bis(bis: &[BI]) -> Result<Vec<SegmentEndpoint>, SegmentError> {
    if bis.is_empty() {
        return Ok(Vec::new());
    }
    if bis
        .windows(2)
        .any(|pair| pair[0].direction == pair[1].direction)
    {
        return Err(SegmentError::InvalidBis("笔方向必须交替".to_string()));
    }
    let first = &bis[0];
    let first_up = first.direction == Direction::Up;
    let mut points = vec![SegmentEndpoint {
        position: 0,
        time: first.start_dt(),
        value: if first_up {
            first.get_low()
        } else {
            first.get_high()
        },
        mark: if first_up {
            SegmentEndpointMark::Bottom
        } else {
            SegmentEndpointMark::Top
        },
    }];
    points.extend(bis.iter().enumerate().map(|(index, bi)| {
        let upward = bi.direction == Direction::Up;
        SegmentEndpoint {
            position: index + 1,
            time: bi.end_dt(),
            value: if upward { bi.get_high() } else { bi.get_low() },
            mark: if upward {
                SegmentEndpointMark::Top
            } else {
                SegmentEndpointMark::Bottom
            },
        }
    }));
    validate_endpoints(&points)?;
    Ok(points)
}

pub fn derive_line_segments(bis: &[BI]) -> Result<SegmentAnalysis, SegmentError> {
    let mut result = derive_line_segments_from_endpoints(&endpoints_from_bis(bis)?)?;
    for segment in &mut result.finished {
        if let Some(confirmation) = &mut segment.confirmation {
            confirmation.confirmation_time = confirmation
                .source_positions
                .iter()
                .filter_map(|position| position.checked_sub(1).and_then(|i| bis.get(i)))
                .map(super::structure::pen_confirmation_time)
                .max()
                .unwrap_or(confirmation.confirmation_time);
        }
    }
    Ok(result)
}
