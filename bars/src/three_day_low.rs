//! 3 日新低：当天的最低价低于前两个交易日的最低价。下拉菜单和自选管理窗口在名称后面标出（用户 2026-12-16）。

use std::collections::BTreeMap;

use chrono::{NaiveDate, NaiveTime};
use serde::Deserialize;

use crate::{Period, Rights, Row, adjustment_steps, closed_bars, forward_adjust};

#[derive(Deserialize)]
pub struct ThreeDayLowInput {
    /// 行情所在的交易日（北京时间 yyyy-MM-dd）。
    pub day: String,
    /// 这一天到现在的最低价，交易所当天的价格基准。
    pub low: f64,
    pub precision: u32,
    /// 最近几天的不复权日线，可以含当天还没收盘的一根；只用当天之前的。
    pub bars: Vec<Row>,
    pub rights: Option<Rights>,
}

/// 前两个交易日按当天的价格基准前复权后再比，除权除息前后的价格才可比。等于不算新低。
pub fn three_day_low(input: ThreeDayLowInput) -> Result<bool, String> {
    if !matches!(input.precision, 2 | 3) {
        return Err("价格精度必须为两位或三位".into());
    }
    if !input.low.is_finite() || input.low <= 0.0 {
        return Err("当天的最低价无效".into());
    }
    let day = NaiveDate::parse_from_str(&input.day, "%Y-%m-%d")
        .map_err(|_| "行情日期格式无效".to_owned())?;
    let close = NaiveTime::from_hms_opt(15, 0, 0).unwrap();
    let before = day.pred_opt().ok_or("行情日期无效")?.and_time(close);
    let mut bars = closed_bars(input.bars, Period::Daily, before)?;
    if bars.len() < 2 {
        return Err("缺前两个交易日的日线".into());
    }

    let steps = match input.rights {
        Some(rights) => {
            // 除息的比例要用除息日前一天的收盘价，所以整段日线都交给它。
            let periods = BTreeMap::from([(Period::Daily, bars)]);
            let steps = adjustment_steps(rights, &periods, day.and_time(close))?;
            bars = periods.into_values().next().unwrap();
            Some(steps)
        }
        None => None,
    };
    let mut previous = bars.split_off(bars.len() - 2);
    if let Some(steps) = steps {
        forward_adjust(&mut previous, &steps, input.precision)?;
    }

    let scale = 10_f64.powi(input.precision as i32);
    let ticks = |price: f64| (price * scale).round() as i64;
    let floor = previous.iter().map(|bar| ticks(bar.row.3)).min().unwrap();
    Ok(ticks(input.low) < floor)
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn day(time: &str, low: f64, close: f64) -> Value {
        json!([time, close, close.max(low) + 0.5, low, close, 1000.0])
    }

    fn check(low: f64, bars: Vec<Value>, rights: Value) -> Result<bool, String> {
        three_day_low(
            serde_json::from_value(json!({
                "day": "2026-12-16", "low": low, "precision": 2, "bars": bars, "rights": rights
            }))
            .unwrap(),
        )
    }

    fn recent() -> Vec<Value> {
        vec![
            day("2026-12-11", 9.50, 10.0),
            day("2026-12-14", 10.20, 10.6),
            day("2026-12-15", 10.00, 10.3),
        ]
    }

    #[test]
    fn lower_than_both_previous_days_is_a_new_low() {
        assert!(check(9.99, recent(), Value::Null).unwrap());
    }

    #[test]
    fn lower_than_only_yesterday_is_not() {
        let bars = vec![
            day("2026-12-14", 9.80, 10.0),
            day("2026-12-15", 10.20, 10.4),
        ];
        assert!(!check(10.00, bars, Value::Null).unwrap());
    }

    #[test]
    fn equal_to_the_lower_of_the_two_is_not() {
        assert!(!check(10.00, recent(), Value::Null).unwrap());
    }

    #[test]
    fn only_the_two_trading_days_before_count() {
        // 12-11 的 9.50 在三天之外；当天还没收盘的那根也不算进前两天。
        let mut bars = recent();
        bars.push(day("2026-12-16", 9.90, 9.95));
        assert!(check(9.99, bars, Value::Null).unwrap());
    }

    #[test]
    fn previous_days_are_adjusted_to_the_day_basis() {
        // 当天每股派 0.5 元：昨天的 10.00 折成当天的基准约 9.51，跌到 9.80 不算新低。
        let rights = json!({
            "factors": [],
            "dividends": [{"day": "2026-12-16", "cash": 0.5, "shares": 0.0}]
        });
        assert!(!check(9.80, recent(), rights.clone()).unwrap());
        assert!(check(9.50, recent(), rights).unwrap());
    }

    #[test]
    fn needs_two_previous_days() {
        let bars = vec![day("2026-12-15", 10.00, 10.3), day("2026-12-16", 9.0, 9.5)];
        let error = check(9.0, bars, Value::Null).unwrap_err();
        assert!(error.contains("前两个交易日"), "{error}");
        assert!(check(0.0, recent(), Value::Null).is_err());
    }
}
