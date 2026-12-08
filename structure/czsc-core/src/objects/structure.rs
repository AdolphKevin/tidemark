// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

//! Unified immutable output for pen, line-segment, and pen-zone analysis.

use super::{bi::BI, direction::Direction, segment::SegmentAnalysis};
use chrono::{DateTime, Utc};

pub const STRUCTURE_ALGORITHM_VERSION: &str = "czsc-structure/4.5.0";

// RawBar's UTC container carries local exchange clock time. Serialize display
// times without a timezone, just as the existing product structure does.
fn display_time<S: serde::Serializer>(
    dt: &DateTime<Utc>,
    serializer: S,
) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(&dt.format("%Y-%m-%d %H:%M:%S%.f").to_string())
}

fn read_display_time<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<DateTime<Utc>, D::Error> {
    let text = <String as serde::Deserialize>::deserialize(deserializer)?;
    chrono::NaiveDateTime::parse_from_str(&text, "%Y-%m-%d %H:%M:%S%.f")
        .map(|dt| dt.and_utc())
        .map_err(serde::de::Error::custom)
}

fn display_direction<S: serde::Serializer>(
    direction: &Direction,
    serializer: S,
) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(direction.as_ref())
}

fn read_display_direction<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<Direction, D::Error> {
    let text = <String as serde::Deserialize>::deserialize(deserializer)?;
    match text.as_str() {
        "向上" => Ok(Direction::Up),
        "向下" => Ok(Direction::Down),
        _ => Err(serde::de::Error::custom("预期结构方向必须是向上或向下")),
    }
}

/// Display-only tail movement. None of these pens is fed into formal derivation.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ExpectedPen {
    pub id: String,
    pub index: usize,
    #[serde(
        serialize_with = "display_time",
        deserialize_with = "read_display_time"
    )]
    pub start_time: DateTime<Utc>,
    #[serde(
        serialize_with = "display_time",
        deserialize_with = "read_display_time"
    )]
    pub end_time: DateTime<Utc>,
    pub start_value: f64,
    pub end_value: f64,
    #[serde(
        serialize_with = "display_direction",
        deserialize_with = "read_display_direction"
    )]
    pub direction: Direction,
    /// Both centers included; distance is one less than this count.
    pub merged_bar_count: usize,
    pub min_distance: usize,
    pub length_satisfied: bool,
    pub missing_bars: usize,
    pub extending: bool,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ExpectedComponent {
    pub id: String,
    pub expected: bool,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ExpectedZoneExtension {
    pub components: Vec<ExpectedComponent>,
    pub low: f64,
    pub high: f64,
}

/// A candidate or a hypothetical formation, never a PenZone lifecycle/event.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ExpectedZone {
    pub low: f64,
    pub high: f64,
    #[serde(
        serialize_with = "display_direction",
        deserialize_with = "read_display_direction"
    )]
    pub entry_direction: Direction,
    pub entry_component: ExpectedComponent,
    pub first_three: Vec<ExpectedComponent>,
    pub extensions: Vec<ExpectedZoneExtension>,
    #[serde(
        serialize_with = "display_time",
        deserialize_with = "read_display_time"
    )]
    pub start_time: DateTime<Utc>,
    #[serde(
        serialize_with = "display_time",
        deserialize_with = "read_display_time"
    )]
    pub end_time: DateTime<Utc>,
    pub status: String,
    pub departure_component: Option<ExpectedComponent>,
}

#[derive(Debug, Clone, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ExpectedStructure {
    pub pens: Vec<ExpectedPen>,
    pub zones: Vec<ExpectedZone>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PenZoneDirection {
    Up,
    Down,
}

