//! A deck's ledger (`docs/xcheck/<deck>.tsv`) read and held to both tools:
//! in, the ledger file and, per layout, the structures the helper found, what
//! the foundry deck reported and what `GPurify` reported; out, the ledger's
//! rows, per row the regions compared and each disagreement, and the ways the
//! ledger fails to give every rule of the deck exactly one row.
//!
//! Contents:
//! - `pub(crate) struct Row`: one row of a deck's ledger.
//! - `pub(crate) struct Tally`: per ledger row, regions compared and each disagreement.
//! - `pub(crate) fn ledger(path: &str) -> Vec<Row>`: the rows of the ledger at `path`, each checked.
//! - `pub(crate) fn compare(rows, layout, prepared, kl, us, tallies)`: every structure of a layout, compared per row.
//! - `pub(crate) fn ledger_gaps(deck_path: &str, ledger_path: &str) -> Vec<String>`: rules without exactly one row.

use super::{repo, Foundry, Layout, Ours, Prepared};
use gpurify::check::report::Outcome;
use gpurify::geom::Grid;
use gpurify_ingest::deck::parse_deck;
use gpurify_ingest::StrTable;
use std::collections::BTreeMap;

/// One row of a deck's ledger.
pub(crate) struct Row {
    pub(crate) ours: Vec<String>,
    pub(crate) foundry: Vec<String>,
    pub(crate) checks: Vec<String>,
    pub(crate) status: String,
    pub(crate) line: usize,
}

/// Per ledger row: regions compared, and each disagreement.
#[derive(Default)]
pub(crate) struct Tally {
    pub(crate) compared: usize,
    pub(crate) flagged: usize,
    pub(crate) differences: Vec<String>,
}

const STATUSES: &[&str] = &[
    "agrees",
    "differs",
    "ours_missing",
    "theirs_missing",
    "not_comparable",
];

pub(crate) fn ledger(path: &str) -> Vec<Row> {
    let text = std::fs::read_to_string(repo().join(path)).unwrap_or_else(|e| panic!("{path}: {e}"));
    let list = |s: &str| -> Vec<String> {
        if s == "-" {
            Vec::new()
        } else {
            s.split_whitespace().map(str::to_owned).collect()
        }
    };
    let rows: Vec<Row> = text
        .lines()
        .enumerate()
        .filter(|(_, l)| !l.starts_with('#') && !l.trim().is_empty())
        .skip(1)
        .map(|(i, l)| {
            let f: Vec<&str> = l.split('\t').collect();
            assert!(f.len() == 5, "{path}:{}: five columns", i + 1);
            assert!(
                STATUSES.contains(&f[3]),
                "{path}:{}: status {}",
                i + 1,
                f[3]
            );
            Row {
                ours: list(f[0]),
                foundry: list(f[1]),
                checks: list(f[2]),
                status: f[3].to_owned(),
                line: i + 1,
            }
        })
        .collect();
    for r in &rows {
        let at = format!("{path}:{}", r.line);
        match r.status.as_str() {
            "ours_missing" => assert!(r.ours.is_empty() && !r.checks.is_empty(), "{at}"),
            "theirs_missing" => assert!(!r.ours.is_empty() && r.checks.is_empty(), "{at}"),
            _ => assert!(!r.ours.is_empty() && !r.checks.is_empty(), "{at}"),
        }
    }
    rows
}

pub(crate) fn compare(
    rows: &[Row],
    layout: &Layout,
    prepared: &Prepared,
    kl: &Foundry,
    us: &Ours,
    tallies: &mut [Tally],
) {
    for region in &prepared.regions {
        let labelled = matches!(region.kind.as_str(), "pass" | "fail");
        for (row, tally) in rows.iter().zip(tallies.iter_mut()) {
            if !matches!(row.status.as_str(), "agrees" | "differs") {
                continue;
            }
            if labelled && !row.foundry.iter().any(|f| region.labels.contains(f)) {
                continue;
            }
            // Only where the foundry deck ran the check (a unit run holds one
            // table; a sheet of cells is no die for density).
            if !row.checks.iter().any(|c| kl.categories.contains(c)) {
                continue;
            }
            let refused = row
                .ours
                .iter()
                .filter_map(|id| us.get(id))
                .any(|(o, _)| *o == Outcome::Refused);
            if refused && region.odd {
                continue;
            }
            // Where each side flagged inside the region, for the message.
            let theirs: Option<String> = row.checks.iter().find_map(|c| {
                let m = kl.markers.get(c)?.iter().find(|b| b.touches(&region.at))?;
                Some(format!("{c} {:?}", m.0))
            });
            let mine: Option<String> = row.ours.iter().find_map(|id| {
                let p = us.get(id)?.1.iter().find(|&&p| region.at.holds(p))?;
                Some(format!("{id} at {p:?}"))
            });
            let expected = match region.kind.as_str() {
                "fail" => true,
                "pass" | "cell" => false,
                _ => theirs.is_some(),
            };
            tally.compared += 1;
            tally.flagged += usize::from(mine.is_some() || theirs.is_some());
            let what = |flag: Option<&String>| match flag {
                Some(at) => format!("flags ({at})"),
                None => "misses".to_owned(),
            };
            let at = format!(
                "{} {} {} {:?}",
                layout.name,
                region.kind,
                region.labels.join("/"),
                region.at.0
            );
            if theirs.is_some() != expected {
                tally
                    .differences
                    .push(format!("foundry deck {}: {at}", what(theirs.as_ref())));
            }
            if mine.is_some() != expected {
                tally
                    .differences
                    .push(format!("GPurify {}: {at}", what(mine.as_ref())));
            }
        }
    }
}

/// The ways `ledger_path` fails to give every rule of `deck_path` exactly one
/// row, or names a rule the deck lacks; empty when it covers the deck.
pub(crate) fn ledger_gaps(deck_path: &str, ledger_path: &str) -> Vec<String> {
    let deck = std::fs::read_to_string(repo().join(deck_path)).expect("the shipped deck");
    let rows = ledger(ledger_path);
    let mut strings = StrTable::default();
    let parsed = parse_deck(&deck, Grid::new(1000).expect("1 nm"), &mut strings).expect("parses");
    let mut seen: BTreeMap<String, usize> = BTreeMap::new();
    for r in &rows {
        for id in &r.ours {
            *seen.entry(id.clone()).or_default() += 1;
        }
    }
    let mut problems = Vec::new();
    for spec in &parsed.rules.spec {
        let id = strings.resolve(spec.id);
        match seen.remove(id) {
            Some(1) => {}
            Some(n) => problems.push(format!("rule {id} is in {n} ledger rows")),
            None => problems.push(format!("rule {id} has no ledger row")),
        }
    }
    problems.extend(
        seen.keys()
            .map(|id| format!("ledger names {id}, which the deck lacks")),
    );
    problems
}
