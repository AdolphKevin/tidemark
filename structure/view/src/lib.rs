mod indicators;
mod points;

use std::{
    collections::BTreeMap,
    ffi::{CStr, CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    sync::Arc,
};

use chrono::NaiveDateTime;
use czsc_core::{
    HigherLevelPen, StructureAnalysis, analyze_bars_with_higher_pens,
    objects::{
        bar::RawBar,
        direction::Direction,
        freq::Freq,
        mark::Mark,
        structure::{PenZoneDirection, WalkKind},
    },
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tidemark_bars::{
    Bar, DailyLink, MinuteInput, Period, Rights, Row, ThreeDayLowInput, adjustment_steps,
    closed_bars, daily_connects, forward_adjust, minute_tail, normalize_tdx_history, parse_cutoff,
    three_day_low,
};

#[derive(Deserialize, Serialize)]
struct BarGap {
    before: String,
    after: String,
}

#[derive(Deserialize, Default)]
struct LevelInput {
    #[serde(default)]
    bars: Vec<Row>,
    #[serde(default)]
    gaps: Vec<BarGap>,
    error: Option<String>,
}

#[derive(Deserialize)]
struct ViewInput {
    symbol: String,
    name: String,
    precision: u32,
    computed_at: String,
    market_time: String,
    levels: BTreeMap<Period, LevelInput>,
    rights: Option<Rights>,
    rights_error: Option<String>,
}

#[derive(Deserialize)]
struct LiveInput {
    period: Period,
    /// The level's bars from the last computed view, already adjusted.
    bars: Vec<Row>,
    calc_from: Option<String>,
    /// Latest raw bars from the provider, the forming bar included.
    tail: Vec<Row>,
    rights: Option<Rights>,
}

#[derive(Deserialize)]
struct PrepareInput {
    period: Period,
    archive_symbol: Option<String>,
    bars: Vec<Row>,
    market_time: String,
}

const INVALID_GAP: &str = "断档记录和 K 线对不上";

/// 实时更新和回放都按保存的起点截取，旧结构没有这个字段。
pub fn calculation_start(bars: &[Bar], calc_from: Option<&str>) -> Result<usize, String> {
    match calc_from {
        None => Ok(0),
        Some(time) => bars
            .binary_search_by(|bar| bar.row.0.as_str().cmp(time))
            .map_err(|_| INVALID_GAP.to_owned()),
    }
}

fn start_after_gaps(bars: &[Bar], gaps: &[BarGap]) -> Result<usize, String> {
    let mut start = 0;
    for gap in gaps {
        let after = calculation_start(bars, Some(&gap.after))?;
        if after <= start || bars[after - 1].row.0 != gap.before {
            return Err(INVALID_GAP.into());
        }
        start = after;
    }
    Ok(start)
}

fn build_view(mut input: ViewInput) -> Result<Value, String> {
    let cutoff = parse_cutoff(&input.market_time)?;
    if !matches!(input.precision, 2 | 3) {
        return Err("价格精度必须为两位或三位".into());
    }

    let mut errors = BTreeMap::new();
    let mut periods = BTreeMap::new();
    for (&period, level) in &mut input.levels {
        if let Some(error) = level.error.take() {
            errors.insert(period, error);
        }
        // 即使日线取数失败，留下的本地收盘价仍可供其他级别复权。
        match closed_bars(std::mem::take(&mut level.bars), period, cutoff) {
            Ok(bars) if !bars.is_empty() => {
                periods.insert(period, bars);
            }
            Ok(_) if !level.gaps.is_empty() => {
                errors.entry(period).or_insert_with(|| INVALID_GAP.into());
            }
            Ok(_) => {
                errors
                    .entry(period)
                    .or_insert_with(|| "没有已收盘的 K 线".into());
            }
            Err(error) => {
                errors.entry(period).or_insert(error);
            }
        }
    }

    let requested_adjustment = if input.rights.is_some() || input.rights_error.is_some() {
        "qfq"
    } else {
        "none"
    };
    let steps = if let Some(error) = input.rights_error {
        Err(error)
    } else {
        input
            .rights
            .map(|rights| adjustment_steps(rights, &periods, cutoff))
            .transpose()
    };

    let mut levels = serde_json::Map::new();
    // 级别从大到小算，上一个级别的笔交给下一个级别，用来认出同时也是大级别一笔的笔。
    // 大一级别没算出来时不判；日线没有更大的级别。
    let mut higher: Vec<HigherLevelPen> = Vec::new();
    for (index, period) in Period::ALL.into_iter().enumerate() {
        let result = (|| {
            if let Some(error) = errors.remove(&period) {
                return Err(error);
            }
            let mut bars = periods
                .remove(&period)
                .ok_or_else(|| "没有已收盘的 K 线".to_owned())?;
            if let Some(steps) = steps.as_ref().map_err(String::clone)? {
                forward_adjust(&mut bars, steps, input.precision)?;
            }
            let parent = index
                .checked_sub(1)
                .map(|i| Period::ALL[i])
                .and_then(|p| levels.get_mut(p.key()).map(|level| (p, level)));
            build_level(
                period,
                &input.symbol,
                requested_adjustment,
                bars,
                &input.levels[&period].gaps,
                &higher,
                parent,
            )
        })();
        let level = match result {
            Ok((level, pens)) => {
                higher = pens;
                level
            }
            Err(error) => {
                higher.clear();
                let (ma, macd) = indicators::display(&[], 0);
                json!({
                    "label": period.label(), "adjustment": requested_adjustment, "error": error,
                    "bars": [], "fractals": [], "pens": [], "segments": [], "zones": [], "walks": [], "points": [],
                    "gaps": [], "calc_from": null, "ma": ma, "macd": macd
                })
            }
        };
        levels.insert(period.key().to_owned(), level);
    }
    Ok(json!({
        "schema": "tidemark/structure-view", "version": 1,
        "symbol": input.symbol, "name": input.name, "precision": input.precision,
        "computed_at": input.computed_at, "levels": levels
    }))
}

/// 一个级别的结构和买卖点。结构窗口的数据和开发工具 `structure/replay` 都从这里取，两边是同一套计算。
pub struct LevelStructure {
    pub analysis: StructureAnalysis,
    /// 这个级别的笔，按所在 K 线的时间范围表示，供小一级别判断。
    pub pens: Vec<HigherLevelPen>,
    /// 买卖点，字段同结构 JSON 的 `points`。
    pub points: Vec<Value>,
}

pub fn compute_level(
    period: Period,
    symbol: &str,
    bars: &[Bar],
    higher: &[HigherLevelPen],
) -> Result<LevelStructure, String> {
    let symbol: Arc<str> = symbol.into();
    let freq = match period {
        Period::Daily => Freq::D,
        Period::ThirtyMinutes => Freq::F30,
        Period::FifteenMinutes => Freq::F15,
        Period::FiveMinutes => Freq::F5,
    };
    let analysis = analyze_bars_with_higher_pens(
        bars.iter()
            .enumerate()
            .map(|(index, bar)| RawBar {
                symbol: symbol.clone(),
                dt: bar.end.and_utc(),
                freq,
                id: index as i32,
                open: bar.row.1,
                high: bar.row.2,
                low: bar.row.3,
                close: bar.row.4,
                vol: bar.row.5,
                amount: 0.0,
            })
            .collect(),
        higher,
    )
    .map_err(|error| error.to_string())?;

    let ends: Vec<_> = bars.iter().map(|bar| bar.end.and_utc()).collect();
    let window = |time: chrono::DateTime<chrono::Utc>| {
        let index = ends.partition_point(|end| *end < time);
        let after = index
            .checked_sub(1)
            .map_or(chrono::DateTime::<chrono::Utc>::MIN_UTC, |previous| {
                ends[previous]
            });
        (after, ends.get(index).copied().unwrap_or(time))
    };
    let pens = analysis
        .bis
        .iter()
        .map(|pen| HigherLevelPen {
            direction: pen.direction,
            start: window(pen.fx_a.dt),
            end: window(pen.fx_b.dt),
        })
        .collect();
    let points = points::build_points(&symbol, bars, &indicators::macd(bars), &analysis)?
        .iter()
        .map(|signal| signal.to_json(|value| period.format(value.naive_utc())))
        .collect();
    Ok(LevelStructure {
        analysis,
        pens,
        points,
    })
}

// 小一级别的走势与回踩笔的两个端点都对齐，才加强扩展买。只改变强度，不改变落点和确认时间。
fn strengthen_extensions(
    period: Period,
    level: &mut Value,
    pens: &[HigherLevelPen],
    lower: &StructureAnalysis,
) {
    let Some(points) = level["points"].as_array_mut() else {
        return;
    };
    for walk in lower.walks.iter().filter(|walk| {
        walk.direction == Direction::Down
            && walk.completed
            && !walk.forming
            && matches!(walk.kind, WalkKind::Consolidation | WalkKind::Trend)
    }) {
        let Some(pen) = pens.iter().find(|pen| {
            pen.direction == Direction::Down
                && pen.start.0 < walk.from.time
                && walk.from.time <= pen.start.1
                && pen.end.0 < walk.to.time
                && walk.to.time <= pen.end.1
        }) else {
            continue;
        };
        let time = period.format(pen.end.1.naive_utc());
        for point in points
            .iter_mut()
            .filter(|p| p["kind"] == "buy_ext" && p["t"] == time)
        {
            point["strength"] = json!("strong");
            point["extension"]["lower_walk"] = json!(walk.kind);
        }
    }
}

/// 返回这个级别的页面数据，以及它的笔，供小一级别判断。
fn build_level(
    period: Period,
    symbol: &str,
    adjustment: &str,
    bars: Vec<Bar>,
    gaps: &[BarGap],
    higher: &[HigherLevelPen],
    parent: Option<(Period, &mut Value)>,
) -> Result<(Value, Vec<HigherLevelPen>), String> {
    // 全部历史已按同一基准复权，结构和指标只看最后一段。
    let start = start_after_gaps(&bars, gaps)?;
    let LevelStructure {
        analysis,
        pens: own_pens,
        points,
    } = compute_level(period, symbol, &bars[start..], higher)?;
    if let Some((parent_period, level)) = parent {
        strengthen_extensions(parent_period, level, higher, &analysis);
    }

    let time = |value: chrono::DateTime<chrono::Utc>| period.format(value.naive_utc());
    let point = |dt, price| json!({"t": time(dt), "price": price});
    let fractals: Vec<_> = analysis
        .fractals
        .iter()
        .map(|fx| {
            json!({
                "t": time(fx.dt),
                "mark": if fx.mark == Mark::G { "top" } else { "bottom" },
                "price": fx.fx, "power": match fx.power_str() {
                    "强" => "strong", "中" => "medium", _ => "weak"
                }
            })
        })
        .collect();
    // `no` 是这个级别里按输出顺序的序号（从 1 起），页面标成 B、L、Z 编号，用户纠正结构时按编号说。
    let pens: Vec<_> = analysis
        .bis
        .iter()
        .enumerate()
        .map(|(index, pen)| {
            json!({
                "no": index + 1,
                "from": point(pen.fx_a.dt, pen.fx_a.fx), "to": point(pen.fx_b.dt, pen.fx_b.fx),
                "direction": if pen.direction == Direction::Up { "up" } else { "down" }
            })
        })
        .collect();
    let segments: Vec<_> = analysis
        .segments
        .finished
        .iter()
        .chain(analysis.segments.running.iter())
        .enumerate()
        .map(|(index, segment)| {
            json!({
                "no": index + 1,
                "from": point(segment.start.time, segment.start.value),
                "to": point(segment.end.time, segment.end.value), "completed": segment.completed,
                "direction": if segment.direction_text() == "向上" { "up" } else { "down" }
            })
        })
        .collect();
    let completed_walk_ends: BTreeMap<_, _> = analysis
        .walks
        .iter()
        .filter(|walk| {
            walk.completed && matches!(walk.kind, WalkKind::Trend | WalkKind::Consolidation)
        })
        .filter_map(|walk| walk.zone_ids.last().map(|&id| (id, walk.to.time)))
        .collect();
    // 已完成走势的末中枢按走势终点画框，同时从该时刻显示维持视角。
    let zones: Vec<_> = analysis
        .zones
        .iter()
        .map(|zone| (zone, false))
        .chain(analysis.forming_zones.iter().map(|zone| (zone, true)))
        .enumerate()
        .map(|(index, (zone, forming))| {
            let walk_end = completed_walk_ends.get(&zone.id()).copied();
            json!({
                "id": zone.id(), "no": index + 1, "level": zone.level(), "level_up": zone.level_up.map(time),
                "maintain": zone.maintenance.as_ref().map(|item| json!({
                    "from": time(walk_end.unwrap_or(item.from)), "to": item.to.map(time), "end": time(item.end),
                    "reason": item.reason,
                })),
                "level_points": zone.level_points().map(|event| json!({
                    "kind": event.kind, "t": time(event.time), "price": event.price,
                })).collect::<Vec<_>>(),
                "start": time(zone.start_time), "end": time(walk_end.unwrap_or(zone.end_time)), "low": zone.low, "high": zone.high,
                "direction": match zone.evidence.direction {
                    PenZoneDirection::Up => "up", PenZoneDirection::Down => "down"
                },
                "forming": forming
            })
        })
        .collect();
    let walks: Vec<_> = analysis
        .walks
        .iter()
        .map(|walk| {
            let mut output = json!({
                "kind": walk.kind,
                "direction": if walk.direction == Direction::Up { "up" } else { "down" },
                "zones": walk.zone_ids,
                "from": point(walk.from.time, walk.from.price),
                "to": point(walk.to.time, walk.to.price),
                "completed": walk.completed,
                "forming": walk.forming,
            });
            if walk.pen_as_segment {
                output["pen_as_segment"] = Value::Bool(true);
            }
            output
        })
        .collect();
    let (ma, macd) = indicators::display(&bars, start);
    Ok((
        json!({
            "label": period.label(), "adjustment": adjustment, "ma": ma, "macd": macd,
            "gaps": gaps, "calc_from": gaps.last().map(|gap| &gap.after),
            "bars": bars.into_iter().map(|bar| bar.row).collect::<Vec<_>>(),
            "fractals": fractals, "pens": pens, "segments": segments, "zones": zones, "walks": walks, "points": points
        }),
        own_pens,
    ))
}

/// Append bars newer than the last computed view, the forming bar included, and
/// recompute moving averages and MACD. Structure stays as last computed.
fn extend_level(input: LiveInput) -> Result<Value, String> {
    let frozen = closed_bars(input.bars, input.period, NaiveDateTime::MAX)?;
    let start = calculation_start(&frozen, input.calc_from.as_deref())?;
    let last = frozen
        .last()
        .ok_or_else(|| "这个级别没有算好的 K 线".to_owned())?
        .end;
    let tail = closed_bars(input.tail, input.period, NaiveDateTime::MAX)?;
    let first = tail
        .first()
        .ok_or_else(|| "没有取到最新 K 线".to_owned())?
        .end;
    if first > last {
        return Err("最新 K 线和上次计算之间有断档，点「重算」后接上".into());
    }
    let fresh: Vec<Bar> = tail.into_iter().filter(|bar| bar.end > last).collect();
    if let (Some(rights), Some(newest)) = (&input.rights, fresh.last())
        && rights.has_event_between(last.date(), newest.end.date())
    {
        return Err("上次计算之后有除权，点「重算」后显示最新 K 线".into());
    }
    let mut bars = frozen;
    bars.extend(fresh);
    let (ma, macd) = indicators::display(&bars, start);
    Ok(json!({
        "ma": ma, "macd": macd,
        "bars": bars.into_iter().map(|bar| bar.row).collect::<Vec<_>>()
    }))
}

fn convert<T: for<'de> Deserialize<'de>>(
    input: *const c_char,
    compute: impl FnOnce(T) -> Result<Value, String>,
) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() {
            return Err("缺少 Rust 计算输入".into());
        }
        // Callers provide a NUL-terminated string valid for the duration of this call.
        let bytes = unsafe { CStr::from_ptr(input) }.to_bytes();
        let input =
            serde_json::from_slice(bytes).map_err(|error| format!("Rust 输入格式错误：{error}"))?;
        compute(input)
    }));
    let value = match result {
        Ok(Ok(value)) => value,
        Ok(Err(error)) => json!({ "error": error }),
        Err(_) => json!({ "error": "Rust 结构计算异常" }),
    };
    CString::new(value.to_string())
        .expect("JSON escapes NUL")
        .into_raw()
}