impl PenZoneDirection {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Up => "上涨",
            Self::Down => "下跌",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PenZoneLifecycleState {
    /// 进入笔和首组三笔已定、核心固定，还没有同向的出中枢笔（用户 2026-12-08：按最新结构展示）。
    Forming,
    Active,
    Terminated,
}

impl PenZoneLifecycleState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Forming => "forming",
            Self::Active => "active",
            Self::Terminated => "terminated",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ThirdPointKind {
    ThirdBuy,
    ThirdSell,
}

impl ThirdPointKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::ThirdBuy => "third_buy",
            Self::ThirdSell => "third_sell",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ThirdPointState {
    Provisional,
    Confirmed,
    Revoked,
}

impl ThirdPointState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Provisional => "provisional",
            Self::Confirmed => "confirmed",
            Self::Revoked => "revoked",
        }
    }
}

/// Evidence that fixed one candidate rail and later made it public.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZoneEvidence {
    pub entry_component: usize,
    pub entry_direction: Direction,
    pub direction: PenZoneDirection,
    pub first_three: [usize; 3],
    pub upper_points: [f64; 2],
    pub lower_points: [f64; 2],
    pub completion_component: usize,
    pub completion_time: DateTime<Utc>,
    pub completion_basis: String,
}

/// One fixed-rail overlap that extended an already formed zone.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZoneExtension {
    pub components: [usize; 3],
    pub low: f64,
    pub high: f64,
    pub confirmation_time: DateTime<Utc>,
    pub reason: String,
}

/// One third-buy or third-sell attempt, including attempts later withdrawn.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZoneThirdPointAttempt {
    pub kind: ThirdPointKind,
    pub state: ThirdPointState,
    pub departure_component: usize,
    pub retest_component: usize,
    pub resolution_component: Option<usize>,
    pub resolution_time: Option<DateTime<Utc>>,
    pub basis: String,
    pub confirmed_segment_index: Option<usize>,
    pub confirmed_segment_start: Option<usize>,
    pub confirmed_segment_end: Option<usize>,
}

/// Why the next zone scan starts at a particular pen and phase.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZonePhaseTransition {
    pub restart_component: usize,
    pub locked_direction: Option<Direction>,
    pub confirmation_limit: Option<usize>,
    pub basis: String,
    pub confirmed_segment_index: Option<usize>,
    pub confirmed_segment_start: Option<usize>,
    pub confirmed_segment_end: Option<usize>,
}

/// Current lifecycle and the complete audit trail of third-point attempts.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZoneLifecycle {
    pub state: PenZoneLifecycleState,
    pub termination_type: Option<ThirdPointKind>,
    pub departure_component: Option<usize>,
    pub retest_component: Option<usize>,
    pub confirmation_time: Option<DateTime<Utc>>,
    pub third_point_attempts: Vec<PenZoneThirdPointAttempt>,
    pub phase_transition: Option<PenZonePhaseTransition>,
}

/// A public pen-built zone with fixed rails and complete lifecycle evidence.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZone {
    pub index: usize,
    pub component_start: usize,
    pub component_end: usize,
    pub start_time: DateTime<Utc>,
    pub end_time: DateTime<Utc>,
    pub low: f64,
    pub high: f64,
    pub extensions: Vec<PenZoneExtension>,
    pub evidence: PenZoneEvidence,
    pub lifecycle: PenZoneLifecycle,
}

impl PenZone {
    pub fn label(&self) -> String {
        format!("Z{}", self.index)
    }

    pub fn direction_text(&self) -> &'static str {
        self.evidence.direction.as_str()
    }

    pub fn component_labels(&self) -> Vec<String> {
        (self.component_start..=self.component_end)
            .map(|index| format!("B{index}"))
            .collect()
    }
}

/// The one canonical result returned for a completed-pen sequence.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct StructureAnalysis {
    pub algorithm_version: String,
    pub bis: Vec<BI>,
    #[serde(default)]
    pub fractals: Vec<super::fx::FX>,
    pub segments: SegmentAnalysis,
    pub zones: Vec<PenZone>,
    /// 三笔核心已定、还没有同向出中枢笔的候选（生命周期为 forming），按最新的笔展示。
    #[serde(default)]
    pub forming_zones: Vec<PenZone>,
    #[serde(default)]
    pub expected_structure: ExpectedStructure,
}
