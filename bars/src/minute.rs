use chrono::{Duration, NaiveDateTime, Timelike};
use serde::{Deserialize, Serialize};

use crate::{Period, Row};

#[derive(Deserialize)]
pub struct MinuteInput {
    period: Period,
    bars: Vec<Row>,
    time: Option<NaiveDateTime>,
    price: Option<f64>,
    volume: Option<f64>,
    requested: Option<String>,
    #[serde(default)]
    fetched: bool,
}

#[derive(Serialize)]
pub struct MinuteTail {
    bars: Vec<Row>,
    /// 报价刚越过的分界。开窗取数失败、还没有分钟线时也能等到下一根再取。
    boundary: Option<String>,
    changed: bool,
    refetch: bool,
}

/// 腾讯按结束时间标记。恰好到结束时刻仍属原来的一根，过一秒才进下一根。
/// 开盘集合竞价并入第一根，午休和收盘后止于各自时段的最后一根。
fn interval(period: Period, time: NaiveDateTime) -> Option<(NaiveDateTime, NaiveDateTime)> {
    let width = match period {
        Period::FiveMinutes => 5,
        Period::FifteenMinutes => 15,
        Period::ThirtyMinutes => 30,
        Period::Daily => return None,
    } * 60;
    let seconds = time.num_seconds_from_midnight();
    if seconds < (9 * 60 + 25) * 60 {
        return None;
    }
    let start = if seconds < 13 * 3600 {
        9 * 3600 + 1800
    } else {
        13 * 3600
    };
    let elapsed = seconds.saturating_sub(start).clamp(1, 2 * 3600);
    let end = start + elapsed.div_ceil(width) * width;
    let end = time.date().and_hms_opt(end / 3600, end / 60 % 60, 0)?;
    let start = end - Duration::seconds(width.into());
    Some((start, end))
}

/// 输入为最新的原价窗口，后续报价沿用拼过的尾部，直到接口返回校正数据。
pub fn minute_tail(input: MinuteInput) -> Result<MinuteTail, String> {
    let MinuteInput {
        period,
        bars,
        time,
        price,
        volume,
        requested,
        fetched,
    } = input;
    let mut result = MinuteTail {
        bars,
        boundary: None,
        changed: false,
        refetch: false,
    };
    let (Some(time), Some(price)) = (time, price.filter(|p| p.is_finite() && *p > 0.0)) else {
        return Ok(result);
    };
    let Some((start, end)) = interval(period, time) else {
        return Ok(result);
    };
    // 下午第一根之前走完的是 11:30 那根。午休时已取过，午后开盘就不再为它请求。
    let boundary = period.format(if time > end {
        end
    } else if start.num_seconds_from_midnight() == 13 * 3600 {
        start - Duration::minutes(90)
    } else {
        start
    });
    let due = requested.as_ref().is_none_or(|last| last < &boundary);
    result.boundary = Some(boundary);
    let Some(last) = result.bars.last() else {
        result.refetch = requested.is_some() && due;
        return Ok(result);
    };
    let previous = period.parse(&last.0).ok_or("腾讯分钟线时间格式无效")?;
    result.refetch = !fetched && due && (end > previous || time > previous);
    // 午休、盘后只触发校正。15:00 后分时累计量还可能增加，腾讯分钟线不含这部分。
    // 迟到的报价不能改后面的一根。换日后接口还没有当天的 K 线时，由报价开出当天第一根。
    if time > end || end < previous {
        return Ok(result);
    }
    // 请求回来时只补接口尚未给出的新一根，不能用发请求前的报价覆盖更新的接口数据。
    if end == previous && fetched {
        return Ok(result);
    }
    if end > previous {
        result
            .bars
            .push(Row(period.format(end), price, price, price, price, 0.0));
    }
    result.changed = true;
    let (current, finished) = result.bars.split_last_mut().unwrap();
    current.2 = current.2.max(price);
    current.3 = current.3.min(price);
    current.4 = price;
    if let Some(total) = volume {
        let day = end.date().to_string();
        let traded: f64 = finished
            .iter()
            .rev()
            .take_while(|row| row.0.starts_with(&day))
            .map(|row| row.5)
            .sum();
        // 报价与分钟线不一定同步。累计量落后时保留原值，避免负成交量。
        if total >= traded {
            current.5 = total - traded;
        }
    }
    Ok(result)
}
