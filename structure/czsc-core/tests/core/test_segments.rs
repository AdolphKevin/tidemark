use crate::analyze::segments::{
    SegmentError, classify_segment_turn, derive_confirmed_turns,
    derive_line_segments_from_endpoints, standardize_feature_sequence,
};
use crate::objects::segment::{SegmentConfirmationKind, SegmentEndpoint, SegmentEndpointMark};
use chrono::{TimeZone, Utc};
use serde::Deserialize;

#[derive(Debug, Deserialize)]
struct LessonFixture {
    schema: String,
    version: usize,
    source: LessonSource,
    cases: Vec<LessonCase>,
}

#[derive(Debug, Deserialize)]
struct LessonSource {
    page_id: String,
    document: String,
}

#[derive(Debug, Deserialize)]
struct LessonCase {
    id: String,
    question_image: String,
    answer_image: String,
    panel: String,
    pixel_y: Vec<f64>,
    expected_finished_endpoints: Vec<usize>,
}

fn endpoint(position: usize, value: f64, mark: SegmentEndpointMark) -> SegmentEndpoint {
    SegmentEndpoint::from_parts(
        position,
        Utc.timestamp_opt(position as i64 + 1, 0).unwrap(),
        value,
        mark,
    )
    .unwrap()
}

fn alternating(values: &[f64], first_mark: SegmentEndpointMark) -> Vec<SegmentEndpoint> {
    values
        .iter()
        .enumerate()
        .map(|(position, value)| {
            let mark = if position % 2 == 0 {
                first_mark
            } else {
                match first_mark {
                    SegmentEndpointMark::Bottom => SegmentEndpointMark::Top,
                    SegmentEndpointMark::Top => SegmentEndpointMark::Bottom,
                }
            };
            endpoint(position, *value, mark)
        })
        .collect()
}

fn lesson_fixture() -> LessonFixture {
    serde_json::from_str(include_str!("../fixtures/segment_lesson_cases.json"))
        .expect("the digitized segment lesson fixture must be valid")
}

fn finished_endpoint_positions(points: &[SegmentEndpoint]) -> Vec<usize> {
    let analysis = derive_line_segments_from_endpoints(points).unwrap();
    let Some(first) = analysis.finished.first() else {
        return Vec::new();
    };
    std::iter::once(first.start.position)
        .chain(analysis.finished.iter().map(|segment| segment.end.position))
        .collect()
}

fn assert_completed_prefix_stable(points: &[SegmentEndpoint]) {
    let mut previous_positions = Vec::new();
    for prefix_end in 4..=points.len() {
        let current = derive_confirmed_turns(&points[..prefix_end]).unwrap();
        let current_positions = current
            .into_iter()
            .map(|turn| turn.endpoint.position)
            .collect::<Vec<_>>();
        assert!(
            current_positions.len() >= previous_positions.len(),
            "completed endpoints shrank at prefix {prefix_end}: \
             {previous_positions:?} -> {current_positions:?}"
        );
        assert_eq!(
            &current_positions[..previous_positions.len()],
            previous_positions.as_slice(),
            "completed endpoints changed at prefix {prefix_end}"
        );
        previous_positions = current_positions;
    }
}

fn assert_completed_segment_prefix_stable(points: &[SegmentEndpoint]) {
    let mut previous = Vec::new();
    for prefix_end in 4..=points.len() {
        let current = derive_line_segments_from_endpoints(&points[..prefix_end]).unwrap();
        let current_ranges = current
            .finished
            .into_iter()
            .map(|segment| (segment.component_start, segment.component_end))
            .collect::<Vec<_>>();
        assert!(
            current_ranges.len() >= previous.len(),
            "completed segments shrank at prefix {prefix_end}: \
             {previous:?} -> {current_ranges:?}"
        );
        assert_eq!(
            &current_ranges[..previous.len()],
            previous.as_slice(),
            "completed segments changed at prefix {prefix_end}"
        );
        previous = current_ranges;
    }
}

