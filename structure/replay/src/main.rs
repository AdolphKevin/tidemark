//! 用法见同目录的 README.md。读标准输入、写标准输出，不碰文件和网络。

use std::io::Read;

use serde_json::json;
use tidemark_replay::{BATCHES, LevelReport, Options, View, replay, summarize};

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let mut options = Options::default();
    let mut as_json = false;
    let mut arguments = std::env::args().skip(1);
    while let Some(argument) = arguments.next() {
        match argument.as_str() {
            "--json" => as_json = true,
            "--warmup" => {
                options.warmup = arguments
                    .next()
                    .and_then(|value| value.parse().ok())
                    .filter(|value| *value > 0)
                    .ok_or("--warmup 后面要跟正整数")?;
            }
            _ => {
                return Err(
                    "用法：tidemark-cli structure --watchlist --cached --full | tidemark-replay [--json] [--warmup 根数]"
                        .into(),
                );
            }
        }
    }

    let mut input = String::new();
    std::io::stdin()
        .read_to_string(&mut input)
        .map_err(|error| format!("读标准输入失败：{error}"))?;
    let views: Vec<View> = serde_json::from_str(&input)
        .map_err(|error| format!("输入要是 tidemark-cli structure … --full 的输出：{error}"))?;
    if views.is_empty() {
        return Err("输入里没有标的".into());
    }

    // 每只票互不相干，各开一个线程；日线全历史逐根回放要几十秒。
    let results: Vec<Result<Vec<LevelReport>, String>> = std::thread::scope(|scope| {
        let handles: Vec<_> = views
            .into_iter()
            .map(|view| scope.spawn(move || replay(view, options)))
            .collect();
        handles
            .into_iter()
            .map(|handle| {
                handle
                    .join()
                    .unwrap_or_else(|_| Err("回放线程异常退出".into()))
            })
            .collect()
    });
    let mut reports = Vec::new();
    for result in results {
        reports.extend(result?);
    }
    let summary = summarize(&reports);

    if as_json {
        let levels: Vec<_> = reports
            .iter()
            .map(|report| {
                json!({
                    "symbol": report.symbol, "name": report.name, "level": report.period.key(),
                    "bars": report.bars, "errors": report.errors, "trades": report.outcome.trades,
                })
            })
            .collect();
        println!(
            "{}",
            json!({ "warmup": options.warmup, "summary": summary, "levels": levels })
        );
        return Ok(());
    }

    let mut symbols: Vec<&str> = reports
        .iter()
        .map(|report| report.symbol.as_str())
        .collect();
    symbols.dedup();
    println!(
        "到落点就买 · 逐根回放 · {} 只：{}",
        symbols.len(),
        symbols.join(" ")
    );
    println!(
        "落点：上涨中枢的下轨到低点之间分 {BATCHES} 批买；反弹遇阻上轨或 5 日线就卖，卖点一出现也卖"
    );
    println!(
        "级别\t批次\t定出\t买到\t跳空作废\t卖出\t胜率\t均盈\t均亏\t期望\t超额\t破低点\t遇阻卖出\t卖在三卖\t离卖点\t持有根数\t还持有"
    );
    let percent =
        |value: Option<f64>| value.map_or("-".to_owned(), |v| format!("{:+.2}%", v * 100.0));
    let share = |value: Option<f64>| value.map_or("-".to_owned(), |v| format!("{:.0}%", v * 100.0));
    for row in &summary {
        println!(
            "{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}",
            row.level,
            row.batch
                .map_or("合计".to_owned(), |batch| format!("第 {batch} 批")),
            row.armed,
            row.reached,
            row.gapped,
            row.closed,
            share(row.win_rate),
            percent(row.average_win),
            percent(row.average_loss),
            percent(row.expectancy),
            percent(row.excess),
            share(row.broke_rate),
            share(row.stalled_rate),
            share(row.third_sell_rate),
            percent(row.below_sell_point),
            row.average_bars
                .map_or("-".to_owned(), |v| format!("{v:.1}")),
            row.open,
        );
    }
    let errors: usize = reports.iter().map(|report| report.errors).sum();
    if errors > 0 {
        println!("有 {errors} 根 K 线上结构或买卖点没算出来，这些根上没有定落点。");
    }
    Ok(())
}
