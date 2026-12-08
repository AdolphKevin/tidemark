// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

use super::{
    bar::{NewBar, Symbol},
    direction::Direction,
    fx::FX,
};
use chrono::{DateTime, Utc};
use derive_builder::Builder;
/// 笔
#[derive(Debug, Clone, Builder, serde::Serialize, serde::Deserialize)]
#[builder(setter(into))]
pub struct BI {
    pub symbol: Symbol,
    /// 笔开始的分型
    pub fx_a: FX,
    /// 笔结束的分型
    pub fx_b: FX,
    /// 笔内部的分型列表
    pub fxs: Vec<FX>,
    pub direction: Direction,
    pub bars: Vec<NewBar>,
    /// First closed raw bar that formed a valid opposite pen and fixed this pen.
    /// None for an extendable tail or caller-supplied, already completed pens.
    #[serde(default)]
    #[builder(default)]
    pub confirmed_at: Option<DateTime<Utc>>,
    /// 强转笔（用户 2026-11-07）：反向运动越过前一笔起点，去包含后只有 4 根 K 线也成笔。
    #[serde(default)]
    #[builder(default)]
    pub strong_reversal: bool,
}

impl PartialEq for BI {
    fn eq(&self, other: &Self) -> bool {
        self.symbol == other.symbol
            && self.fx_a == other.fx_a
            && self.fx_b == other.fx_b
            && self.fxs == other.fxs
            && self.direction == other.direction
            && self.bars == other.bars
    }
}

impl BI {
    pub fn start_dt(&self) -> DateTime<Utc> {
        self.fx_a.dt
    }

    pub fn end_dt(&self) -> DateTime<Utc> {
        self.fx_b.dt
    }

    pub fn get_high(&self) -> f64 {
        self.fx_a.high.max(self.fx_b.high)
    }

    pub fn get_low(&self) -> f64 {
        self.fx_a.low.min(self.fx_b.low)
    }

    /// 笔的无包含关系K线数量
    pub fn get_length(&self) -> usize {
        self.bars.len()
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::objects::fx::tests::create_d_fx;
    use std::sync::Arc;

    /// 创建一个测试用的笔
    pub fn create_bi() -> BI {
        let fx_a = create_d_fx();
        let fx_b = create_d_fx();

        BIBuilder::default()
            .symbol(Arc::from("TEST".to_string()))
            .fx_a(fx_a.clone())
            .fx_b(fx_b.clone())
            .fxs(vec![fx_a.clone(), fx_b])
            .direction(Direction::Up)
            .bars(fx_a.elements)
            .build()
            .unwrap()
    }

    #[test]
    fn test_new_bi() {
        create_bi();
    }
}
