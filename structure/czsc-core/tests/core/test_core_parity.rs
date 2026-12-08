//! Rust port of chan-product's test_core_parity.py and its frozen seed42 baseline.

use serde::Deserialize;

use super::{FrozenBarIds, read_frozen_bars};
use crate::analyze::compatibility::LegacyCzsc;
use crate::objects::freq::Freq;

#[derive(Deserialize)]
struct Snapshot {
    bars_count: usize,
    fx_list_count: usize,
    bi_list_count: usize,
    fx_marks: Vec<String>,
    bi_directions: Vec<String>,
    bi_lengths: Vec<usize>,
}

fn fixture() -> (LegacyCzsc, Snapshot) {
    let snapshot: Snapshot =
        serde_json::from_str(include_str!("../snapshots/core_parity_seed42.json")).unwrap();
    let bars = read_frozen_bars(
        include_str!("../fixtures/mock_000001_30m_seed42_20240101_20240301.csv"),
        Freq::F30,
        FrozenBarIds::Zero,
    );
    assert_eq!(bars.len(), snapshot.bars_count);
    // The original snapshot used Python's CZSC(bars) with its legacy defaults.
    (LegacyCzsc::new(bars, 50, 6), snapshot)
}

#[test]
fn test_fx_list_count_matches_baseline() {
    let (analyzer, snapshot) = fixture();
    assert_eq!(analyzer.get_fx_list().len(), snapshot.fx_list_count);
}

#[test]
fn test_bi_list_count_matches_baseline() {
    let (analyzer, snapshot) = fixture();
    assert_eq!(analyzer.bi_list.len(), snapshot.bi_list_count);
}

#[test]
fn test_fx_marks_sequence_matches_baseline() {
    let (analyzer, snapshot) = fixture();
    let actual = analyzer
        .get_fx_list()
        .iter()
        .map(|fx| fx.mark.to_string())
        .collect::<Vec<_>>();
    assert_eq!(actual, snapshot.fx_marks);
}

#[test]
fn test_bi_directions_sequence_matches_baseline() {
    let (analyzer, snapshot) = fixture();
    let actual = analyzer
        .bi_list
        .iter()
        .map(|bi| bi.direction.to_string())
        .collect::<Vec<_>>();
    assert_eq!(actual, snapshot.bi_directions);
}

#[test]
fn test_bi_lengths_sequence_matches_baseline() {
    let (analyzer, snapshot) = fixture();
    let actual = analyzer
        .bi_list
        .iter()
        .map(|bi| bi.get_length())
        .collect::<Vec<_>>();
    assert_eq!(actual, snapshot.bi_lengths);
}
