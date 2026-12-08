//! 去包含后的分型识别与原有成笔边界。

use std::sync::Arc;

use crate::analyze::{
    compatibility::{check_bi, check_fxs},
    utils::check_fx,
};
use crate::objects::bar::{NewBar, NewBarBuilder};
use crate::objects::freq::Freq;
use crate::objects::mark::Mark;
use chrono::{TimeZone, Utc};

fn nb(ts: i64, high: f64, low: f64) -> NewBar {
    NewBarBuilder::default()
        .symbol(Arc::<str>::from("000001"))
        .dt(Utc.timestamp_opt(ts, 0).unwrap())
        .freq(Freq::F30)
        .id(0)
        .open((high + low) / 2.0)
        .close((high + low) / 2.0)
        .high(high)
        .low(low)
        .vol(100.0)
        .amount(100.0 * (high + low) / 2.0)
        .elements(Vec::new())
        .build()
        .unwrap()
}

#[test]
fn check_fx_detects_top_pattern() {
    // 顶分型：中间 bar 从上方包住两侧邻居
    let k1 = nb(1, 11.0, 9.0);
    let k2 = nb(2, 12.0, 10.0);
    let k3 = nb(3, 11.5, 9.5);
    let fx = check_fx(&k1, &k2, &k3).expect("expected top fx");
    assert_eq!(fx.mark, Mark::G);
    assert!((fx.fx - 12.0).abs() < f64::EPSILON);
}

#[test]
fn check_fx_detects_bottom_pattern() {
    let k1 = nb(1, 11.0, 9.5);
    let k2 = nb(2, 10.5, 8.0);
    let k3 = nb(3, 11.0, 9.0);
    let fx = check_fx(&k1, &k2, &k3).expect("expected bottom fx");
    assert_eq!(fx.mark, Mark::D);
    assert!((fx.fx - 8.0).abs() < f64::EPSILON);
}

#[test]
fn check_fx_returns_none_when_no_pattern() {
    // 严格递增——既不是顶也不是底
    let k1 = nb(1, 10.0, 9.0);
    let k2 = nb(2, 11.0, 10.0);
    let k3 = nb(3, 12.0, 11.0);
    assert!(check_fx(&k1, &k2, &k3).is_none());
}

#[test]
fn check_fxs_extracts_fx_from_sequence() {
    // 5 根 bar：上升、峰、下降 → 中间恰好出现一个顶分型
    let bars = vec![
        nb(1, 10.0, 9.0),
        nb(2, 11.0, 10.0),
        nb(3, 12.0, 11.0),
        nb(4, 11.5, 10.5),
        nb(5, 11.0, 10.0),
    ];
    let fxs = check_fxs(&bars);
    assert!(!fxs.is_empty(), "expected at least one fx in peak sequence");
}

#[test]
fn check_bi_returns_none_for_monotone_sequence() {
    // 严格单调递增序列既无顶分型也无底分型，不满足笔的识别条件
    let bars: Vec<NewBar> = (0..6)
        .map(|i| nb(i + 1, 10.0 + i as f64, 9.0 + i as f64))
        .collect();
    let (bi, remainder) = check_bi(&bars, 6);
    assert!(bi.is_none(), "单调递增序列不应识别出笔");
    assert!(
        remainder.len() <= bars.len(),
        "remainder 长度不得超过输入长度"
    );
}

#[test]
fn check_bi_requires_five_bars_between_fractal_centers() {
    // 底分型中心在第 2 根、顶分型中心在第 5 根。旧实现把两个分型各自的
    // 左右 K 线也计入长度，得到 6 根并错误成笔；中心到中心实际只有 4 根。
    let four_center_bars = vec![
        nb(1, 11.0, 9.0),
        nb(2, 10.0, 8.0),
        nb(3, 11.0, 9.0),
        nb(4, 12.0, 10.0),
        nb(5, 13.0, 11.0),
        nb(6, 12.0, 10.0),
    ];
    let (bi, _) = check_bi(&four_center_bars, 6);
    assert!(bi.is_none(), "分型中心之间不足 5 根 K 线时不得成笔");

    // 在两个中心之间增加一根递增 K 线后，中心到中心恰好 5 根；同时仍满足
    // 原有 min_bi_len=6 的分型窗口长度门槛，应当可以成笔。
    let five_center_bars = vec![
        nb(1, 11.0, 9.0),
        nb(2, 10.0, 8.0),
        nb(3, 11.0, 9.0),
        nb(4, 11.5, 9.5),
        nb(5, 12.0, 10.0),
        nb(6, 13.0, 11.0),
        nb(7, 12.0, 10.0),
    ];
    let (bi, _) = check_bi(&five_center_bars, 6);
    assert!(bi.is_some(), "分型中心之间达到 5 根 K 线时应允许成笔");
}
