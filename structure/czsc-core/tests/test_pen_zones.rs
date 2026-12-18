use std::sync::Arc;

use chrono::{TimeZone, Utc};
use czsc_core::analyze::structure::derive_structure_analysis;
use czsc_core::objects::bar::NewBarBuilder;
use czsc_core::objects::bi::{BI, BIBuilder};
use czsc_core::objects::direction::Direction;
use czsc_core::objects::freq::Freq;
use czsc_core::objects::fx::{FX, FXBuilder};
use czsc_core::objects::mark::Mark;
use czsc_core::objects::structure::{
    PenZoneDirection, PenZoneLifecycleState, PenZoneMaintenanceExit, ThirdPointKind,
    ThirdPointState,
};

fn fractal(position: usize, mark: Mark, value: f64) -> FX {
    let (high, low) = if mark == Mark::G {
        (value, value - 0.01)
    } else {
        (value + 0.01, value)
    };
    FXBuilder::default()
        .symbol(Arc::<str>::from("fixture"))
        .dt(Utc.timestamp_opt(position as i64 + 1, 0).unwrap())
        .mark(mark)
        .high(high)
        .low(low)
        .fx(value)
        .elements(Vec::new())
        .build()
        .unwrap()
}

fn connected(values: &[f64]) -> Vec<BI> {
    values
        .windows(2)
        .enumerate()
        .map(|(index, pair)| {
            let direction = if pair[1] > pair[0] {
                Direction::Up
            } else {
                Direction::Down
            };
            let (mark_a, mark_b) = if direction == Direction::Up {
                (Mark::D, Mark::G)
            } else {
                (Mark::G, Mark::D)
            };
            let fx_a = fractal(index, mark_a, pair[0]);
            let fx_b = fractal(index + 1, mark_b, pair[1]);
            let bar = NewBarBuilder::default()
                .symbol(Arc::<str>::from("fixture"))
                .dt(Utc.timestamp_opt(index as i64 + 1, 0).unwrap())
                .freq(Freq::F1)
                .id(index as i32)
                .open((pair[0] + pair[1]) / 2.0)
                .close((pair[0] + pair[1]) / 2.0)
                .high(pair[0].max(pair[1]))
                .low(pair[0].min(pair[1]))
                .vol(1.0)
                .amount(1.0)
                .elements(Vec::new())
                .build()
                .unwrap();
            BIBuilder::default()
                .symbol(Arc::<str>::from("fixture"))
                .fx_a(fx_a.clone())
                .fx_b(fx_b.clone())
                .fxs(vec![fx_a, fx_b])
                .direction(direction)
                .bars(vec![bar])
                .build()
                .unwrap()
        })
        .collect()
}

/// 同 `connected`，末笔之外的笔都已被反向笔确认，和实际行情里的笔序列一样。
fn confirmed(values: &[f64]) -> Vec<BI> {
    let mut bis = connected(values);
    let last = bis.len() - 1;
    for (index, bi) in bis.iter_mut().enumerate().take(last) {
        bi.confirmed_at = Some(Utc.timestamp_opt(index as i64 + 3, 0).unwrap());
    }
    bis
}

// Course lesson 06, pp2-4: entry excluded, first completed triple fixes rails.
// User 2026-11-08: a zone forms only with an entry pen and a same-direction exit pen,
// at least three pens between them.
#[test]
fn three_overlapping_pens_fix_the_core_and_a_same_direction_exit_forms_it() {
    for sign in [1.0, -1.0] {
        let without_exit: Vec<_> = [10.0, 16.0, 12.0, 15.0, 11.0]
            .iter()
            .map(|v| sign * v)
            .collect();
        assert!(
            derive_structure_analysis(&connected(&without_exit))
                .unwrap()
                .zones
                .is_empty()
        );
        let values: Vec<_> = [10.0, 16.0, 12.0, 15.0, 11.0, 17.0]
            .iter()
            .map(|v| sign * v)
            .collect();
        let a = derive_structure_analysis(&connected(&values)).unwrap();
        assert_eq!(a.zones.len(), 1);
        let z = &a.zones[0];
        assert_eq!(z.evidence.first_three, [1, 2, 3]);
        assert_eq!(z.evidence.completion_component, 4);
        assert_eq!(
            (z.low, z.high),
            if sign > 0.0 {
                (12.0, 15.0)
            } else {
                (-15.0, -12.0)
            }
        );
        assert_eq!(
            z.evidence.direction,
            if sign > 0.0 {
                PenZoneDirection::Up
            } else {
                PenZoneDirection::Down
            }
        );
    }
}