#[test]
fn feature_sequence_resolves_containment_without_mutating_endpoints() {
    let source = alternating(&[10.0, 15.0, 12.0, 14.0, 13.0], SegmentEndpointMark::Bottom);
    let before = source.clone();
    let sequence = standardize_feature_sequence(&source).unwrap();
    assert_eq!(sequence.len(), 1);
    assert_eq!((sequence[0].low, sequence[0].high), (13.0, 15.0));
    assert_eq!(source, before);

    let descending = alternating(&[15.0, 10.0, 13.0, 9.0, 14.0], SegmentEndpointMark::Top);
    let sequence = standardize_feature_sequence(&descending).unwrap();
    assert_eq!(sequence.len(), 1);
    assert_eq!((sequence[0].low, sequence[0].high), (9.0, 13.0));
}

#[test]
fn both_feature_sequence_break_forms_keep_exact_evidence() {
    let before = alternating(&[16.0, 12.0, 15.0, 10.0], SegmentEndpointMark::Top);
    let middle = vec![
        before[3].clone(),
        endpoint(4, 14.0, SegmentEndpointMark::Top),
        endpoint(5, 11.0, SegmentEndpointMark::Bottom),
        endpoint(6, 16.0, SegmentEndpointMark::Top),
    ];
    let after = vec![
        middle[3].clone(),
        endpoint(7, 13.0, SegmentEndpointMark::Bottom),
        endpoint(8, 15.0, SegmentEndpointMark::Top),
        endpoint(9, 12.0, SegmentEndpointMark::Bottom),
    ];
    let first = classify_segment_turn(&before, &middle, &after)
        .unwrap()
        .unwrap();
    assert_eq!(
        first.confirmation_type,
        SegmentConfirmationKind::FirstFeatureSequenceBreak
    );
    assert!(!first.has_gap);

    let gap_middle = vec![
        before[3].clone(),
        endpoint(4, 11.0, SegmentEndpointMark::Top),
        endpoint(5, 10.5, SegmentEndpointMark::Bottom),
        endpoint(6, 12.0, SegmentEndpointMark::Top),
    ];
    let gap_after = vec![
        gap_middle[3].clone(),
        endpoint(7, 10.8, SegmentEndpointMark::Bottom),
        endpoint(8, 11.5, SegmentEndpointMark::Top),
        endpoint(9, 10.7, SegmentEndpointMark::Bottom),
    ];
    let second = classify_segment_turn(&before, &gap_middle, &gap_after)
        .unwrap()
        .unwrap();
    assert_eq!(
        second.confirmation_type,
        SegmentConfirmationKind::SecondFeatureSequenceBreak
    );
    assert!(second.has_gap);
}

#[test]
fn digitized_lesson_cases_match_every_published_answer() {
    let fixture = lesson_fixture();
    assert_eq!(fixture.schema, "czsc/segment-lesson-cases");
    assert_eq!(fixture.version, 1);
    assert_eq!(fixture.source.page_id, "19cc718f0100496ca1877dd7656a5211");
    assert_eq!(
        fixture.source.document,
        "docs/基础知识/01 图形结构/线段的基础概念与划分.md"
    );
    assert_eq!(fixture.cases.len(), 11);

    for case in fixture.cases {
        assert!(!case.question_image.is_empty());
        assert!(!case.answer_image.is_empty());
        assert!(!case.panel.is_empty());

        let values = case
            .pixel_y
            .iter()
            .map(|pixel_y| 500.0 - pixel_y)
            .collect::<Vec<_>>();
        let original = alternating(&values, SegmentEndpointMark::Bottom);
        assert_eq!(
            finished_endpoint_positions(&original),
            case.expected_finished_endpoints,
            "lesson case {}",
            case.id
        );
        assert_completed_segment_prefix_stable(&original);

        let affine_values = values
            .iter()
            .map(|value| value * 2.5 + 17.0)
            .collect::<Vec<_>>();
        let affine = alternating(&affine_values, SegmentEndpointMark::Bottom);
        assert_eq!(
            finished_endpoint_positions(&affine),
            case.expected_finished_endpoints,
            "affine lesson case {}",
            case.id
        );

        let mirrored_values = values
            .iter()
            .map(|value| 1_000.0 - value)
            .collect::<Vec<_>>();
        let mirrored = alternating(&mirrored_values, SegmentEndpointMark::Top);
        assert_eq!(
            finished_endpoint_positions(&mirrored),
            case.expected_finished_endpoints,
            "mirrored lesson case {}",
            case.id
        );
        assert_completed_segment_prefix_stable(&mirrored);
    }
}

