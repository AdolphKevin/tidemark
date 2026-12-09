mod indicators;

use std::{
    collections::BTreeMap,
    ffi::{CStr, CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    sync::Arc,
};

use czsc_core::{
    analyze_bars,
    objects::{
        bar::RawBar, direction::Direction, freq::Freq, mark::Mark, structure::PenZoneDirection,
    },
};
use serde::Deserialize;
use serde_json::{Value, json};
use tidemark_bars::{
    Bar, Period, Rights, Row, adjustment_steps, closed_bars, forward_adjust, normalize_tdx_history,
    parse_cutoff,
};

#[derive(Deserialize, Default)]
struct LevelInput {
    #[serde(default)]
    bars: Vec<Row>,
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
struct PrepareInput {
    period: Period,
    archive_symbol: Option<String>,
    bars: Vec<Row>,
    market_time: String,
}

fn build_view(input: ViewInput) -> Result<Value, String> {
    let cutoff = parse_cutoff(&input.market_time)?;
    if !matches!(input.precision, 2 | 3) {
        return Err("价格精度必须为两位或三位".into());
    }

    let mut errors = BTreeMap::new();
    let mut periods = BTreeMap::new();
    for period in Period::ALL {
        let mut level = None;
        if let Some(source) = input.levels.get(&period) {
            level = source.error.clone();
        }
        if let Some(error) = level {
            errors.insert(period, error);
        }
    }
    for (period, level) in input.levels {
        match closed_bars(level.bars, period, cutoff) {
            Ok(bars) if !bars.is_empty() => {
                periods.insert(period, bars);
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
    for period in Period::ALL {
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
            build_level(period, &input.symbol, requested_adjustment, bars)
        })();
        levels.insert(
            period.key().to_owned(),
            result.unwrap_or_else(|error| {
                json!({
                    "label": period.label(), "adjustment": requested_adjustment, "error": error,
                    "bars": [], "fractals": [], "pens": [], "segments": [], "zones": [],
                    "ma": indicators::moving_averages(&[]), "macd": indicators::macd(&[])
                })
            }),
        );
    }
    Ok(json!({
        "schema": "tidemark/structure-view", "version": 1,
        "symbol": input.symbol, "name": input.name, "precision": input.precision,
        "computed_at": input.computed_at, "levels": levels
    }))
}

fn build_level(
    period: Period,
    symbol: &str,
    adjustment: &str,
    bars: Vec<Bar>,
) -> Result<Value, String> {
    let symbol: Arc<str> = symbol.into();
    let freq = match period {
        Period::Daily => Freq::D,
        Period::ThirtyMinutes => Freq::F30,
        Period::FifteenMinutes => Freq::F15,
        Period::FiveMinutes => Freq::F5,
    };
    let analysis = analyze_bars(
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
    )
    .map_err(|error| error.to_string())?;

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
    let pens: Vec<_> = analysis
        .bis
        .iter()
        .map(|pen| {
            json!({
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
        .map(|segment| {
            json!({
                "from": point(segment.start.time, segment.start.value),
                "to": point(segment.end.time, segment.end.value), "completed": segment.completed,
                "direction": if segment.direction_text() == "向上" { "up" } else { "down" }
            })
        })
        .collect();
    // 已成立的中枢在前，三笔核心已定、还在等同向出中枢笔的候选在后，标 forming。
    let zones: Vec<_> = analysis
        .zones
        .iter()
        .map(|zone| (zone, false))
        .chain(analysis.forming_zones.iter().map(|zone| (zone, true)))
        .map(|(zone, forming)| json!({
            "start": time(zone.start_time), "end": time(zone.end_time), "low": zone.low, "high": zone.high,
            "direction": match zone.evidence.direction {
                PenZoneDirection::Up => "up", PenZoneDirection::Down => "down"
            },
            "forming": forming
        }))
        .collect();
    let ma = indicators::moving_averages(&bars);
    let macd = indicators::macd(&bars);
    Ok(json!({
        "label": period.label(), "adjustment": adjustment, "ma": ma, "macd": macd,
        "bars": bars.into_iter().map(|bar| bar.row).collect::<Vec<_>>(),
        "fractals": fractals, "pens": pens, "segments": segments, "zones": zones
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
/// Output is null or a pointer returned by the library, released at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tidemark_structure_free(output: *mut c_char) {
    if !output.is_null() {
        drop(unsafe { CString::from_raw(output) });
    }
}
