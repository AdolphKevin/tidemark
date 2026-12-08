// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

//! Line-segment value objects produced by the CZSC feature-sequence analyzer.
//!
//! Each endpoint carries the evidence that fixed it.

use chrono::{DateTime, Utc};

/// Alternating top / bottom marker used by pen endpoints.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum SegmentEndpointMark {
    Bottom,
    Top,
}

impl SegmentEndpointMark {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Bottom => "d",
            Self::Top => "g",
        }
    }
}

/// One immutable endpoint in the completed-pen sequence.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct SegmentEndpoint {
    pub position: usize,
    pub time: DateTime<Utc>,
    pub value: f64,
    pub mark: SegmentEndpointMark,
}

#[cfg(test)]
impl SegmentEndpoint {
    pub fn from_parts(
        position: usize,
        time: DateTime<Utc>,
        value: f64,
        mark: SegmentEndpointMark,
    ) -> Result<Self, String> {
        if !value.is_finite() {
            return Err("segment endpoint value must be finite".to_string());
        }
        Ok(Self {
            position,
            time,
            value,
            mark,
        })
    }
}

/// One standardized feature-sequence element.
#[cfg(test)]
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct FeatureElement {
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
    pub high: f64,
    pub low: f64,
    pub source_positions: Vec<usize>,
}

/// Exact evidence used to freeze a segment endpoint.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum SegmentConfirmationKind {
    FirstFeatureSequenceBreak,
    SecondFeatureSequenceBreak,
    OppositeThreePenSegment,
}

impl SegmentConfirmationKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::FirstFeatureSequenceBreak => "first_feature_sequence_break",
            Self::SecondFeatureSequenceBreak => "second_feature_sequence_break",
            Self::OppositeThreePenSegment => "opposite_three_pen_segment",
        }
    }
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct SegmentConfirmation {
    pub confirmation_type: SegmentConfirmationKind,
    pub confirmation_time: DateTime<Utc>,
    pub source_positions: Vec<usize>,
    pub has_gap: bool,
}

/// A frozen candidate endpoint plus its confirmation evidence.
#[cfg(test)]
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ConfirmedSegmentTurn {
    pub endpoint: SegmentEndpoint,
    pub confirmation: Option<SegmentConfirmation>,
}

/// One completed or final running line segment.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct LineSegment {
    pub start: SegmentEndpoint,
    pub end: SegmentEndpoint,
    pub component_start: usize,
    pub component_end: usize,
    pub first_three_overlap: (f64, f64),
    pub confirmation: Option<SegmentConfirmation>,
    pub completed: bool,
}

impl LineSegment {
    pub fn direction_text(&self) -> &'static str {
        if self.end.value > self.start.value {
            "向上"
        } else {
            "向下"
        }
    }

    pub fn component_labels(&self) -> Vec<String> {
        (self.component_start..=self.component_end)
            .map(|index| format!("B{index}"))
            .collect()
    }
}

/// Complete output of one line-segment derivation.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct SegmentAnalysis {
    pub finished: Vec<LineSegment>,
    pub running: Option<LineSegment>,
}