// User 2026-12-08 (Wangsu 30m MZ1): three overlapping pens without the exit yet are shown
// as a forming candidate; it is not a formed zone. A later triple overlapping that core is
// only its extension (course lesson 07.3) and is not listed again.
#[test]
fn three_overlapping_pens_without_an_exit_are_one_forming_candidate() {
    for sign in [1.0, -1.0] {
        let values: Vec<_> = [10.0, 16.0, 12.0, 15.0, 11.0, 14.5, 11.5]
            .iter()
            .map(|v| sign * v)
            .collect();
        let a = derive_structure_analysis(&connected(&values)).unwrap();
        assert!(a.zones.is_empty());
        assert_eq!(a.forming_zones.len(), 1);
        let z = &a.forming_zones[0];
        assert_eq!(z.lifecycle.state, PenZoneLifecycleState::Forming);
        assert_eq!(z.evidence.first_three, [1, 2, 3]);
        assert_eq!(z.component_end, 5);
        assert_eq!(
            (z.low, z.high),
            if sign > 0.0 {
                (12.0, 15.0)
            } else {
                (-15.0, -12.0)
            }
        );

        let exited: Vec<_> = [10.0, 16.0, 12.0, 15.0, 11.0, 17.0]
            .iter()
            .map(|v| sign * v)
            .collect();
        let formed = derive_structure_analysis(&connected(&exited)).unwrap();
        assert_eq!(formed.zones.len(), 1);
        assert!(formed.forming_zones.is_empty());
    }
}

#[test]
fn equal_turning_prices_are_valid_but_touching_only_is_not_a_core() {
    let equal =
        derive_structure_analysis(&connected(&[10.0, 16.0, 12.0, 16.0, 11.0, 17.0])).unwrap();
    assert_eq!((equal.zones[0].low, equal.zones[0].high), (12.0, 16.0));
    let touch = derive_structure_analysis(&connected(&[10.0, 16.0, 12.0, 18.0, 16.0])).unwrap();
    assert!(touch.zones.is_empty());
}

// Course lesson 12 pp1-3 / knowledge chapter16: first completed retest outside.
#[test]
fn third_point_is_known_on_retest_and_survives_a_later_return() {
    for sign in [1.0, -1.0] {
        let values: Vec<_> = [
            10.0, 16.0, 12.0, 15.0, 11.0, 18.0, 16.0, 17.0, 14.0, 16.0, 13.0,
        ]
        .iter()
        .map(|v| sign * v)
        .collect();
        let bis = connected(&values);
        let prefix = derive_structure_analysis(&bis[..6]).unwrap();
        let event = prefix.zones[0].lifecycle.third_point_attempts[0].clone();
        assert_eq!(event.state, ThirdPointState::Confirmed);
        assert_eq!(
            (
                event.departure_component,
                event.retest_component,
                event.resolution_component
            ),
            (4, 5, Some(5))
        );
        let later = derive_structure_analysis(&bis).unwrap();
        assert_eq!(later.zones[0].lifecycle.third_point_attempts[0], event);
        assert_eq!(
            (later.zones[0].low, later.zones[0].high),
            (prefix.zones[0].low, prefix.zones[0].high)
        );
        assert!(!later.zones[0].extensions.is_empty());
    }
}

