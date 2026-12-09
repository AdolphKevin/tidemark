//! 结构按最新的笔展示（用户 2026-12-08）：末笔不等反向笔确认，最后一根 K 线的新极值算进末笔，
//! 反向运动越过末笔起点、去包含后 4 根就按强转成笔；之后的 K 线推翻时随重算重画。

use std::sync::Arc;

use chrono::{TimeZone, Utc};

use super::{FrozenBarIds, read_frozen_bars};
use crate::analyze_bars;
use crate::objects::{
    bar::{RawBar, RawBarBuilder},
    direction::Direction,
    freq::Freq,
    structure::{PenZoneLifecycleState, StructureAnalysis},
};

type Pen = (String, f64, String, f64);

fn pens(analysis: &StructureAnalysis) -> Vec<Pen> {
    let time = |dt: chrono::DateTime<Utc>| dt.format("%Y-%m-%d %H:%M").to_string();
    analysis
        .bis
        .iter()
        .map(|bi| (time(bi.fx_a.dt), bi.fx_a.fx, time(bi.fx_b.dt), bi.fx_b.fx))
        .collect()
}

fn pen(from: &str, a: f64, to: &str, b: f64) -> Pen {
    (from.into(), a, to.into(), b)
}

/// 合成 30 分 K 线：每根最低价为路径上的值，最高价高 0.5；相邻两根价位不同，没有包含关系。
fn path_bars(path: &[f64]) -> Vec<RawBar> {
    path.iter()
        .enumerate()
        .map(|(index, &low)| {
            RawBarBuilder::default()
                .symbol(Arc::<str>::from("fixture"))
                .dt(Utc
                    .timestamp_opt(1_700_000_000 + index as i64 * 1800, 0)
                    .unwrap())
                .freq(Freq::F30)
                .id(index as i32)
                .open(low)
                .close(low + 0.5)
                .high(low + 0.5)
                .low(low)
                .vol(1.0)
                .amount(1.0)
                .build()
                .unwrap()
        })
        .collect()
}

fn path_pens(path: &[f64]) -> Vec<(f64, f64, bool)> {
    analyze_bars(path_bars(path))
        .unwrap()
        .bis
        .iter()
        .map(|bi| (bi.fx_a.fx, bi.fx_b.fx, bi.strong_reversal))
        .collect()
}

#[test]
fn reverse_move_beyond_last_pen_start_with_four_merged_bars_is_a_pen_at_once() {
    // 15.5 → 11 → 15.5 之后三根跌到 10.5，越过末笔起点 11：去包含后 4 根，按强转成笔。
    let crossing = [
        12.0, 13.0, 14.0, 15.0, 14.0, 13.0, 12.0, 11.0, 12.0, 13.0, 14.0, 15.0, 13.5, 12.0, 10.5,
        11.5,
    ];
    assert_eq!(
        path_pens(&crossing),
        vec![(15.5, 11.0, false), (11.0, 15.5, false), (15.5, 10.5, true)]
    );

    // 同样 4 根但停在 12，没越过起点 11：不够普通笔的 5 根，不成笔。
    let short = [
        12.0, 13.0, 14.0, 15.0, 14.0, 13.0, 12.0, 11.0, 12.0, 13.0, 14.0, 15.0, 14.0, 13.0, 12.0,
        13.0,
    ];
    assert_eq!(
        path_pens(&short),
        vec![(15.5, 11.0, false), (11.0, 15.5, false)]
    );
}

#[test]
fn strong_reversal_pen_is_redrawn_when_price_returns_beyond_its_start_before_the_next_pen() {
    // 10 → 16.5 → 12 之后三根涨到 17.5，越过末笔起点 16.5，按强转先画 12 → 17.5。还没走出下一笔，
    // 价格就跌回 12 之下：强转笔被破坏，16.5 → 12 也随之作废，10 起的向上笔延伸到 17.5（用户 2026-12-09）。
    let broken = [
        13.0, 12.0, 11.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0, 15.0, 14.0, 13.0, 12.0, 13.0,
        14.0, 17.0, 16.0, 15.0, 14.0, 13.0, 11.0, 12.0, 13.0,
    ];
    assert_eq!(
        path_pens(&broken),
        vec![(10.0, 17.5, false), (17.5, 11.0, false)]
    );

    // 同一段在跌回 12 之前停住：强转笔还没被破坏，照样画。
    let standing = &broken[..20];
    assert_eq!(
        path_pens(standing),
        vec![(10.0, 16.5, false), (16.5, 12.0, false), (12.0, 17.5, true)]
    );
}

#[test]
fn last_pen_is_shown_before_a_reverse_pen_confirms_it() {
    // 末笔 16.5 → 11 还没有反向笔确认；最后一根 17 没有右侧 K 线，但从 11 起已够 5 根，接出向上笔。
    let path = [
        13.0, 12.0, 11.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0, 15.0, 14.0, 13.0, 12.0, 11.0,
        12.0, 13.0, 14.0, 15.0, 16.0, 17.0,
    ];
    assert_eq!(
        path_pens(&path),
        vec![
            (10.0, 16.5, false),
            (16.5, 11.0, false),
            (11.0, 17.5, false)
        ]
    );
}

