// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

use super::{
    bar::{NewBar, Symbol},
    mark::Mark,
};
use chrono::{DateTime, Utc};
use derive_builder::Builder;

const POWER_STRONG: &str = "强";
const POWER_MEDIUM: &str = "中";
const POWER_WEAK: &str = "弱";

/// 分型
#[derive(Debug, Clone, Builder, serde::Serialize, serde::Deserialize)]
#[builder(setter(into))]
pub struct FX {
    pub symbol: Symbol,
    pub dt: DateTime<Utc>,
    pub mark: Mark,
    pub high: f64,
    pub low: f64,
    pub fx: f64,
    #[builder(default = "Vec::new()")]
    pub elements: Vec<NewBar>,
}

impl FX {
    fn _power_str(&self) -> &str {
        assert_eq!(self.elements.len(), 3);

        let k1 = &self.elements[0];
        let k2 = &self.elements[1];
        let k3 = &self.elements[2];

        match self.mark {
            Mark::D => {
                if k3.close > k1.high {
                    POWER_STRONG
                } else if k3.close > k2.high {
                    POWER_MEDIUM
                } else {
                    POWER_WEAK
                }
            }
            Mark::G => {
                if k3.close < k1.low {
                    POWER_STRONG
                } else if k3.close < k2.low {
                    POWER_MEDIUM
                } else {
                    POWER_WEAK
                }
            }
        }
    }
}

impl FX {
    /// 判断分型强度
    pub fn power_str(&self) -> &str {
        self._power_str()
    }
}

impl PartialEq for FX {
    fn eq(&self, other: &Self) -> bool {
        self.symbol == other.symbol
            && self.dt == other.dt
            && self.mark == other.mark
            && self.high == other.high
            && self.low == other.low
            && self.fx == other.fx
            && self.elements == other.elements
    }
}

#[cfg(test)]
pub mod tests {
    use std::sync::Arc;

    use crate::objects::bar::NewBarBuilder;

    use super::*;

    #[test]
    fn test_fx_new() {
        let fx1 = FXBuilder::default()
            .symbol(Arc::from("TEST".to_string()))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .mark(Mark::D)
            .high(0)
            .low(0)
            .fx(0)
            .build()
            .unwrap();
        assert_eq!(fx1.high, 0.0);
    }

    /// 创建一个测试用的底分型
    pub fn create_d_fx() -> FX {
        // 创建测试用的K线数据
        let k1 = NewBarBuilder::default()
            .symbol(Arc::from("TEST".to_string()))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .id(1)
            .open(8.5)
            .high(9.0)
            .low(8.0)
            .close(8.2)
            .vol(90.0)
            .amount(900.0)
            .build()
            .unwrap();

        let k2 = NewBarBuilder::default()
            .symbol(Arc::from("TEST".to_string()))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .id(2)
            .open(8)
            .high(8.5)
            .low(7.5)
            .close(8.0)
            .vol(100.0)
            .amount(1000.0)
            .build()
            .unwrap();

        let k3 = NewBarBuilder::default()
            .symbol(Arc::from("TEST".to_string()))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .id(3)
            .open(8.5)
            .high(9.0)
            .low(8.0)
            .close(8.8)
            .vol(110.0)
            .amount(1100.0)
            .build()
            .unwrap();

        FXBuilder::default()
            .symbol(k1.symbol.clone())
            .dt(k2.dt)
            .mark(Mark::D)
            .high(k2.high)
            .low(k2.low)
            .fx(k2.low)
            .elements(vec![k1.clone(), k2.clone(), k3.clone()])
            .build()
            .unwrap()
    }

    #[test]
    fn test_power_str() {
        let fx_d = create_d_fx();
        assert_eq!(fx_d.power_str(), POWER_MEDIUM);
    }
}
