// Modified for Tidemark. See THIRD_PARTY_NOTICES.md.

use super::freq::Freq;
use chrono::{DateTime, Utc};
use derive_builder::Builder;
use std::sync::Arc;

// 数据不会被修改，只需要共享一个只读视图
pub type Symbol = Arc<str>;

/// 原始K线元素
#[derive(Debug, Clone, Builder, serde::Serialize, serde::Deserialize)]
#[builder(setter(into), pattern = "owned")]
pub struct RawBar {
    pub symbol: Symbol,
    pub dt: DateTime<Utc>,
    #[builder(default = "Freq::Tick")]
    pub freq: Freq,
    /// id 必须是升序
    pub id: i32,
    pub open: f64,
    pub close: f64,
    pub high: f64,
    pub low: f64,
    pub vol: f64,
    pub amount: f64,
}

impl PartialEq for RawBar {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id
            && self.symbol == other.symbol
            && self.dt == other.dt
            && self.freq == other.freq
            && self.open == other.open
            && self.close == other.close
            && self.high == other.high
            && self.low == other.low
            && self.vol == other.vol
            && self.amount == other.amount
    }
}

/// 去除包含关系后的K线元素
#[derive(Debug, Clone, Builder, serde::Serialize, serde::Deserialize)]
#[builder(setter(into), pattern = "owned")]
pub struct NewBar {
    pub symbol: Symbol,
    pub dt: DateTime<Utc>,
    #[builder(default = "Freq::Tick")]
    pub freq: Freq,
    /// id 必须是升序
    pub id: i32,
    pub open: f64,
    pub close: f64,
    pub high: f64,
    pub low: f64,
    pub vol: f64,
    pub amount: f64,
    /// 存入具有包含关系的原始K线
    #[builder(default = "Vec::new()")]
    pub elements: Vec<RawBar>,
}

impl AsRef<NewBar> for NewBar {
    fn as_ref(&self) -> &NewBar {
        self
    }
}

impl PartialEq for NewBar {
    fn eq(&self, other: &Self) -> bool {
        self.id == other.id
            && self.symbol == other.symbol
            && self.dt == other.dt
            && self.freq == other.freq
            && self.open == other.open
            && self.close == other.close
            && self.high == other.high
            && self.low == other.low
            && self.vol == other.vol
            && self.amount == other.amount
            && self.elements == other.elements
    }
}

impl NewBar {
    /// 创建新K线的辅助函数
    ///
    /// 出现error的可能性比较小
    pub fn new_from_raw(bar: &RawBar) -> Self {
        NewBarBuilder::default()
            .symbol(bar.symbol.clone())
            .id(bar.id)
            .freq(bar.freq)
            .dt(bar.dt)
            .open(bar.open)
            .close(bar.close)
            .high(bar.high)
            .low(bar.low)
            .vol(bar.vol)
            .amount(bar.amount)
            .elements(vec![bar.clone()])
            .build()
            .unwrap()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEST: &str = "test";

    #[test]
    fn test_raw_bar_new() {
        let bar = RawBarBuilder::default()
            .symbol(Arc::from(TEST))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .id(0)
            .open(0)
            .close(0)
            .high(0)
            .low(0)
            .vol(0)
            .amount(0)
            .build()
            .unwrap();
        assert_eq!(bar.freq, Freq::Tick);
    }

    #[test]
    fn test_new_bar() {
        let bar = NewBarBuilder::default()
            .symbol(Arc::from(TEST))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .id(0)
            .open(0)
            .close(0)
            .high(0)
            .low(0)
            .vol(0)
            .amount(0)
            .build()
            .unwrap();
        assert_eq!(bar.freq, Freq::Tick);
    }

    #[test]
    fn test_new_bar_with_elements() {
        let mut new_bar = NewBarBuilder::default()
            .symbol(Arc::from(TEST))
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .id(0)
            .open(0)
            .close(0)
            .high(0)
            .low(0)
            .vol(0)
            .amount(0)
            .build()
            .unwrap();

        let raw_bar1 = RawBarBuilder::default()
            .symbol(Arc::from(TEST))
            .id(1)
            .dt(DateTime::from_timestamp(0, 0).unwrap())
            .freq(Freq::Tick)
            .open(10)
            .close(12)
            .high(15)
            .low(8)
            .vol(100)
            .amount(1000)
            .build()
            .unwrap();

        new_bar.elements.push(raw_bar1.clone());
        assert_eq!(new_bar.elements.len(), 1);
        assert_eq!(new_bar.elements[0].id, 1);
    }
}