#[test]
fn a_new_extreme_on_the_last_bar_extends_the_last_pen() {
    // 顶 16.5 之后回落一根又创新高 17.5：回落不成笔，末笔终点延伸到最后一根的高点。
    let path = [
        13.0, 12.0, 11.0, 10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 16.0, 15.0, 17.0,
    ];
    let analysis = analyze_bars(path_bars(&path)).unwrap();
    assert_eq!(path_pens(&path), vec![(10.0, 17.5, false)]);
    assert_eq!(analysis.bis[0].direction, Direction::Up);
    assert_eq!(
        analysis.bis[0].fx_b.dt,
        Utc.timestamp_opt(1_700_000_000 + 11 * 1800, 0).unwrap()
    );
}

// 用户 2026-12-08（网宿科技 5 分）：17.44 → 16.50 现在就该算一笔。
#[test]
fn wangsu_5m_fast_drop_below_the_last_pen_start_is_a_strong_reversal_pen() {
    let bars = read_frozen_bars(
        include_str!("../fixtures/sz300017_5m_qfq_20261208.csv"),
        Freq::F5,
        FrozenBarIds::RowIndex,
    );
    let analysis = analyze_bars(bars).unwrap();
    let all = pens(&analysis);
    assert_eq!(
        all[all.len() - 5..],
        [
            pen("2026-12-07 13:35", 17.05, "2026-12-07 14:45", 17.44),
            pen("2026-12-07 14:45", 17.44, "2026-12-08 09:40", 16.5),
            pen("2026-12-08 09:40", 16.5, "2026-12-08 13:05", 17.27),
            pen("2026-12-08 13:05", 17.27, "2026-12-08 13:35", 16.91),
            pen("2026-12-08 13:35", 16.91, "2026-12-08 14:50", 17.1),
        ]
    );
    let drop = &analysis.bis[analysis.bis.len() - 4];
    assert!(drop.strong_reversal);
}

// 用户 2026-12-08（网宿科技 30 分画图导出 MB1、MZ1）：末笔 18.26 → 16.50 和三笔重叠的中枢候选都要画出来。
#[test]
fn wangsu_30m_shows_the_last_pen_and_the_forming_zone_it_completes() {
    let bars = read_frozen_bars(
        include_str!("../fixtures/sz300017_30m_qfq_20261208.csv"),
        Freq::F30,
        FrozenBarIds::RowIndex,
    );
    let analysis = analyze_bars(bars).unwrap();
    let all = pens(&analysis);
    assert_eq!(
        all[all.len() - 3..],
        [
            pen("2026-12-01 10:30", 17.0, "2026-12-01 15:00", 16.33),
            pen("2026-12-01 15:00", 16.33, "2026-12-03 10:00", 18.26),
            pen("2026-12-03 10:00", 18.26, "2026-12-08 10:00", 16.5),
        ]
    );
    assert!(analysis.bis.last().unwrap().confirmed_at.is_none());

    let formed = analysis.zones.last().unwrap();
    assert_eq!((formed.low, formed.high), (15.28, 16.0));

    assert_eq!(analysis.forming_zones.len(), 1);
    let forming = &analysis.forming_zones[0];
    let time = |dt: chrono::DateTime<Utc>| dt.format("%Y-%m-%d %H:%M").to_string();
    assert_eq!((forming.low, forming.high), (16.5, 17.0));
    assert_eq!(time(forming.start_time), "2026-12-01 10:30");
    assert_eq!(time(forming.end_time), "2026-12-08 10:00");
    assert_eq!(forming.lifecycle.state, PenZoneLifecycleState::Forming);
}

// 用户 2026-12-09（上证指数 30 分画图导出 MB1 3455.04 → 3685.62）：3649.47 → 3685.62 去包含后 4 根，
// 越过 3682.58 先按强转画；12-04 11:00 跌破 3649.47，强转笔被破坏，3682.58 → 3649.47 随之作废，
// 3455.04 起的向上笔延伸到 3685.62。
#[test]
fn shanghai_30m_broken_strong_reversal_redraws_one_up_pen() {
    let bars = read_frozen_bars(
        include_str!("../fixtures/sh000001_30m_20261209.csv"),
        Freq::F30,
        FrozenBarIds::RowIndex,
    );
    let analysis = analyze_bars(bars).unwrap();
    let all = pens(&analysis);
    let start = all
        .iter()
        .position(|pen| pen.0 == "2026-11-26 14:30")
        .expect("pen from 3455.04");
    assert_eq!(
        all[start],
        pen("2026-11-26 14:30", 3455.04, "2026-12-04 10:00", 3685.62)
    );
    assert_eq!(all[start + 1].0, "2026-12-04 10:00");
}
