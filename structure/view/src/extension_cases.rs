//! 由结构窗口的输入跑到整张图的输出。网宿科技 30 分钟，用户 2026-12-12，样例 M17。
use super::*;

fn wangsu() -> Vec<Row> {
    include_str!("../../czsc-core/tests/fixtures/sz300017_30m_qfq_20261208.csv")
        .lines()
        .skip(1)
        .map(|line| {
            let fields: Vec<_> = line.split(',').collect();
            let number = |i: usize| fields[i].parse().unwrap();
            Row(
                fields[0][..16].into(),
                number(2),
                number(4),
                number(5),
                number(3),
                number(6),
            )
        })
        .collect()
}

fn level(rows: &[Row], symbol: &str, until: &str) -> Value {
    let view = build_view(
        serde_json::from_value(json!({
            "symbol": symbol, "name": "网宿科技", "precision": 2,
            "computed_at": until, "market_time": until, "levels": {"30m": {"bars": rows}}
        }))
        .unwrap(),
    )
    .unwrap();
    let level = &view["levels"]["30m"];
    assert!(level["error"].is_null(), "{}", level["error"]);
    assert_eq!(level["zones"][3]["low"], 15.28);
    assert_eq!(level["zones"][3]["high"], 16.0);
    level.clone()
}

fn extensions(level: &Value) -> Vec<&Value> {
    level["points"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|p| p["kind"] == "buy_ext" && p["zone"] == level["zones"][3]["id"])
        .collect()
}

#[test]
fn first_lower_rail_touch_after_exit_and_failed_rebound() {
    let bars = wangsu();
    let before = level(&bars, "sz300017", "2026-11-13 14:00");
    assert!(
        extensions(&before).is_empty(),
        "B35 在向上离开前，B37 只到上轨附近"
    );
    let touch = level(&bars, "sz300017", "2026-11-13 14:30");
    let pending = extensions(&touch);
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0]["price"], 15.28);
    assert!(pending[0]["confirmed_at"].is_null());
    assert!(pending[0]["extension"]["rebound"].is_null());

    let full = level(&bars, "sz300017", "2026-12-08 15:00");
    let points = extensions(&full);
    assert_eq!(points.len(), 1);
    let buy = points[0];
    assert_eq!(buy["price"], 14.90);
    assert_eq!(buy["t"], "2026-11-16 10:30");
    assert!(buy["confirmed_at"].is_string());
    assert_eq!(buy["extension"]["first_touch"], "2026-11-13 14:30");
    assert_eq!(buy["extension"]["floor"], 14.43);
    assert_eq!(buy["extension"]["prior_high"], 16.05);
    assert_eq!(buy["extension"]["rebound"], "below_upper");
    assert!(
        full["points"]
            .as_array()
            .unwrap()
            .iter()
            .any(|p| p["kind"] == "sell2"
                && p["zone"] == buy["zone"]
                && p["view"] == "decompose"
                && p["t"] == "2026-11-17 10:00"
                && p["price"] == 15.69
                && p["confirmed_at"].is_string())
    );
}

#[test]
fn decline_uses_previous_trading_close_and_the_board_tick() {
    // 保持进入和离开不变，改成 11-12 当天第一根直接回踩。
    for (symbol, previous, low, count) in [
        ("sz300017", 16.10, 14.50, 1),
        ("sz300017", 16.10, 14.49, 0), // 恰好 10%
        ("sz300017", 16.10, 14.48, 0),
        ("sz000001", 16.11, 14.50, 0), // 主板跌停价舍入到分
        ("sz300017", 16.11, 14.50, 1),
    ] {
        let mut rows = wangsu();
        rows.iter_mut()
            .find(|r| r.0 == "2026-11-11 15:00")
            .unwrap()
            .4 = previous;
        let bar = rows.iter_mut().find(|r| r.0 == "2026-11-12 10:00").unwrap();
        bar.3 = low;
        bar.4 = low;
        let result = level(&rows, symbol, "2026-11-12 10:00");
        assert_eq!(result["pens"][38]["to"]["price"], low);
        assert_eq!(
            extensions(&result).len(),
            count,
            "{symbol} {previous} → {low}"
        );
    }
}

#[test]
fn broken_floor_cannot_move_the_buy_to_a_later_attempt() {
    let mut rows = wangsu();
    rows.iter_mut()
        .find(|r| r.0 == "2026-11-16 10:30")
        .unwrap()
        .3 = 14.42;
    let full = level(&rows, "sz300017", "2026-12-08 15:00");
    assert!(extensions(&full).is_empty());
}

#[test]
fn rebound_uses_the_formation_high_and_breakout_strength() {
    for (high, close, state) in [
        (16.02, 16.01, "above_upper"),
        (16.35, 16.30, "test_high"),
        (16.71, 16.70, "strong_breakout"),
    ] {
        let mut rows = wangsu();
        let bar = rows.iter_mut().find(|r| r.0 == "2026-11-17 10:00").unwrap();
        bar.2 = high;
        bar.4 = close;
        let result = level(&rows, "sz300017", "2026-11-17 10:00");
        let buy = extensions(&result)[0];
        assert_eq!(buy["extension"]["rebound"], state);
        assert!(
            !result["points"]
                .as_array()
                .unwrap()
                .iter()
                .any(|p| p["kind"] == "sell2"
                    && p["t"] == "2026-11-17 10:00"
                    && p["zone"] == buy["zone"])
        );
    }
}
