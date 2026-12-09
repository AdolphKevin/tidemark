use std::collections::BTreeMap;

use chrono::{NaiveDate, NaiveDateTime, NaiveTime};
use serde::Deserialize;

use crate::{Bar, Period, Row, round_to};

#[derive(Clone, Copy, Deserialize, PartialEq)]
pub struct Factor {
    day: NaiveDate,
    factor: f64,
    fund: Option<FundBasis>,
}

#[derive(Clone, Copy, Deserialize, PartialEq)]
struct FundBasis {
    scale: f64,
    offset: f64,
}

#[derive(Default)]
struct Event {
    factor_ratio: Option<f64>,
    fund: Option<(FundBasis, FundBasis)>,
    dividend: Option<Dividend>,
}

impl Event {
    fn ratio(self, previous_close: Option<f64>) -> Option<f64> {
        if let Some(ratio) = self.factor_ratio {
            return Some(ratio);
        }
        if let Some((before, after)) = self.fund {
            // Sina's fund basis is raw / scale - offset. Equate the two
            // bases at the prior close to get the new/old reference ratio.
            let offset_change = before.offset - after.offset;
            let shift = if offset_change == 0.0 {
                0.0
            } else {
                offset_change / previous_close?
            };
            return Some(after.scale * (1.0 / before.scale - shift));
        }
        let dividend = self.dividend?;
        let close = previous_close?;
        Some((close - dividend.cash) / (close * (1.0 + dividend.shares)))
    }
}

#[derive(Deserialize)]
pub struct Dividend {
    day: NaiveDate,
    cash: f64,
    shares: f64,
}

#[derive(Deserialize)]
pub struct Rights {
    pub factors: Vec<Factor>,
    pub dividends: Vec<Dividend>,
}

impl Rights {
    /// Whether an ex-rights day falls in (after, through]: bars on both sides of it
    /// need a different forward-adjustment ratio.
    pub fn has_event_between(&self, after: NaiveDate, through: NaiveDate) -> bool {
        let within = |day: NaiveDate| after < day && day <= through;
        let mut factors: Vec<&Factor> = self.factors.iter().collect();
        factors.sort_by_key(|factor| factor.day);
        factors.windows(2).any(|pair| {
            (pair[0].factor != pair[1].factor || pair[0].fund != pair[1].fund)
                && within(pair[1].day)
        }) || self.dividends.iter().any(|dividend| within(dividend.day))
    }
}

pub struct Step {
    day: NaiveDate,
    ratio: Result<f64, String>,
}

/// Determine one ratio per event for all periods. Sina publishes raw / qfq factors;
/// the ratio of two successive factors is the exchange's new/old price reference.
pub fn adjustment_steps(
    rights: Rights,
    periods: &BTreeMap<Period, Vec<Bar>>,
    cutoff: NaiveDateTime,
) -> Result<Vec<Step>, String> {
    let mut factors = BTreeMap::new();
    for factor in rights.factors {
        if !factor.factor.is_finite()
            || factor.factor <= 0.0
            || factor.fund.is_some_and(|fund| {
                !fund.scale.is_finite() || fund.scale <= 0.0 || !fund.offset.is_finite()
            })
            || factors
                .insert(factor.day, factor)
                .is_some_and(|old| old != factor)
        {
            return Err(format!("{} 的新浪复权因子无效或重复", factor.day));
        }
    }
    let mut actions = BTreeMap::<_, Event>::new();
    for (before, after) in factors.values().zip(factors.values().skip(1)) {
        if (before.factor - after.factor).abs() > 1e-12 {
            actions.entry(after.day).or_default().factor_ratio = Some(after.factor / before.factor);
        }
        if before.fund != after.fund {
            let (Some(before_fund), Some(after_fund)) = (before.fund, after.fund) else {
                return Err(format!(
                    "{} 的新浪基金除权资料缺少份额折算或分红",
                    after.day
                ));
            };
            actions.entry(after.day).or_default().fund = Some((before_fund, after_fund));
        }
    }
    for dividend in rights.dividends {
        if !dividend.cash.is_finite()
            || dividend.cash < 0.0
            || !dividend.shares.is_finite()
            || dividend.shares < 0.0
        {
            return Err(format!("{} 的分红送转资料无效", dividend.day));
        }
        let day = dividend.day;
        actions.entry(day).or_default().dividend = Some(dividend);
    }

    let opens = NaiveTime::from_hms_opt(9, 30, 0).unwrap();
    let closes = NaiveTime::from_hms_opt(15, 0, 0).unwrap();
    let mut previous_closes = BTreeMap::new();
    // Prefer the daily close when both providers cover a date.
    for bars in periods.values().rev() {
        for bar in bars.iter().filter(|bar| bar.end.time() == closes) {
            previous_closes.insert(bar.end.date(), bar.row.4);
        }
    }
    Ok(actions
        .into_iter()
        .filter(|(day, _)| {
            *day < cutoff.date() || (*day == cutoff.date() && cutoff.time() >= opens)
        })
        .map(|(day, event)| {
            let previous_close = previous_closes
                .range(..day)
                .next_back()
                .map(|(_, close)| *close);
            let ratio = event
                .ratio(previous_close)
                .filter(|ratio| ratio.is_finite() && *ratio > 0.0)
                .ok_or_else(|| format!("{day} 的除权缺少可用因子或除权前收盘价"));
            Step { day, ratio }
        })
        .collect())
}

pub fn forward_adjust(bars: &mut [Bar], steps: &[Step], precision: u32) -> Result<(), String> {
    let scale = 10_f64.powi(precision as i32);
    let mut cumulative = 1.0;
    let mut upcoming = steps.iter().rev().peekable();
    for bar in bars.iter_mut().rev() {
        while upcoming
            .peek()
            .is_some_and(|step| step.day > bar.end.date())
        {
            cumulative *= *upcoming
                .next()
                .unwrap()
                .ratio
                .as_ref()
                .map_err(String::clone)?;
        }
        let Row(_, open, high, low, close, _) = &mut bar.row;
        for price in [open, high, low, close] {
            let adjusted = *price * cumulative;
            if !adjusted.is_finite() || adjusted <= 0.0 {
                return Err(format!("{} 的前复权价格无效", bar.end.date()));
            }
            // A strictly positive historical price may round below the minimum tick.
            *price = round_to(adjusted, scale).max(1.0 / scale);
        }
    }
    Ok(())
}
