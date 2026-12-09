// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

use crate::objects::{bar::RawBar, bi::BI, fx::FX, structure::StructureAnalysis};
use structure::{HigherLevelPen, StructureError, derive_structure_analysis_with};
use utils::StrictState;

pub(crate) mod input;
pub mod segments;
mod segments_chan;
pub mod structure;
mod utils;

#[cfg(test)]
mod compatibility;
#[cfg(test)]
#[path = "../../tests/core/mod.rs"]
mod tests;

const MIN_BI_LEN: usize = 5;

struct CZSC {
    bars_raw: Vec<RawBar>,
    bi_list: Vec<BI>,
    strict_state: StrictState,
}

impl CZSC {
    fn new(bars_raw: Vec<RawBar>) -> Self {
        let max_bi_num = bars_raw.len().max(100);
        let mut strict_state = StrictState::default();
        strict_state.advance(&bars_raw, MIN_BI_LEN);
        let now = bars_raw.last().map(|bar| bar.dt).unwrap_or_default();
        let mut bi_list = strict_state.latest_bis(MIN_BI_LEN, now);
        if bi_list.len() > max_bi_num {
            let start_idx = bi_list.len() - max_bi_num;
            bi_list.drain(0..start_idx);
        }
        Self {
            bars_raw,
            bi_list,
            strict_state,
        }
    }

    /// The completed-pen prefix of the confirmed fractals: every pen already
    /// followed by a reverse pen.
    fn confirmed_bis(&self) -> Vec<BI> {
        self.strict_state
            .bis(MIN_BI_LEN)
            .into_iter()
            .take_while(|bi| bi.confirmed_at.is_some())
            .collect()
    }

    /// 结构按最新的笔计算：末笔还没有反向笔确认、终点还在延伸也算在内，之后的 K 线推翻时随重算重画
    /// （用户 2026-12-08）。预期结构仍从已确认的笔接着推。
    fn get_structure_analysis(
        &self,
        higher: &[HigherLevelPen],
    ) -> Result<StructureAnalysis, StructureError> {
        let mut result = derive_structure_analysis_with(&self.bi_list, higher)?;
        let confirmed = self.confirmed_bis();
        result.confirmed_pen_count = result
            .bis
            .iter()
            .zip(&confirmed)
            .take_while(|(latest, fixed)| {
                latest.start_dt() == fixed.start_dt()
                    && latest.end_dt() == fixed.end_dt()
                    && latest.fx_a.fx == fixed.fx_a.fx
                    && latest.fx_b.fx == fixed.fx_b.fx
                    && latest.confirmed_at == fixed.confirmed_at
            })
            .count();
        let state = &self.strict_state;
        let merged = &state.merged;
        let fractals: Vec<FX> = state.indexed.iter().map(|(fx, _)| fx.clone()).collect();
        let pens = utils::expected_pens(&self.bars_raw, merged, &fractals, &confirmed, MIN_BI_LEN);
        result.fractals = fractals;
        if let Some(last) = self.bars_raw.last() {
            result.expected_structure =
                structure::derive_expected_structure(&confirmed, pens, last.dt);
        }
        Ok(result)
    }
}
