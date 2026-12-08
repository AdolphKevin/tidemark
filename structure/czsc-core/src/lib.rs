//! In-memory structure analysis for one instrument and one bar frequency.

pub mod analyze;
pub mod objects;

pub use analyze::input::{AnalyzeError, analyze_bars};
pub use objects::structure::StructureAnalysis;
