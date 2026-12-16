use std::collections::BTreeMap;

use chrono::{NaiveDate, NaiveTime};
use serde::Deserialize;

use crate::{Bar, Period, Rights, Row, adjustment_steps, closed_bars, forward_adjust};

#[derive(Deserialize)]
pub struct DailyLink {
    pub day: NaiveDate,
    pub previous_close: f64,
    pub precision: u32,
    /// 报价日前的最后一根缓存日线，以及这次补回的日线。
    pub bars: Vec<Row>,
    pub rights: Option<Rights>,
    pub minute_days: Vec<NaiveDate>,
}

/// 分钟线只提供交易日期。即使隔了几天收盘价恰好相同，也不能跳过中间的交易日。
pub fn daily_connects(input: DailyLink) -> Result<bool, String> {
    if !input.previous_close.is_finite() || input.previous_close <= 0.0 {
        return Err("报价的昨收无效".into());
    }
    let bars = previous_days(input.bars, input.day, input.rights, input.precision, 1)?;
    let Some(last) = bars.last() else {
        return Ok(false);
    };
    let scale = 10_f64.powi(input.precision as i32);
    let ticks = |price: f64| (price * scale).round() as i64;
    if ticks(last.row.4).abs_diff(ticks(input.previous_close)) > 1 {
        return Ok(false);
    }
    let start = bars[0].end.date();
    Ok(!input.minute_days.into_iter().any(|day| {
        start < day && day < input.day && bars.binary_search_by_key(&day, |b| b.end.date()).is_err()
    }))
}

/// 接续校验和新低共用报价日基准。除息比例要用除息前的收盘价，只调整末尾要比较的几根。
pub(super) fn previous_days(
    rows: Vec<Row>,
    day: NaiveDate,
    rights: Option<Rights>,
    precision: u32,
    count: usize,
) -> Result<Vec<Bar>, String> {
    if !matches!(precision, 2 | 3) {
        return Err("价格精度必须为两位或三位".into());
    }
    let close = NaiveTime::from_hms_opt(15, 0, 0).unwrap();
    let before = day.pred_opt().ok_or("行情日期无效")?.and_time(close);
    let mut bars = closed_bars(rows, Period::Daily, before)?;
    if let Some(rights) = rights {
        let periods = BTreeMap::from([(Period::Daily, bars)]);
        let steps = adjustment_steps(rights, &periods, day.and_time(close))?;
        bars = periods.into_values().next().unwrap();
        let start = bars.len().saturating_sub(count);
        forward_adjust(&mut bars[start..], &steps, precision)?;
    }
    Ok(bars)
}
