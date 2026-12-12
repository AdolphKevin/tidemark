//! 拓维信息 30 分钟（2026-12-12）。取 10-12 起的前复权行情，按时间定位原图 B33、B35、B37。
use super::*;

const FIRST: &str = "2026-11-26 10:00";
const SECOND: &str = "2026-12-04 10:00";
const SECOND_LIKE: &str = "2026-12-08 10:00";

fn view(until: &str, mirror: bool) -> Value {
    let mut bars: Vec<Row> =
        serde_json::from_str(include_str!("fixtures/sz002261_30m_20261211.json")).unwrap();
    if mirror {
        for Row(_, open, high, low, close, _) in &mut bars {
            (*open, *high, *low, *close) = (60.0 - *open, 60.0 - *low, 60.0 - *high, 60.0 - *close);
        }
    }
    let input = serde_json::from_value(json!({
        "symbol": "sz002261", "name": "拓维信息", "precision": 2,
        "computed_at": until, "market_time": until, "levels": {"30m": {"bars": bars}}
    }))
    .unwrap();
    let mut result = build_view(input).unwrap();
    let level = result["levels"]["30m"].take();
    assert!(level["error"].is_null(), "{}", level["error"]);
    level
}

fn at<'a>(level: &'a Value, time: &str) -> Vec<&'a Value> {
    level["points"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|p| p["t"] == time && p["view"] == "decompose")
        .collect()
}

#[test]
fn first_buy_after_third_sell_seeds_second_and_second_like() {
    let level = view("2026-12-11 15:00", false);
    let first = at(&level, FIRST);
    assert_eq!(first.len(), 1);
    assert_eq!(first[0]["kind"], "buy1");
    assert_eq!(first[0]["price"], 18.54);
    assert_eq!(first[0]["confirmed_at"], "2026-12-02 10:30");

    let pair = at(&level, SECOND);
    assert_eq!(pair.len(), 2, "B35 二买和三买应同时保留");
    for (point, kind, other) in [(pair[0], "buy2", "buy3"), (pair[1], "buy3", "buy2")] {
        assert_eq!(point["kind"], kind);
        assert_eq!(point["with"], json!([other]));
        assert_eq!(point["price"], 29.91);
        assert_eq!(point["zone"], first[0]["zone"]);
        assert_eq!(point["confirmed_at"], "2026-12-04 15:00");
    }
    let like = at(&level, SECOND_LIKE);
    assert_eq!(like.len(), 1);
    assert_eq!(like[0]["kind"], "buy2_like");
    assert_eq!(like[0]["price"], 30.56);
    let zone = level["zones"]
        .as_array()
        .unwrap()
        .iter()
        .find(|z| z["low"] == 30.56 && z["high"] == 32.50)
        .unwrap();
    assert_eq!(like[0]["zone"], zone["id"]);
    assert_eq!(like[0]["confirmed_at"], "2026-12-09 14:30");
}

#[test]
fn confirmation_and_views_stay_separate() {
    let low = view(SECOND, false);
    assert!(at(&low, SECOND).iter().all(|p| p["kind"] != "buy2"));
    let confirmed = view("2026-12-04 15:00", false);
    assert!(
        at(&confirmed, SECOND)
            .iter()
            .any(|p| p["kind"] == "buy2" && p["confirmed_at"].is_string())
    );
    let forming = view(SECOND_LIKE, false);
    assert!(at(&forming, SECOND_LIKE).is_empty());
    let level = view("2026-12-11 15:00", false);
    let points = level["points"].as_array().unwrap();
    assert!(
        points
            .iter()
            .any(|p| p["view"] == "maintain" && p["t"] == FIRST && p["kind"] == "buy1")
    );
    assert!(
        !points
            .iter()
            .any(|p| p["view"] == "maintain" && (p["t"] == SECOND || p["t"] == SECOND_LIKE))
    );
}

#[test]
fn first_sell_after_third_buy_seeds_second_sell() {
    let level = view("2026-12-11 15:00", true);
    assert_eq!(at(&level, FIRST)[0]["kind"], "sell1");
    let pair = at(&level, SECOND);
    assert_eq!(pair.len(), 2);
    assert_eq!(pair[0]["kind"], "sell2");
    assert_eq!(pair[1]["kind"], "sell3");
    assert_eq!(pair[0]["with"], json!(["sell3"]));
    assert_eq!(pair[1]["with"], json!(["sell2"]));
}
