use serde_json::{Value, json};
use tidemark_bars::{Bar, round_to};

fn round(value: f64) -> f64 {
    round_to(value, 10_000.0)
}

/// 只给展示用的序列补空值，使它们与全部 K 线对齐。
pub fn display(bars: &[Bar], start: usize) -> (Value, Value) {
    let bars = &bars[start..];
    let ma = moving_averages(bars, start);
    let macd = macd(bars);
    let series = |values: Vec<f64>| padded(start, values.into_iter().map(Some));
    let macd = json!({
        "dif": series(macd.dif), "dea": series(macd.dea), "hist": series(macd.hist)
    });
    (ma, macd)
}

fn padded(start: usize, values: impl Iterator<Item = Option<f64>>) -> Vec<Option<f64>> {
    std::iter::repeat_n(None, start).chain(values).collect()
}

fn moving_averages(bars: &[Bar], start: usize) -> Value {
    let series = |period: usize| {
        let mut total = 0.0;
        let values = bars.iter().enumerate().map(|(index, bar)| {
            total += bar.row.4;
            if index >= period {
                total -= bars[index - period].row.4;
            }
            (index + 1 >= period).then(|| round(total / period as f64))
        });
        padded(start, values)
    };
    json!({ "5": series(5), "10": series(10), "20": series(20), "250": series(250) })
}

pub struct Macd {
    pub dif: Vec<f64>,
    pub dea: Vec<f64>,
    pub hist: Vec<f64>,
}

pub fn macd(bars: &[Bar]) -> Macd {
    let mut dif = Vec::with_capacity(bars.len());
    let mut dea = Vec::with_capacity(bars.len());
    let mut hist = Vec::with_capacity(bars.len());
    let mut fast = bars.first().map_or(0.0, |bar| bar.row.4);
    let mut slow = fast;
    let mut signal = 0.0;
    for (index, bar) in bars.iter().enumerate() {
        if index > 0 {
            fast = ema(fast, bar.row.4, 12.0);
            slow = ema(slow, bar.row.4, 26.0);
        }
        // The reference rounds both EMA series before deriving DIF, and
        // rounds the signal series before using it for the histogram.
        let difference = round(fast) - round(slow);
        signal = ema(signal, difference, 9.0);
        dif.push(round(difference));
        dea.push(round(signal));
        hist.push(round((difference - round(signal)) * 2.0));
    }
    Macd { dif, dea, hist }
}

fn ema(previous: f64, value: f64, period: f64) -> f64 {
    (2.0 * value + previous * (period - 1.0)) / (period + 1.0)
}
