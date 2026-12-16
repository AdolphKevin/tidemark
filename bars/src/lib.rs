mod adjustment;
mod daily;
mod minute;
mod three_day_low;

pub use adjustment::{Rights, adjustment_steps, forward_adjust};
pub use daily::{DailyLink, daily_connects};
pub use minute::{MinuteInput, minute_tail};
pub use three_day_low::{ThreeDayLowInput, three_day_low};

use chrono::{NaiveDate, NaiveDateTime};
use serde::{Deserialize, Serialize};

pub const MINUTE_FORMAT: &str = "%Y-%m-%d %H:%M";
const DAY_FORMAT: &str = "%Y-%m-%d";

#[derive(Copy, Clone, Eq, PartialEq, Ord, PartialOrd, Deserialize)]
pub enum Period {
    #[serde(rename = "1d")]
    Daily,
    #[serde(rename = "30m")]
    ThirtyMinutes,
    #[serde(rename = "15m")]
    FifteenMinutes,
    #[serde(rename = "5m")]
    FiveMinutes,
}

impl Period {
    pub const ALL: [Self; 4] = [
        Self::Daily,
        Self::ThirtyMinutes,
        Self::FifteenMinutes,
        Self::FiveMinutes,
    ];

    pub fn key(self) -> &'static str {
        match self {
            Self::Daily => "1d",
            Self::ThirtyMinutes => "30m",
            Self::FifteenMinutes => "15m",
            Self::FiveMinutes => "5m",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Daily => "日线",
            Self::ThirtyMinutes => "30分",
            Self::FifteenMinutes => "15分",
            Self::FiveMinutes => "5分",
        }
    }

    pub fn format(self, timestamp: NaiveDateTime) -> String {
        let format = if self == Self::Daily {
            DAY_FORMAT
        } else {
            MINUTE_FORMAT
        };
        timestamp.format(format).to_string()
    }

    fn parse(self, time: &str) -> Option<NaiveDateTime> {
        let timestamp = if self == Self::Daily {
            NaiveDate::parse_from_str(time, DAY_FORMAT)
                .ok()?
                .and_hms_opt(15, 0, 0)?
        } else {
            NaiveDateTime::parse_from_str(time, MINUTE_FORMAT).ok()?
        };
        (self.format(timestamp) == time).then_some(timestamp)
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Row(pub String, pub f64, pub f64, pub f64, pub f64, pub f64);

pub struct Bar {
    pub end: NaiveDateTime,
    pub row: Row,
}

pub fn closed_bars(
    rows: Vec<Row>,
    period: Period,
    cutoff: NaiveDateTime,
) -> Result<Vec<Bar>, String> {
    let mut bars = Vec::with_capacity(rows.len());
    let mut previous = None;
    for (index, row) in rows.into_iter().enumerate() {
        let end = period
            .parse(&row.0)
            .ok_or_else(|| format!("第 {} 根 K 线的时间格式无效", index + 1))?;
        if previous.is_some_and(|time| end <= time) {
            return Err(format!("第 {} 根 K 线的时间必须晚于上一根", index + 1));
        }
        previous = Some(end);
        if end > cutoff {
            continue;
        }
        let Row(_, open, high, low, close, volume) = row;
        if [open, high, low, close]
            .iter()
            .any(|price| !price.is_finite() || *price <= 0.0)
            || !(low..=high).contains(&open)
            || !(low..=high).contains(&close)
        {
            return Err(format!("{} 的 K 线开高低收价格无效", row.0));
        }
        if !volume.is_finite() || volume < 0.0 {
            return Err(format!("{} 的 K 线成交量无效", row.0));
        }
        bars.push(Bar { end, row });
    }
    Ok(bars)
}

/// Bound TDX archive highs and lows by all four reported prices.
/// Invalid prices remain subject to the common K-line validation.
pub fn normalize_tdx_history(rows: &mut [Row]) {
    for Row(_, open, high, low, close, _) in rows {
        if [*open, *high, *low, *close]
            .into_iter()
            .all(|price| price.is_finite() && price > 0.0)
        {
            let reported_high = *high;
            *high = high.max(*low).max(*open).max(*close);
            *low = low.min(reported_high).min(*open).min(*close);
        }
    }
}

pub fn parse_cutoff(value: &str) -> Result<NaiveDateTime, String> {
    Period::FiveMinutes
        .parse(value)
        .ok_or_else(|| "北京时间格式无效".to_owned())
}

pub fn round_to(value: f64, scale: f64) -> f64 {
    (value * scale).round_ties_even() / scale
}
