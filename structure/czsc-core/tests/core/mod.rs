use crate::objects::{
    bar::{RawBar, RawBarBuilder},
    freq::Freq,
};
use chrono::{NaiveDate, NaiveDateTime};

mod test_analyze_utils;
mod test_core_parity;
mod test_czsc_analyzer;
mod test_czsc_frozen_daily;
mod test_latest_structure;
mod test_segments;

enum FrozenBarIds {
    RowIndex,
    Zero,
}

/// Read the two frozen datasets. The source tests used different RawBar ID defaults.
fn read_frozen_bars(csv: &str, freq: Freq, ids: FrozenBarIds) -> Vec<RawBar> {
    let mut lines = csv.lines();
    assert_eq!(
        lines.next(),
        Some("dt,symbol,open,close,high,low,vol,amount")
    );

    lines
        .enumerate()
        .map(|(index, line)| {
            let columns = line.split(',').collect::<Vec<_>>();
            let [dt, symbol, open, close, high, low, vol, amount] = columns.as_slice() else {
                panic!("invalid frozen bar at row {}", index + 2);
            };
            let dt = if freq == Freq::D {
                NaiveDate::parse_from_str(dt, "%Y-%m-%d")
                    .unwrap()
                    .and_hms_opt(0, 0, 0)
                    .unwrap()
            } else {
                NaiveDateTime::parse_from_str(dt, "%Y-%m-%d %H:%M:%S").unwrap()
            };
            let id = match ids {
                FrozenBarIds::RowIndex => i32::try_from(index).unwrap(),
                FrozenBarIds::Zero => 0,
            };
            RawBarBuilder::default()
                .symbol(*symbol)
                .dt(dt.and_utc())
                .freq(freq)
                .id(id)
                .open(open.parse::<f64>().unwrap())
                .close(close.parse::<f64>().unwrap())
                .high(high.parse::<f64>().unwrap())
                .low(low.parse::<f64>().unwrap())
                .vol(vol.parse::<f64>().unwrap())
                .amount(amount.parse::<f64>().unwrap())
                .build()
                .unwrap()
        })
        .collect()
}
