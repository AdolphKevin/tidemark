use std::sync::Arc;

use chrono::{TimeZone, Utc};
use czsc_core::analyze::structure::derive_structure_analysis;
use czsc_core::objects::bar::NewBarBuilder;
use czsc_core::objects::bi::{BI, BIBuilder};
use czsc_core::objects::direction::Direction;
use czsc_core::objects::freq::Freq;
use czsc_core::objects::fx::{FX, FXBuilder};
use czsc_core::objects::mark::Mark;
use czsc_core::objects::structure::{PenZoneDirection, PenZoneLifecycleState, ThirdPointState};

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