#[test]
fn consecutive_gaps_confirm_both_turns_when_the_next_segment_forms() {
    // 鼎捷数智 30 分 M19，从 B37 起。B45 过 B43 时 L5、L6 已完成，L7 仍可延伸。
    let prices = [
        28.27, 32.65, 29.27, 36.36, 34.31, 35.74, 31.04, 33.85, 32.49, 34.29, 32.17, 34.03, 32.58,
        35.11, 32.84,
    ];
    for points in [
        alternating(&prices, SegmentEndpointMark::Bottom),
        alternating(&prices.map(|p| 100.0 - 2.0 * p), SegmentEndpointMark::Top),
    ] {
        for last in 6..=8 {
            assert!(finished_endpoint_positions(&points[..=last]).is_empty());
        }
        for (last, running_end) in [(9, 9), (14, 13)] {
            let result = derive_line_segments_from_endpoints(&points[..=last]).unwrap();
            assert_eq!(result.finished.len(), 2);
            for (segment, (start, end)) in result.finished.iter().zip([(0, 3), (3, 6)]) {
                assert_eq!(segment.start, points[start]);
                assert_eq!(segment.end, points[end]);
                let evidence = segment.confirmation.as_ref().unwrap();
                assert!(evidence.has_gap);
                assert_eq!(evidence.confirmation_time, points[9].time);
                assert_eq!(evidence.source_positions, (start..=9).collect::<Vec<_>>());
            }
            let running = result.running.unwrap();
            assert_eq!(running.start, points[6]);
            assert_eq!(running.end, points[running_end]);
            assert!(!running.completed);
        }
        assert_completed_segment_prefix_stable(&points);
    }
}

#[test]
fn consecutive_gaps_still_require_a_valid_reverse_segment() {
    // 第三笔未过第一笔、回调破起点，或者只有一笔创新高，都不能据此固定前两个转折。
    for suffix in [&[33.85, 32.49, 33.83][..], &[33.85, 30.80, 34.29], &[36.70]] {
        let mut prices = vec![28.27, 32.65, 29.27, 36.36, 34.31, 35.74, 31.04];
        prices.extend_from_slice(suffix);
        let points = alternating(&prices, SegmentEndpointMark::Bottom);
        assert!(
            finished_endpoint_positions(&points).is_empty(),
            "{suffix:?}"
        );
    }
}

#[test]
fn reverse_segment_wins_when_the_same_pen_also_makes_a_new_extreme() {
    let fixture = lesson_fixture();
    let case = fixture
        .cases
        .iter()
        .find(|case| case.id == "06-2")
        .expect("case 06-2 is the compact simultaneous-evidence example");
    let values = case
        .pixel_y
        .iter()
        .map(|pixel_y| 500.0 - pixel_y)
        .collect::<Vec<_>>();
    let points = alternating(&values, SegmentEndpointMark::Bottom);

    assert_eq!(finished_endpoint_positions(&points), vec![0, 5, 8]);
}

#[test]
fn special_long_first_pen_resolves_the_prior_gap_candidate() {
    let fixture = lesson_fixture();
    let case = fixture
        .cases
        .iter()
        .find(|case| case.id == "06-5")
        .expect("case 06-5 combines a gap turn with the long-first-pen rule");
    let values = case
        .pixel_y
        .iter()
        .map(|pixel_y| 500.0 - pixel_y)
        .collect::<Vec<_>>();
    let points = alternating(&values, SegmentEndpointMark::Bottom);

    assert_eq!(finished_endpoint_positions(&points), vec![0, 5, 8, 13]);
}

#[test]
fn average_price_index_uses_the_second_initial_phase_and_keeps_exact_segments() {
    let fixture: serde_json::Value =
        serde_json::from_str(include_str!("../fixtures/800005_1d_pen_zones.json"))
            .expect("the 800005 daily fixture must be valid");
    let values = fixture["endpoints"]
        .as_array()
        .expect("800005 endpoints are an array")
        .iter()
        .map(|item| item["value"].as_f64().expect("endpoint value is numeric"))
        .collect::<Vec<_>>();
    let points = alternating(&values, SegmentEndpointMark::Top);
    let result = derive_line_segments_from_endpoints(&points).unwrap();

    assert_eq!(result.finished[0].start.position, 1);
    assert!(
        result
            .finished
            .windows(2)
            .all(|pair| pair[0].end == pair[1].start)
    );
    assert!(
        result
            .finished
            .iter()
            .all(|segment| segment.confirmation.is_some())
    );
    assert_eq!(
        result.running.as_ref().unwrap().start,
        result.finished.last().unwrap().end
    );
    assert_completed_segment_prefix_stable(&points);
}