/// # Safety
/// Input is null or a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_structure_compute(input: *const c_char) -> *mut c_char {
    convert(input, build_view)
}

/// # Safety
/// Input is null or a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_bars_prepare(input: *const c_char) -> *mut c_char {
    convert(input, |mut input: PrepareInput| {
        if input.period == Period::Daily && input.archive_symbol.is_some() {
            normalize_tdx_history(&mut input.bars);
        }
        let bars = closed_bars(input.bars, input.period, parse_cutoff(&input.market_time)?)?;
        Ok(json!({ "bars": bars.into_iter().map(|bar| bar.row).collect::<Vec<_>>() }))
    })
}

/// # Safety
/// Input is null or a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_structure_live(input: *const c_char) -> *mut c_char {
    convert(input, extend_level)
}

/// # Safety
/// Input is null or a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_bars_minute_tail(input: *const c_char) -> *mut c_char {
    convert(input, |input: MinuteInput| {
        minute_tail(input).map(|tail| json!(tail))
    })
}

/// # Safety
/// Input is null or a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_bars_daily_connects(input: *const c_char) -> *mut c_char {
    convert(input, |input: DailyLink| {
        daily_connects(input).map(|connected| json!({ "connected": connected }))
    })
}

/// # Safety
/// Input is null or a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_bars_three_day_low(input: *const c_char) -> *mut c_char {
    convert(input, |input: ThreeDayLowInput| {
        three_day_low(input).map(|new_low| json!({ "new_low": new_low }))
    })
}

