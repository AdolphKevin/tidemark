//! In-memory structure analysis for one instrument and one bar frequency.

pub mod analyze;
pub mod objects;

pub use analyze::input::{AnalyzeError, analyze_bars, analyze_bars_with_higher_pens};
pub use analyze::structure::HigherLevelPen;
pub use objects::structure::StructureAnalysis;