#[test]
fn invalid_endpoint_order_and_marks_fail_fast() {
    let duplicate_position = vec![
        endpoint(0, 10.0, SegmentEndpointMark::Bottom),
        endpoint(0, 12.0, SegmentEndpointMark::Top),
    ];
    assert!(matches!(
        derive_confirmed_turns(&duplicate_position),
        Err(SegmentError::InvalidEndpoints(_))
    ));

    let duplicate_mark = vec![
        endpoint(0, 10.0, SegmentEndpointMark::Bottom),
        endpoint(1, 12.0, SegmentEndpointMark::Bottom),
    ];
    assert!(matches!(
        derive_confirmed_turns(&duplicate_mark),
        Err(SegmentError::InvalidEndpoints(_))
    ));
}

#[test]
fn running_segment_is_kept_separate_from_finished_segments() {
    let points = alternating(&[10.0, 15.0, 12.0, 16.0], SegmentEndpointMark::Bottom);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(result.finished.is_empty());
    let running = result.running.expect("the three-pen tail is running");
    assert!(!running.completed);
    assert_eq!((running.component_start, running.component_end), (0, 2));
    assert_eq!(running.first_three_overlap, (12.0, 15.0));
}

#[test]
fn running_segment_keeps_the_first_phase_start_before_completion() {
    // 第 05 课定义反例：最初三笔的反向笔跌破起点，不能成段。
    // 从位置 2 开始的三笔才同时满足起点与重叠条件。
    let points = alternating(
        &[10.0, 15.0, 9.0, 16.0, 12.0, 17.0],
        SegmentEndpointMark::Bottom,
    );
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(result.finished.is_empty());
    let running = result
        .running
        .expect("the first-phase five-pen tail is running");
    assert_eq!((running.start.position, running.end.position), (2, 5));
    assert_eq!(running.first_three_overlap, (12.0, 16.0));
}

#[test]
fn first_phase_running_segment_is_not_dropped_by_a_later_extreme() {
    let points = alternating(&[10.0, 15.0, 9.0, 16.0], SegmentEndpointMark::Bottom);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(result.finished.is_empty());
    // 只有被破坏起点的三笔，不能显示为有效线段。
    assert!(result.running.is_none());
}

#[test]
fn running_tail_after_finished_prefix_keeps_the_shared_endpoint() {
    // The first segment is already frozen at position 3.  The unfinished tail
    // contains a later, higher top at position 7, but it must not reanchor
    // there and disconnect positions 3-6 from the segment path.
    let points = alternating(
        &[5.0, 16.0, 13.0, 27.0, 8.0, 24.0, 5.0, 29.0, 6.0, 21.0, 13.0],
        SegmentEndpointMark::Bottom,
    );
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    let last_finished = result.finished.last().expect("one segment is frozen");
    let running = result
        .running
        .as_ref()
        .expect("the remaining tail is running");

    assert_eq!(running.component_start, last_finished.component_end + 1);
    assert_eq!(running.start, last_finished.end);
    assert_ne!(
        (last_finished.end.value - last_finished.start.value).signum(),
        (running.end.value - running.start.value).signum()
    );
}

#[test]
#[allow(clippy::approx_constant)]
fn invalid_candidate_does_not_disconnect_the_running_tail() {
    // This compact, valid top-bottom sequence reproduces the 800005 daily
    // failure.  A candidate without strict overlap must be rejected before it
    // can move the start of the later running tail past the frozen prefix.
    let points = alternating(
        &[
            6.91, 6.46, 6.64, 5.81, 6.42, 6.28, 6.79, 6.53, 6.62, 6.25, 7.74, 7.57, 9.94, 9.30,
            18.18, 7.38, 10.38, 8.88, 16.72, 14.07,
        ],
        SegmentEndpointMark::Top,
    );
    let result = derive_line_segments_from_endpoints(&points).unwrap();

    assert!(result.finished.windows(2).all(|pair| {
        pair[0].component_end + 1 == pair[1].component_start && pair[0].end == pair[1].start
    }));
    let last_finished = result
        .finished
        .last()
        .expect("completed prefix remains available");
    let running = result
        .running
        .as_ref()
        .expect("the final three-pen structure is running");
    assert_eq!(running.component_start, last_finished.component_end + 1);
    assert_eq!(running.start, last_finished.end);
}