#[test]
fn touching_retest_cannot_confirm_a_third_point() {
    let a =
        derive_structure_analysis(&connected(&[10.0, 16.0, 12.0, 15.0, 11.0, 18.0, 15.0])).unwrap();
    assert!(a.zones[0].lifecycle.third_point_attempts.is_empty());
}

#[test]
fn every_published_core_and_event_is_a_stable_prefix() {
    let values = [
        10.0, 16.0, 12.0, 15.0, 11.0, 18.0, 16.0, 19.0, 17.0, 22.0, 18.0, 23.0, 19.0, 20.0, 14.0,
        17.0, 12.0, 15.0, 10.0,
    ];
    let bis = connected(&values);
    let mut previous = Vec::new();
    for n in 4..=bis.len() {
        let a = derive_structure_analysis(&bis[..n]).unwrap();
        let current: Vec<_> = a
            .zones
            .iter()
            .map(|z| (z.index, z.low, z.high, z.evidence.clone()))
            .collect();
        assert!(current.starts_with(&previous));
        for z in &a.zones {
            assert!(z.evidence.completion_time <= bis[n - 1].end_dt());
        }
        previous = current;
    }
}

#[test]
fn native_pen_confirmation_times_propagate_to_zone_and_segment_evidence() {
    let mut bis = connected(&[10.0, 16.0, 12.0, 15.0, 11.0, 18.0, 16.0, 19.0, 17.0]);
    for (i, bi) in bis.iter_mut().enumerate() {
        bi.confirmed_at = Some(Utc.timestamp_opt(100 + i as i64, 0).unwrap());
    }
    let a = derive_structure_analysis(&bis).unwrap();
    // The zone forms when its same-direction exit pen (B4, 11 -> 18) is confirmed.
    assert_eq!(
        a.zones[0].evidence.completion_time,
        bis[4].confirmed_at.unwrap()
    );
    assert_eq!(
        a.zones[0].lifecycle.third_point_attempts[0].resolution_time,
        bis[5].confirmed_at
    );
    for seg in a.segments.finished {
        let c = seg.confirmation.unwrap();
        assert!(c.confirmation_time >= bis[seg.component_end].confirmed_at.unwrap());
    }
}

// User 2026-11-08: entry and exit pens point the same way. A cluster entered upward and
// left downward (Xueren daily 19.42-23.3) is not a zone.
#[test]
fn opposite_direction_exit_does_not_form_a_zone() {
    for sign in [1.0, -1.0] {
        let values: Vec<_> = [10.0, 16.0, 12.0, 15.0, 11.0, 11.5, 8.0, 9.0, 6.0]
            .iter()
            .map(|v| sign * v)
            .collect();
        assert!(
            derive_structure_analysis(&connected(&values))
                .unwrap()
                .zones
                .is_empty()
        );
    }
}

// User correction 2026-12-10 (supersedes the 2026-11-08 WuXi AppTec daily reading):
// P5 enters the detached core of P6–P8 in the opposite direction. P8 reaches the old
// core, but the new core replaces the pending P0 candidate. P9 exits the new zone.
#[test]
fn detached_opposite_core_replaces_pending_zone_even_when_a_pen_returns() {
    for sign in [1.0, -1.0] {
        let values: Vec<_> = [
            10.0, 20.0, 14.0, 22.0, 16.0, 21.0, 13.0, 15.0, 12.0, 18.0, 11.0, 23.0,
        ]
        .iter()
        .map(|v| sign * v)
        .collect();
        let a = derive_structure_analysis(&connected(&values)).unwrap();
        assert_eq!(a.zones.len(), 1);
        let z = &a.zones[0];
        assert_eq!(z.evidence.entry_component, 5);
        assert_eq!(z.evidence.first_three, [6, 7, 8]);
        assert_eq!(z.evidence.exit_component, Some(9));
        assert_eq!(z.evidence.completion_component, 9);
        assert_eq!(
            (z.low, z.high),
            if sign > 0.0 {
                (13.0, 15.0)
            } else {
                (-15.0, -13.0)
            }
        );
        assert_eq!(
            z.evidence.direction,
            if sign > 0.0 {
                PenZoneDirection::Down
            } else {
                PenZoneDirection::Up
            }
        );
    }
}