/// # Safety
/// Output is null or a pointer returned by the library, released at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_structure_free(output: *mut c_char) {
    if !output.is_null() {
        drop(unsafe { CString::from_raw(output) });
    }
}

#[cfg(test)]
mod extension_cases;

#[cfg(test)]
mod follow_up_cases;

#[cfg(test)]
mod tests {
    use super::*;

    fn row(time: &str, close: f64) -> Value {
        json!([time, close, close + 0.1, close - 0.1, close, 100.0])
    }

    fn live(bars: Vec<Value>, tail: Vec<Value>, rights: Value) -> Result<Value, String> {
        extend_level(
            serde_json::from_value(json!({
                "period": "30m", "bars": bars, "tail": tail, "rights": rights
            }))
            .unwrap(),
        )
    }

    fn times(result: &Value) -> Vec<&str> {
        result["bars"]
            .as_array()
            .unwrap()
            .iter()
            .map(|bar| bar[0].as_str().unwrap())
            .collect()
    }

    #[test]
    fn appends_bars_after_the_computed_view_including_the_forming_one() {
        let frozen = vec![row("2026-12-08 14:30", 10.0), row("2026-12-08 15:00", 10.2)];
        let tail = vec![
            row("2026-12-08 15:00", 99.0),
            row("2026-12-09 10:00", 10.4),
            row("2026-12-09 10:30", 10.6),
        ];
        let result = live(frozen, tail, Value::Null).unwrap();
        assert_eq!(
            times(&result),
            [
                "2026-12-08 14:30",
                "2026-12-08 15:00",
                "2026-12-09 10:00",
                "2026-12-09 10:30"
            ]
        );
        // The computed bars stay as they were; only newer bars come from the tail.
        assert_eq!(result["bars"][1][4], 10.2);
        assert_eq!(result["ma"]["5"].as_array().unwrap().len(), 4);
        assert_eq!(result["macd"]["dif"].as_array().unwrap().len(), 4);
    }