#[test]
fn legacy_300058_endpoints_keep_continuous_prefix_stable_segments() {
    // Prices are the former loose-pen endpoints of the repository's 300058
    // fixture at 2026-08-17.  They remain useful for proving that line-segment
    // derivation does not discard a valid beginning merely because a later
    // internal low is more extreme.
    let values = [
        11.42, 12.60, 12.31, 12.60, 11.98, 12.29, 11.88, 12.21, 11.78, 12.01, 11.85, 11.98, 11.21,
        11.53, 11.08, 11.72, 11.50, 12.32, 11.42, 11.93, 11.50, 11.93, 11.71, 12.66, 12.09, 12.21,
        11.88, 12.18, 11.88, 15.37, 14.52, 14.87, 14.64, 16.10, 15.41, 15.96, 15.47, 15.93, 15.42,
        16.07, 15.56, 16.03, 14.86, 15.35, 14.63, 15.96, 15.55, 15.90, 15.67, 16.38, 15.83, 16.10,
        15.40, 16.29, 15.81, 16.00, 15.82, 16.98, 15.58, 15.90, 14.72, 15.18, 14.83, 15.46, 15.30,
    ];
    let points = alternating(&values, SegmentEndpointMark::Bottom);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(!result.finished.is_empty());
    assert_eq!(result.finished[0].start.position, 0);
    assert!(result.finished.windows(2).all(|pair| {
        pair[0].end.position == pair[1].start.position
            && (pair[0].component_end - pair[0].component_start + 1) % 2 == 1
    }));
    assert_completed_prefix_stable(&points);
}

#[test]
fn delayed_five_pen_opposite_segment_completes_blue_cursor_l7() {
    // 300058 人工校准样本。人工只精确确认前三段；后续端点继续由通用
    // 特征序列规则计算，不能因为这只股票而写死。
    let values = [
        13.73, 12.48, 12.84, 12.24, 12.77, 11.65, 12.05, 11.66, 12.41, 11.42, 12.60, 12.32, 12.60,
        11.76, 12.21, 11.78, 12.00, 11.08, 11.72, 11.50, 12.32, 11.42, 11.91, 11.50, 12.66, 12.09,
        12.21, 11.89, 12.18, 11.88, 15.37, 14.53, 16.10, 14.86, 15.35, 14.63, 16.38, 15.40, 16.29,
        15.82, 16.98, 15.58, 15.89, 14.72, 15.19, 14.83, 15.46, 14.65, 14.91, 13.84, 14.24, 13.61,
        13.98, 13.53, 13.69, 13.47, 13.72, 12.96, 13.42, 13.04, 13.38, 13.10, 13.98, 13.12, 14.05,
        13.76, 14.35,
    ];
    let points = alternating(&values, SegmentEndpointMark::Top);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    let first_three = result
        .finished
        .iter()
        .take(3)
        .map(|segment| {
            (
                segment.start.position,
                segment.end.position,
                segment.start.value,
                segment.end.value,
            )
        })
        .collect::<Vec<_>>();
    assert_eq!(
        first_three,
        vec![
            (0, 9, 13.73, 11.42),
            (9, 12, 11.42, 12.60),
            (12, 17, 12.60, 11.08),
        ]
    );
    assert!(result.finished.windows(2).all(|pair| {
        pair[0].end.position == pair[1].start.position && pair[0].completed && pair[1].completed
    }));
    if let Some(running) = &result.running {
        let last = result.finished.last().unwrap();
        assert_eq!(last.end.position, running.start.position);
        assert_ne!(
            (last.end.value - last.start.value).signum(),
            (running.end.value - running.start.value).signum()
        );
    }
    assert_completed_prefix_stable(&points);
}

