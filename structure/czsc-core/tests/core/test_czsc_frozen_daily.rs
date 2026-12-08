//! 原分析器内嵌的 002515.SZ 冻结日线回归用例。

use chrono::{DateTime, NaiveDateTime, Utc};

use super::{FrozenBarIds, read_frozen_bars};
use crate::analyze::compatibility::LegacyCzsc as CZSC;
use crate::objects::{bar::RawBar, direction::Direction, freq::Freq};

fn get_bars() -> Vec<RawBar> {
    read_frozen_bars(
        include_str!("../fixtures/002515_daily.csv"),
        Freq::D,
        FrozenBarIds::RowIndex,
    )
}

fn parse_dt(s: &str) -> DateTime<Utc> {
    NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M:%S")
        .unwrap()
        .and_local_timezone(Utc)
        .unwrap() // 保证时间有效性
}

/// ## 数据来源
///
///
/// ```
/// from czsc.connectors import cooperation as coo
/// df = coo.stocks_daily_klines(sdt="20250101", edt="20250302")
/// df = df[df["symbol"]=="002515.SZ"][['dt', 'symbol','open', 'close', 'high', 'low', 'vol', 'amount']]
/// df.reset_index(drop=True, inplace=True)
/// bars = czsc.format_standard_kline(df, "日线")
/// c = czsc.CZSC(bars)
/// for b in c.bi_list:
///     print(b)
/// ```
///
/// ```
/// BI(symbol=002515.SZ, sdt=2025-01-13 00:00:00, edt=2025-01-17 00:00:00, direction=向上, high=51.74, low=45.47)
/// BI(symbol=002515.SZ, sdt=2025-01-17 00:00:00, edt=2025-02-19 00:00:00, direction=向下, high=51.74, low=47.37)
/// 2025-02-06 与 2025-02-11 的内部候选转折在分型中心之间不足 5 根
/// 去包含 K 线，因此不拆出短笔，原向下笔延伸到 2025-02-19。
/// ```
#[test]
fn test_czsc_bi_list() {
    let bars = get_bars();
    let c = CZSC::new(bars, 50, 6);

    let expected = [
        (
            "2025-01-13 00:00:00",
            "2025-01-17 00:00:00",
            Direction::Up,
            51.74,
            45.47,
        ),
        (
            "2025-01-17 00:00:00",
            "2025-02-19 00:00:00",
            Direction::Down,
            51.74,
            47.37,
        ),
    ];

    assert_eq!(c.bi_list.len(), expected.len());

    for (i, (bi, exp)) in c.bi_list.iter().zip(expected.iter()).enumerate() {
        assert_eq!(bi.start_dt(), parse_dt(exp.0), "Index {i} sdt mismatch");
        assert_eq!(bi.end_dt(), parse_dt(exp.1), "Index {i} edt mismatch");
        assert_eq!(bi.direction, exp.2, "Index {i} direction mismatch");
        assert!(
            (bi.get_high() - exp.3).abs() < 1e-4,
            "Index {i} high mismatch"
        );
        assert!(
            (bi.get_low() - exp.4).abs() < 1e-4,
            "Index {i} low mismatch"
        );
    }
}

/// ## 数据来源
///
///
/// ```
/// from czsc.connectors import cooperation as coo
/// df = coo.stocks_daily_klines(sdt="20250101", edt="20250302")
/// df = df[df["symbol"]=="002515.SZ"][['dt', 'symbol','open', 'close', 'high', 'low', 'vol', 'amount']]
/// df.reset_index(drop=True, inplace=True)
/// bars = czsc.format_standard_kline(df, "日线")
/// c = czsc.CZSC(bars)
/// for b in c.fx_list:
///     print(f"dt={fx.dt}, fx={fx.fx}")
/// ```
///
/// ```
/// dt: 2025-01-15 00:00:00, fx: 50.73
/// dt: 2025-01-16 00:00:00, fx: 48.94
/// dt: 2025-01-17 00:00:00, fx: 51.74
/// dt: 2025-01-24 00:00:00, fx: 48.27
/// dt: 2025-01-27 00:00:00, fx: 51.74
/// dt: 2025-02-06 00:00:00, fx: 48.16
/// dt: 2025-02-11 00:00:00, fx: 50.73
/// dt: 2025-02-12 00:00:00, fx: 49.5
/// dt: 2025-02-13 00:00:00, fx: 50.51
/// dt: 2025-02-19 00:00:00, fx: 47.37
/// dt: 2025-02-20 00:00:00, fx: 48.83
/// dt: 2025-02-21 00:00:00, fx: 47.48
/// ```
#[test]
fn test_czsc_fx_list() {
    let bars = get_bars();
    let c = CZSC::new(bars, 50, 6);

    let expected = [
        ("2025-01-15 00:00:00", 50.73),
        ("2025-01-16 00:00:00", 48.94),
        ("2025-01-17 00:00:00", 51.74),
        ("2025-01-24 00:00:00", 48.27),
        ("2025-01-27 00:00:00", 51.74),
        ("2025-02-06 00:00:00", 48.16),
        ("2025-02-11 00:00:00", 50.73),
        ("2025-02-12 00:00:00", 49.5),
        ("2025-02-13 00:00:00", 50.51),
        ("2025-02-19 00:00:00", 47.37),
        ("2025-02-20 00:00:00", 48.83),
        ("2025-02-21 00:00:00", 47.48),
    ];

    // for fx in c.get_fx_list() {
    //     println!("dt={dt}, fx={fx}", dt = fx.dt, fx = fx.fx)
    // }

    for (i, (fx, exp)) in c.get_fx_list().iter().zip(expected.iter()).enumerate() {
        assert_eq!(fx.dt, parse_dt(exp.0), "Index {i} dt mismatch");
        assert!((fx.fx - exp.1).abs() < 1e-4, "Index {i} fx mismatch");
    }
}