// 用户 2026-12-11（拓维信息 5 分，按 N 标出的 B28–B32 与 Z2 31.56–32.20）：同级别分解先按定义
// 分出中枢，35.10→31.22 进、三笔、32.23→29.35 出正好 5 笔，是下跌中枢，和 Z2 重叠也立；
// “中枢重叠，就是中枢维持”，Z2 继续维持。前面的 19.89–20.27 与 Z2 不重叠，是分解的走势。
#[test]
fn reverse_entry_five_pens_form_a_zone_on_the_previous_core_and_the_previous_zone_is_maintained() {
    let values = [
        23.87, 24.6, 20.32, 22.02, 18.58, 20.27, 19.89, 21.03, 18.54, 20.0, 19.48, 30.28, 28.87,
        32.5, 31.56, 32.2, 29.91, 32.1, 30.91, 33.81, 31.1, 33.38, 30.56, 35.22, 33.65, 36.62,
        33.72, 35.1, 31.22, 33.0, 31.58, 32.23, 29.35,
    ];
    let a = derive_structure_analysis(&confirmed(&values)).unwrap();
    assert_eq!(a.zones.len(), 3);

    let first = &a.zones[0];
    assert_eq!((first.low, first.high), (19.89, 20.27));
    assert!(first.maintenance.is_none());

    let z2 = &a.zones[1];
    assert_eq!((z2.low, z2.high), (31.56, 32.2));
    assert_eq!(z2.evidence.direction, PenZoneDirection::Up);
    // Z2 此前出过三买 33.65（B24），35.10→31.22 又跌回核心。用户说 Z2 继续维持时图上标着这个
    // 失效的三买；“三类点之后回到核心算延伸、仍可转入维持”是 Claude 的读法，待用户确认。
    let third_buys: Vec<_> = z2
        .lifecycle
        .third_point_attempts
        .iter()
        .map(|attempt| (attempt.kind, attempt.retest_component))
        .collect();
    assert_eq!(third_buys, [(ThirdPointKind::ThirdBuy, 23)]);
    let maintained = z2.maintenance.as_ref().expect("Z2 继续维持");
    assert_eq!(maintained.to, None);

    let down = &a.zones[2];
    assert_eq!((down.low, down.high), (31.58, 32.23));
    assert_eq!(down.evidence.direction, PenZoneDirection::Down);
    assert_eq!(down.evidence.entry_component, 27);
    assert_eq!(down.evidence.first_three, [28, 29, 30]);
    assert_eq!(down.evidence.exit_component, Some(31));
    assert!(down.maintenance.is_none());
}