    #[test]
    fn refuses_a_gap_between_the_view_and_the_latest_bars() {
        let frozen = vec![row("2026-12-01 15:00", 10.0)];
        let tail = vec![row("2026-12-09 10:00", 10.4)];
        let error = live(frozen, tail, Value::Null).unwrap_err();
        assert!(error.contains("断档"), "{error}");
    }

    #[test]
    fn refuses_bars_across_a_new_ex_rights_day() {
        let frozen = vec![row("2026-12-08 15:00", 10.0)];
        let tail = vec![row("2026-12-08 15:00", 10.0), row("2026-12-09 10:00", 9.0)];
        let rights = json!({
            "factors": [],
            "dividends": [{"day": "2026-12-09", "cash": 1.0, "shares": 0.0}]
        });
        let error = live(frozen.clone(), tail.clone(), rights).unwrap_err();
        assert!(error.contains("除权"), "{error}");

        let earlier = json!({
            "factors": [{"day": "2026-01-02", "factor": 1.0}, {"day": "2026-06-01", "factor": 1.2}],
            "dividends": [{"day": "2026-12-08", "cash": 1.0, "shares": 0.0}]
        });
        assert_eq!(times(&live(frozen, tail, earlier).unwrap()).len(), 2);
    }

    /// 来回震荡、重心先抬后落的日线：够画出笔、线段和中枢。
    fn swinging_days() -> Vec<Value> {
        let start = chrono::NaiveDate::from_ymd_opt(2024, 1, 1).unwrap();
        let mut rows = Vec::new();
        let mut price = 10.0_f64;
        for leg in 0..36 {
            let base = if leg < 18 { leg as f64 * 0.25 } else { (36 - leg) as f64 * 0.25 };
            let target = if leg % 2 == 0 { 12.0 + base } else { 10.0 + base };
            for _ in 0..6 {
                let next = price + (target - price) / 3.0;
                let (open, close) = (price, next);
                rows.push(json!([
                    (start + chrono::Days::new(rows.len() as u64)).format("%Y-%m-%d").to_string(),
                    open, open.max(close) + 0.05, open.min(close) - 0.05, close, 1000.0
                ]));
                price = next;
            }
        }
        rows
    }

    #[test]
    fn numbers_pens_segments_and_zones_in_output_order_from_one() {
        let view = build_view(
            serde_json::from_value(json!({
                "symbol": "sz000001", "name": "测试", "precision": 2,
                "computed_at": "2026-12-09 16:00", "market_time": "2026-12-09 16:00",
                "levels": {"1d": {"bars": swinging_days()}}
            }))
            .unwrap(),
        )
        .unwrap();
        let level = &view["levels"]["1d"];
        assert!(level["error"].is_null(), "{}", level["error"]);
        for key in ["pens", "segments", "zones"] {
            let items = level[key].as_array().unwrap();
            assert!(!items.is_empty(), "{key} 为空");
            let numbers: Vec<_> = items.iter().map(|item| item["no"].as_u64().unwrap()).collect();
            assert_eq!(numbers, (1..=items.len() as u64).collect::<Vec<_>>(), "{key}");
        }
        // 走势和买卖点仍按中枢的 id（起点时间）引用，序号不替代它。
        assert!(level["zones"][0]["id"].is_i64());
    }
}
