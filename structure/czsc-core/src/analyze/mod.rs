// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

use crate::objects::{bar::RawBar, bi::BI, fx::FX, structure::StructureAnalysis};
use structure::{StructureError, derive_structure_analysis};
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
        let mut bi_list = strict_state.bis(MIN_BI_LEN);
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

    /// Select the immutable, completed-pen prefix used by unified analysis.
    fn structure_bis(&self) -> Vec<BI> {
        self.bi_list
            .iter()
            .take_while(|bi| bi.confirmed_at.is_some())
            .cloned()
            .collect()
    }

    fn get_structure_analysis(&self) -> Result<StructureAnalysis, StructureError> {
        let mut result = derive_structure_analysis(&self.structure_bis())?;
        let state = &self.strict_state;
        let merged = &state.merged;
        let fractals: Vec<FX> = state.indexed.iter().map(|(fx, _)| fx.clone()).collect();
        let pens = utils::expected_pens(&self.bars_raw, merged, &fractals, &result.bis, MIN_BI_LEN);
        result.fractals = fractals;
        if let Some(last) = self.bars_raw.last() {
            result.expected_structure =
                structure::derive_expected_structure(&result.bis, pens, last.dt);
        }
        Ok(result)
    }
}