// 用户 2026-12-11（网宿科技 30 分）：“连续的中枢重叠，才是中枢维持，网宿当 Z3 中枢出现后，后面的
// 中枢维持就不是看 MZ4 了，而是看 Z3”。17.49→14.57 进、三笔重叠出 14.91–16.32、16.41→14.31 出，
// 是 MZ4 14.36–15.22 之后的 Z3；MZ2 15.28–16.00 成立时与 Z3 重叠，维持看 Z3，MZ4 的维持已经结束。
#[test]
fn maintenance_moves_to_the_zone_the_new_zone_overlaps_once_the_old_one_has_left() {
    let values = [
        14.67, 12.97, 15.23, 12.58, 13.3, 11.96, 12.77, 11.88, 14.22, 13.67, 16.55, 14.36, 15.22,
        14.24, 17.49, 14.57, 16.32, 14.91, 16.62, 15.83, 16.41, 14.31, 15.43, 14.35, 16.38, 14.56,
        15.18, 13.31, 14.37, 12.71, 16.05, 15.28, 16.0, 14.43, 15.44, 14.52, 16.73, 15.94, 16.72,
        14.9, 15.69, 13.08, 14.8, 13.28, 17.0, 16.33, 18.26, 16.5, 17.92,
    ];
    let a = derive_structure_analysis(&confirmed(&values)).unwrap();
    let cores: Vec<_> = a.zones.iter().map(|zone| (zone.low, zone.high)).collect();
    assert_eq!(
        cores,
        [(12.58, 12.77), (14.36, 15.22), (14.91, 16.32), (15.28, 16.0)]
    );

    let z3 = &a.zones[2];
    assert_eq!(z3.evidence.direction, PenZoneDirection::Down);
    assert_eq!(z3.evidence.entry_component, 14);
    assert_eq!(z3.evidence.exit_component, Some(20));

    // MZ2 由 14.52→16.73（第 36 笔）出中枢成立。
    let mz2 = &a.zones[3];
    assert_eq!(mz2.evidence.exit_component, Some(35));
    let mz2_formed = a.bis[35].fx_b.dt;

    let mz4 = a.zones[1].maintenance.as_ref().expect("Z3 与 MZ4 重叠");
    assert!(mz4.to.is_some_and(|to| to <= mz2_formed));
    // 用户 2026-12-10：出了第一个三类点就离开。12.71→16.05 离开 MZ4，16.05→15.28（第 31 笔）
    // 回踩不回上沿 15.22。MZ4 的维持具体在这里结束是 Claude 按这条规则读的，待用户确认。
    assert_eq!(mz4.to, Some(a.bis[30].fx_b.dt));
    assert_eq!(mz4.reason, Some(PenZoneMaintenanceExit::ThirdPoint));
    let z3_maintained = z3.maintenance.as_ref().expect("MZ2 与 Z3 重叠");
    assert_eq!(z3_maintained.from, mz2_formed);
    assert!(mz2.maintenance.is_none());
}

// 用户 2026-12-10：候选没有离开段、后面又形成了反向的新核心，旧候选不是中枢。2026-12-11 允许
// 与末中枢反向、核心重叠的候选之后，它的反向新核心与末中枢同向，自己不一定能列为候选，
// 旧候选照样要被推翻（Codex 复核给出的反例）。
// 20→10 进、10→14、14→12、12→20 重叠出 12–14，20→5 出：下跌中枢。5→16 向上进入，16→13、13→16、
// 16→8 重叠出 13–16，没有向上离开；16→8 向下进入，8→14、14→9、9→11 重叠出 9–11，与 13–16 分开。
// 之后 7→19 越过 16，也不能把 13–16 立成中枢。
#[test]
fn detached_reverse_core_drops_a_pending_candidate_even_when_it_is_not_listed_itself() {
    let values = [
        20.0, 10.0, 14.0, 12.0, 20.0, 5.0, 16.0, 13.0, 16.0, 8.0, 14.0, 9.0, 11.0, 7.0, 19.0,
    ];
    let cores = |zones: &[czsc_core::objects::structure::PenZone]| -> Vec<(f64, f64)> {
        zones.iter().map(|zone| (zone.low, zone.high)).collect()
    };

    let before = derive_structure_analysis(&connected(&values[..10])).unwrap();
    assert_eq!(cores(&before.zones), [(12.0, 14.0)]);
    assert_eq!(cores(&before.forming_zones), [(13.0, 16.0)]);

    let replaced = derive_structure_analysis(&connected(&values[..13])).unwrap();
    assert_eq!(cores(&replaced.zones), [(12.0, 14.0)]);
    assert!(!cores(&replaced.forming_zones).contains(&(13.0, 16.0)));

    let after = derive_structure_analysis(&connected(&values)).unwrap();
    assert_eq!(cores(&after.zones), [(12.0, 14.0)]);
}