#[test]
fn strict_blue_cursor_pens_keep_early_segments_and_only_one_running_tail() {
    // 300058 截至 2026-08-31 收盘的严格笔端点。严格分型窗口会删除原
    // CZSC 宽松口径在 7 月 21—30 日间产生的短笔；线段必须仍从首个
    // 可见顶开始连续划分，不能从 11.08 的中途低点截断历史。
    let values = [
        13.73, 12.48, 12.84, 12.24, 12.77, 11.65, 12.05, 11.66, 12.41, 11.42, 12.60, 11.88, 12.21,
        11.08, 12.32, 11.42, 11.91, 11.50, 12.66, 11.89, 15.37, 14.53, 16.10, 14.86, 15.35, 14.63,
        16.38, 15.40, 16.29, 15.82, 16.98, 14.72, 15.19, 14.83, 15.46, 14.65, 14.91, 13.84, 14.24,
        13.61, 13.98, 13.53, 13.69, 13.47, 13.72, 12.96, 13.42, 13.04, 13.38, 13.10, 13.98, 13.12,
        14.05, 13.76, 14.35, 14.02,
    ];
    let points = alternating(&values, SegmentEndpointMark::Top);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert_eq!(result.finished[0].start.position, 0);
    assert!(
        result
            .finished
            .windows(2)
            .all(|pair| pair[0].end.position == pair[1].start.position)
    );
    let running = result.running.expect("the final upward segment is running");
    assert_eq!(
        result.finished.last().unwrap().end.position,
        running.start.position
    );
    assert_completed_prefix_stable(&points);
}

#[test]
fn blue_cursor_gap_tail_waits_for_the_opposite_segment_before_b56_is_fixed() {
    // 300058 人工页面的完整 5 分笔端点。缺口后的同向新低仍属于
    // L8；只有 B57 起的反向五笔证据成立后，B56 才能固定为终点。
    let values = [
        13.73, 12.48, 12.84, 12.24, 12.77, 11.65, 12.05, 11.66, 12.41, 11.42, 12.60, 12.32, 12.60,
        11.76, 12.21, 11.78, 12.00, 11.08, 11.72, 11.50, 12.32, 11.42, 11.91, 11.50, 12.66, 12.09,
        12.21, 11.89, 12.18, 11.88, 15.37, 14.53, 16.10, 14.86, 15.35, 14.63, 16.38, 15.40, 16.29,
        15.82, 16.98, 15.58, 15.89, 14.72, 15.19, 14.83, 15.46, 14.65, 14.91, 13.84, 14.24, 13.61,
        13.98, 13.53, 13.69, 13.47, 13.72, 12.96, 13.42, 13.04, 13.38, 13.10, 13.98, 13.12, 14.05,
        13.76, 14.35, 14.02,
    ];
    let points = alternating(&values, SegmentEndpointMark::Top);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(!result.finished.is_empty());
    assert!(
        result
            .finished
            .windows(2)
            .all(|pair| pair[0].end == pair[1].start)
    );
    if let Some(running) = result.running {
        assert_eq!(running.start, result.finished.last().unwrap().end);
    }
    assert_completed_segment_prefix_stable(&points);
}

#[test]
fn blue_cursor_complete_tail_keeps_b56_and_finishes_b67_without_rewriting_history() {
    // 300058 截至 2026-09-01 收盘的完整 5 分钟笔端点。B57 起的
    // 反向证据已经固定 B56；后续 B68-B70 只能确认 B67 并形成新的
    // 运行尾段，不能把已经固定的 L8 追溯改回 B46。
    let values = [
        13.73, 12.48, 12.84, 12.24, 12.77, 11.65, 12.05, 11.66, 12.41, 11.42, 12.60, 12.32, 12.60,
        11.76, 12.21, 11.78, 12.00, 11.08, 11.72, 11.50, 12.32, 11.42, 11.91, 11.50, 12.66, 12.09,
        12.21, 11.89, 12.18, 11.88, 15.37, 14.53, 16.10, 14.86, 15.35, 14.63, 16.38, 15.40, 16.29,
        15.82, 16.98, 15.58, 15.89, 14.72, 15.19, 14.83, 15.46, 14.65, 14.91, 13.84, 14.24, 13.61,
        13.98, 13.53, 13.69, 13.47, 13.72, 12.96, 13.42, 13.04, 13.38, 13.10, 13.98, 13.12, 14.05,
        13.76, 14.35, 14.02, 14.58, 13.68, 14.36, 13.97,
    ];
    let points = alternating(&values, SegmentEndpointMark::Top);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(!result.finished.is_empty());
    assert!(
        result
            .finished
            .windows(2)
            .all(|pair| pair[0].end == pair[1].start)
    );
    if let Some(running) = result.running {
        assert_eq!(running.start, result.finished.last().unwrap().end);
    }
    assert_completed_segment_prefix_stable(&points);
}

