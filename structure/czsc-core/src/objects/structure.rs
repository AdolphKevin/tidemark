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
    /// 出中枢笔。直接越过中枢时与成立笔相同，靠三类点成立时取离开笔。
    #[serde(default)]
    pub exit_component: Option<usize>,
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
    /// 分解链上的状态。是否仍有维持作用另见 `PenZone::maintenance`。
    pub state: PenZoneLifecycleState,
    pub termination_type: Option<ThirdPointKind>,
    pub departure_component: Option<usize>,
    pub retest_component: Option<usize>,
    pub confirmation_time: Option<DateTime<Utc>>,
    pub third_point_attempts: Vec<PenZoneThirdPointAttempt>,
    pub phase_transition: Option<PenZonePhaseTransition>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PenZoneMaintenanceExit {
    /// 出了第一个三类点（笔级或本级）就离开了旧中枢，之后回到核心也不恢复（用户 2026-12-10）。
    ThirdPoint,
    /// 新中枢成立时它已经不在连续重叠里，或整段走势已经转向，维持不再看它（用户 2026-12-11）。
    NewZone,
}

/// 2 级中枢由线段确认的三类点（用户 2026-12-09，课程 09.4、16.1）。
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZoneLevelPoint {
    pub kind: ThirdPointKind,
    /// 回试线段终点，也是本级三类点生效的位置。
    pub time: DateTime<Utc>,
    pub price: f64,
    /// 离开与回试线段在 `SegmentAnalysis::finished` 中的位置。
    pub departure_segment: usize,
    pub retest_segment: usize,
}

/// 旧中枢在较小的新中枢成立后仍有效（用户 2026-12-09，课程 09.4、09.5、10.2）。
/// 起止采用触发笔的结束时间，延伸和三类点独立于分解链记录。
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct PenZoneMaintenance {
    pub from: DateTime<Utc>,
    pub to: Option<DateTime<Utc>>,
    #[serde(default)]
    pub reason: Option<PenZoneMaintenanceExit>,
    /// 最后一次相交的笔结束时间；保留后还没有相交时用进入保留的时间。
    pub end: DateTime<Utc>,
    pub extension_components: Vec<usize>,
    /// 保留期间的笔级三类点；回试笔确认的第一个就在它的终点退出，末笔上的只是候选。
    pub third_point_attempts: Vec<PenZoneThirdPointAttempt>,
    /// 结束维持的那一笔同时给出的本级三类点；只有笔级三类点时为空。
    #[serde(default)]
    pub level_point: Option<PenZoneLevelPoint>,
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
    /// 成立时出中枢笔之前的构件远端。向上取最低价，向下取最高价，之后的延伸不改它。
    #[serde(default)]
    pub formation_far_end: Option<f64>,
    /// 还是末中枢时，出中枢后第一根反向打穿构件远端的笔的下标（课程 30.3）。
    #[serde(default)]
    pub break_component: Option<usize>,
    /// 线段使中枢升级的那一笔的结束时间（用户 2026-12-09，课程 08.2、08.6）。
    #[serde(default)]
    pub level_up: Option<DateTime<Utc>>,
    /// 还是最新中枢时出现的本级三类点。回到核心后，历史记录仍保留。
    #[serde(default)]
    pub latest_level_points: Vec<PenZoneLevelPoint>,
    #[serde(default)]
    pub maintenance: Option<PenZoneMaintenance>,
}

impl PenZone {
    /// 同一标的、同一周期内，以首组三笔的起点标识中枢，供走势引用。
    pub fn id(&self) -> i64 {
        self.start_time.timestamp()
    }

    /// 1 为笔中枢，2 为线段穿过核心后升级的中枢。
    pub fn level(&self) -> u8 {
        if self.level_up.is_some() { 2 } else { 1 }
    }

    pub fn level_points(&self) -> impl Iterator<Item = &PenZoneLevelPoint> {
        self.latest_level_points.iter().chain(
            self.maintenance
                .iter()
                .filter_map(|item| item.level_point.as_ref()),
        )
    }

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WalkKind {
    Trend,
    Consolidation,
    NoZone,
    Segment,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct WalkPoint {
    pub time: DateTime<Utc>,
    pub price: f64,
}

/// 分解链上的一段走势（用户 2026-12-09，课程 07、09.1）。
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Walk {
    pub kind: WalkKind,
    pub direction: Direction,
    /// 趋势或盘整所含的中枢；无新中枢段及其切出的线段引用上一段的最后一个中枢。
    pub zone_ids: Vec<i64>,
    pub from: WalkPoint,
    pub to: WalkPoint,
    pub completed: bool,
    pub forming: bool,
    /// 这段线段由一笔按幅度相近的规则看成。
    #[serde(default)]
    pub pen_as_segment: bool,
}

/// The one canonical result returned for a completed-pen sequence.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct StructureAnalysis {
    pub algorithm_version: String,
    pub bis: Vec<BI>,
    /// Prefix fixed by real reverse pens, before projecting the latest endpoint.
    #[serde(skip)]
    pub confirmed_pen_count: usize,
    #[serde(default)]
    pub fractals: Vec<super::fx::FX>,
    pub segments: SegmentAnalysis,
    pub zones: Vec<PenZone>,
    /// 三笔核心已定、还没有同向出中枢笔的候选（生命周期为 forming），按最新的笔展示。
    #[serde(default)]
    pub forming_zones: Vec<PenZone>,
    #[serde(default)]
    pub walks: Vec<Walk>,
    #[serde(default)]
    pub expected_structure: ExpectedStructure,
}