// 春秋电子 30 分钟（2026-12-18），从 B32 开始。B40 先与 B38、B39 重叠出
// 10.59–11.00，再越过 B37 起点 11.89 和原候选最高点 11.96。逐次延伸和直接
// 计算到最后都不能重新立出原 Z4，B40 仍能作为下一组的进入笔。下跌方向对称。
#[test]
fn extending_the_third_pen_cannot_restore_a_replaced_candidate() {
    for sign in [1.0, -1.0] {
        let analyze = |end, tail: &[f64]| {
            let mut values = vec![
                9.84, 11.25, 10.04, 11.96, 11.24, 11.89, 10.45, 11.0, 10.59, end,
            ];
            values.extend_from_slice(tail);
            values.iter_mut().for_each(|p| *p *= sign);
            derive_structure_analysis(&confirmed(&values)).unwrap()
        };
        for end in [11.83, 11.89] {
            let a = analyze(end, &[]);
            assert!(a.zones.is_empty());
            assert_eq!(a.forming_zones.len(), 1);
            assert_eq!(a.forming_zones[0].evidence.entry_component, 5);
        }
        for end in [11.90, 11.96, 12.60, 13.83] {
            let a = analyze(end, &[]);
            assert!(a.zones.is_empty(), "end={end}, sign={sign}");
            assert!(a.forming_zones.is_empty(), "end={end}, sign={sign}");
        }
        let a = analyze(13.83, &[12.43, 13.96, 12.49]);
        assert!(a.zones.is_empty());
        assert_eq!(a.forming_zones.len(), 1);
        assert_eq!(a.forming_zones[0].evidence.entry_component, 8);
        assert_eq!(a.forming_zones[0].evidence.first_three, [9, 10, 11]);
    }
}

#[test]
fn only_a_detached_overlap_with_an_intact_entry_can_replace_a_candidate() {
    // B38 刚碰到原下沿时两个区间相交，B40 仍能完成原中枢。
    let touching = [
        9.84, 11.25, 10.04, 11.96, 11.24, 11.89, 10.45, 11.24, 10.59, 13.83,
    ];
    let a = derive_structure_analysis(&confirmed(&touching)).unwrap();
    assert_eq!(a.zones.len(), 1);
    assert_eq!(a.zones[0].evidence.entry_component, 0);
    assert_eq!(a.zones[0].evidence.exit_component, Some(8));

    // 尾部 12.5→11.5 向下进入，第一笔到 13 已过 12.5。
    // 后三笔虽重叠在 11.6–11.9，也不能推翻 12–15。
    let broken = [10.0, 15.0, 12.0, 16.0, 11.0, 12.5, 11.5, 13.0, 11.6, 11.9];
    let a = derive_structure_analysis(&confirmed(&broken)).unwrap();
    assert!(a.zones.is_empty());
    assert_eq!(a.forming_zones.len(), 1);
    assert_eq!(a.forming_zones[0].evidence.entry_component, 0);
}

// 春秋电子日线 Z19 的第一种划分仍成立。B136 是三卖，B137 是三卖后的离开笔。
#[test]
fn chunqiu_daily_keeps_the_first_zone_and_its_third_sell() {
    let values = [32.32, 22.22, 30.49, 16.42, 22.42, 16.80, 20.99, 10.69];
    let a = derive_structure_analysis(&confirmed(&values)).unwrap();
    assert_eq!(a.zones.len(), 1);
    let z = &a.zones[0];
    assert_eq!((z.low, z.high), (22.22, 22.42));
    assert_eq!(z.evidence.first_three, [1, 2, 3]);
    assert_eq!(
        z.lifecycle.termination_type,
        Some(ThirdPointKind::ThirdSell)
    );
    assert_eq!(z.lifecycle.retest_component, Some(5));
}