#[test]
fn affine_mirrored_synthetic_sequence_uses_the_same_stable_confirmation_rule() {
    // Mirror and rescale an endpoint topology so neither direction nor price
    // level can be used as a hidden special case. The same generic evidence
    // rules must preserve the mature segment and split only the confirmed tail.
    let source = [
        13.73, 12.48, 12.84, 12.24, 12.77, 11.65, 12.05, 11.66, 12.41, 11.42, 12.60, 12.32, 12.60,
        11.76, 12.21, 11.78, 12.00, 11.08, 11.72, 11.50, 12.32, 11.42, 11.91, 11.50, 12.66, 12.09,
        12.21, 11.89, 12.18, 11.88, 15.37, 14.53, 16.10, 14.86, 15.35, 14.63, 16.38, 15.40, 16.29,
        15.82, 16.98, 15.58, 15.89, 14.72, 15.19, 14.83, 15.46, 14.65, 14.91, 13.84, 14.24, 13.61,
        13.98, 13.53, 13.69, 13.47, 13.72, 12.96, 13.42, 13.04, 13.38, 13.10, 13.98, 13.12, 14.05,
        13.76, 14.35, 14.02, 14.58, 13.68, 14.36, 13.97,
    ];
    let values = source.map(|value| 100.0 - 2.5 * value);
    let points = alternating(&values, SegmentEndpointMark::Bottom);
    let result = derive_line_segments_from_endpoints(&points).unwrap();

    let original =
        derive_line_segments_from_endpoints(&alternating(&source, SegmentEndpointMark::Top))
            .unwrap();
    let ranges = |segments: &[crate::objects::segment::LineSegment]| {
        segments
            .iter()
            .map(|segment| (segment.component_start, segment.component_end))
            .collect::<Vec<_>>()
    };
    assert_eq!(ranges(&result.finished), ranges(&original.finished));
    assert_completed_segment_prefix_stable(&points);
}

#[test]
fn gap_without_reverse_segment_extends_to_the_new_extreme() {
    // 方式三：缺口出现后尚无反向线段，继续创新低时，首段延伸到新低；
    // 不能再按早期三笔猜成短线段。
    let values = [
        13.73, 12.48, 12.84, 12.24, 12.77, 11.65, 12.05, 11.66, 12.41, 11.42, 12.60, 12.32, 12.60,
        11.76, 12.21, 11.78, 12.00, 11.08,
    ];
    let points = alternating(&values, SegmentEndpointMark::Top);
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    let first = &result.finished[0];
    assert_eq!((first.start.position, first.end.position), (0, 9));
    assert_eq!((first.start.value, first.end.value), (13.73, 11.42));
    assert_eq!(
        first.confirmation.as_ref().unwrap().confirmation_type,
        SegmentConfirmationKind::SecondFeatureSequenceBreak
    );
}

#[test]
fn long_first_pen_uses_the_later_secondary_high() {
    // 方式四：第一笔很长，后两个高点都在长笔内部，但第二个高点高于
    // 第一个高点；新上涨段应取后一个次高点 16，而不是长笔高点 20。
    let points = alternating(
        &[10.0, 20.0, 11.0, 15.0, 12.0, 16.0],
        SegmentEndpointMark::Bottom,
    );
    let result = derive_line_segments_from_endpoints(&points).unwrap();
    assert!(result.finished.is_empty());
    let running = result
        .running
        .expect("the special rising segment is running");
    assert_eq!((running.start.position, running.end.position), (0, 5));
    assert_eq!((running.start.value, running.end.value), (10.0, 16.0));
}
