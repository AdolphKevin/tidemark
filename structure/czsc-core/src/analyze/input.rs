use thiserror::Error;

use super::{
    CZSC,
    structure::{HigherLevelPen, StructureError, derive_structure_analysis},
};
use crate::objects::{bar::RawBar, structure::StructureAnalysis};

#[derive(Debug, Error)]
pub enum AnalyzeError {
    #[error("行情不能为空")]
    Empty,
    #[error("第 {row} 根 K 线的时间必须晚于上一根")]
    TimeOrder { row: usize },
    #[error("第 {row} 根 K 线必须与首根属于同一个非空标的")]
    Symbol { row: usize },
    #[error("第 {row} 根 K 线的周期必须与首根一致")]
    Frequency { row: usize },
    #[error("第 {row} 根 K 线的开高低收必须是有限正数，且开盘和收盘须在最低和最高价之间")]
    Price { row: usize },
    #[error("第 {row} 根 K 线的成交量和成交额必须是有限非负数")]
    VolumeOrAmount { row: usize },
    #[error(transparent)]
    Structure(#[from] StructureError),
}

/// Compute the product's strict structure with a fixed minimum pen length of 5.
/// Supply closed bars in chronological order for one instrument and frequency.
/// As in chan-product, the UTC timestamp fields carry exchange-local clock time.
/// One or two valid bars yield an empty structure.
pub fn analyze_bars(bars: Vec<RawBar>) -> Result<StructureAnalysis, AnalyzeError> {
    analyze_bars_with_higher_pens(bars, &[])
}

/// 同 [`analyze_bars`]，另给出大一级别的笔：本级别线段、线段之后的一笔同时是大一级别的一笔时看成线段。
pub fn analyze_bars_with_higher_pens(
    mut bars: Vec<RawBar>,
    higher: &[HigherLevelPen],
) -> Result<StructureAnalysis, AnalyzeError> {
    let first = bars.first().ok_or(AnalyzeError::Empty)?;
    let symbol = first.symbol.trim();
    let freq = first.freq;
    for (index, bar) in bars.iter().enumerate() {
        let row = index + 1;
        if index > 0 && bars[index - 1].dt >= bar.dt {
            return Err(AnalyzeError::TimeOrder { row });
        }
        if symbol.is_empty() || bar.symbol.trim() != symbol {
            return Err(AnalyzeError::Symbol { row });
        }
        if bar.freq != freq {
            return Err(AnalyzeError::Frequency { row });
        }
        if [bar.open, bar.close, bar.high, bar.low]
            .iter()
            .any(|price| !price.is_finite() || *price <= 0.0)
            || !(bar.low..=bar.high).contains(&bar.open)
            || !(bar.low..=bar.high).contains(&bar.close)
        {
            return Err(AnalyzeError::Price { row });
        }
        if [bar.vol, bar.amount]
            .iter()
            .any(|value| !value.is_finite() || *value < 0.0)
        {
            return Err(AnalyzeError::VolumeOrAmount { row });
        }
    }

    if bars.len() < 3 {
        return Ok(derive_structure_analysis(&[])?);
    }

    let symbol = if symbol.len() == first.symbol.len() {
        first.symbol.clone()
    } else {
        symbol.into()
    };
    for bar in &mut bars {
        bar.symbol = symbol.clone();
    }

    Ok(CZSC::new(bars).get_structure_analysis(higher)?)
}