// 用户 2026-12-11（瑞芯微日线，Z12、Z13、Z14 连着重叠，程序标 Z13 维持中）：“不能简单的理解成‘新中枢
// 只要还和原来维持的中枢重叠，就继续看原来那个，不重叠了才换’，而是要看从这一整段的走势来看。如果是
// 上涨走势，那就是看最开始那个上涨中枢的维持。如果是下跌走势，那就是看最开始那个下跌中枢的维持。”
// 248.14→144.61 下跌，中枢 Z11 182.34–191.43。144.61 起：Z12 169.02–187.79（上涨）、Z13 176.75–210.94
// （下跌，228.74→159.34 出）、Z14 180.10–217.68（上涨，180.10→244.80 出）。159.34 没有跌破 144.61，
// 244.80 过了 232.53：整段是上涨走势，Z12 维持中；Z13、Z14 在 Z12 的维持里，不另记；Z11 的维持在 Z13
// 成立时结束。用是否越过前高、前低来判整段走势的方向，是 Claude 的读法。
#[test]
fn maintenance_stays_on_the_first_zone_in_the_direction_of_the_whole_walk() {
    let values = [
        81.12, 48.17, 71.54, 56.87, 111.35, 80.38, 95.5, 72.84, 81.04, 64.19, 78.44, 66.03,
        84.42, 71.21, 83.77, 51.99, 69.73, 57.6, 86.15, 77.96, 152.54, 123.3, 180.74,
        131.85, 159.38, 98.15, 155.01, 95.72, 118.46, 62.29, 86.38, 71.17, 110.59, 83.22,
        106.82, 58.32, 69.04, 61.74, 85.45, 66.33, 90.16, 78.03, 86.2, 70.66, 103.75, 67.79,
        87.3, 73.18, 80.24, 69.87, 81.34, 61.5, 66.65, 59.02, 71.5, 62.09, 67.66, 39.23,
        55.91, 46.23, 59.12, 51.44, 57.41, 54.43, 60.59, 54.69, 68.45, 48.04, 95.35, 83.92,
        93.95, 77.84, 120.37, 95.24, 197.63, 121.4, 172.99, 138.41, 168.07, 154.88, 248.14,
        182.34, 198.32, 163.77, 191.43, 171.42, 208.26, 176.18, 186.5, 144.61, 187.79,
        169.02, 212.66, 157.27, 232.53, 176.75, 219.31, 170.88, 210.94, 175.6, 228.74,
        159.34, 217.68, 174.0, 237.37, 180.1, 244.8,
    ];
    let a = derive_structure_analysis(&confirmed(&values)).unwrap();
    let [z11, z12, z13, z14] = &a.zones[a.zones.len() - 4..] else {
        panic!("瑞芯微日线至少有四个中枢");
    };
    let cores = [z11, z12, z13, z14].map(|zone| (zone.evidence.direction, zone.low, zone.high));
    assert_eq!(
        cores,
        [
            (PenZoneDirection::Down, 182.34, 191.43),
            (PenZoneDirection::Up, 169.02, 187.79),
            (PenZoneDirection::Down, 176.75, 210.94),
            (PenZoneDirection::Up, 180.1, 217.68),
        ]
    );

    // Z13 由 228.74→159.34（第 101 笔）出中枢成立，Z14 由 180.10→244.80（第 106 笔）。
    assert_eq!(z13.evidence.exit_component, Some(100));
    assert_eq!(z14.evidence.exit_component, Some(105));
    let z13_formed = a.bis[100].fx_b.dt;

    let down_walk = z11.maintenance.as_ref().expect("Z12 与 Z11 重叠");
    assert_eq!(down_walk.to, Some(z13_formed));
    assert_eq!(down_walk.reason, Some(PenZoneMaintenanceExit::NewZone));

    let up_walk = z12.maintenance.as_ref().expect("Z13 与 Z12 重叠");
    assert_eq!(up_walk.from, z13_formed);
    assert_eq!(up_walk.to, None);
    assert!(z13.maintenance.is_none());
    assert!(z14.maintenance.is_none());
}

// 用户 2026-12-11 指着瑞芯微 30 分的“趋势上 2 枢”问是谁教的这样画。159.34→205.60 进入，三笔重叠出
// Z3 192.57–205.60，174.16→221.38 向上出，221.38→208.29 是三买。之后 237.37→180.70 跌回并跌穿 Z3 的核心：
// 221.38→208.29、208.29→237.37、237.37→180.70 这三笔不是更高的第二个上涨中枢（原来立成 208.29–221.38，
// 和 Z3 一起标成趋势），是 Z3 还在延伸。243.00→218.05、218.05→244.00、244.00→206.71 三笔没有回到 Z3，
// 是新的候选 218.05–243.00。“构件回到前一个中枢的核心就不立”是 Claude 按现行读法补的检查。
#[test]
fn same_direction_core_whose_pens_return_to_the_previous_core_is_not_a_second_trend_zone() {
    let values = [
        214.72, 188.91, 231.89, 176.78, 196.52, 180.01, 208.0, 195.56, 219.19, 170.99,
        210.94, 175.6, 181.61, 176.01, 228.47, 207.53, 218.5, 188.38, 203.15, 159.34, 205.6,
        190.81, 217.33, 192.57, 209.39, 174.16, 221.38, 208.29, 237.37, 180.7, 214.81,
        188.2, 243.0, 218.05, 244.0, 206.71,
    ];
    let a = derive_structure_analysis(&confirmed(&values)).unwrap();
    let cores: Vec<_> = a.zones.iter().map(|zone| (zone.low, zone.high)).collect();
    assert!(!cores.contains(&(208.29, 221.38)));

    let z3 = a.zones.last().unwrap();
    assert_eq!((z3.low, z3.high), (192.57, 205.6));
    assert_eq!(z3.evidence.entry_component, 19);
    assert_eq!(z3.evidence.exit_component, Some(25));

    let forming: Vec<_> = a
        .forming_zones
        .iter()
        .map(|zone| (zone.low, zone.high, zone.evidence.entry_component))
        .collect();
    assert!(forming.contains(&(218.05, 243.0, 31)));
}

// 同上（Claude 的读法）：候选等待出中枢期间，任何一笔回到前一个中枢的核心，候选就作废，不管这一笔碰不碰
// 候选自己的核心。80→110 进、110→100、100→108、108→101 重叠出 101–108，101→130 出，130→118 是三买。
// 130→118、118→133、133→120 重叠出候选 120–130；126→112 离开候选但没碰 101–108，112→116 两边都不碰，
// 116→105 回到 101–108：候选作废。之后 105→140 越过 133，也不把 120–130 立成第二个上涨中枢。
// （118→133 过了 130，130→118 起头的反向一组不立候选，这里只剩同向的这一个。）
#[test]
fn pending_same_direction_candidate_is_dropped_when_a_later_pen_returns_to_the_previous_core() {
    let values = [
        80.0, 110.0, 100.0, 108.0, 101.0, 130.0, 118.0, 133.0, 120.0, 126.0, 112.0, 116.0, 105.0,
        140.0,
    ];
    let cores = |zones: &[czsc_core::objects::structure::PenZone]| -> Vec<(f64, f64)> {
        zones.iter().map(|zone| (zone.low, zone.high)).collect()
    };

    let pending = derive_structure_analysis(&confirmed(&values[..12])).unwrap();
    assert_eq!(cores(&pending.zones), [(101.0, 108.0)]);
    assert_eq!(cores(&pending.forming_zones), [(120.0, 130.0)]);

    let returned = derive_structure_analysis(&confirmed(&values[..13])).unwrap();
    assert_eq!(cores(&returned.zones), [(101.0, 108.0)]);
    assert!(!cores(&returned.forming_zones).contains(&(120.0, 130.0)));

    let after = derive_structure_analysis(&confirmed(&values)).unwrap();
    assert_eq!(cores(&after.zones), [(101.0, 108.0)]);
}
