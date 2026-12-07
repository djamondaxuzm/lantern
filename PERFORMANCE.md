# Performance verification - December 7, 2026

## Report and category reads

Measurements use Ubuntu WSL, Dart 3.14.2 and SQLCipher's SQLite 3.54.1 on the
development machine. These are repository/SQLite timings, including isolate
request and response overhead. They are not native Windows UI, startup, bank
network, or real-user-database benchmarks.

The deterministic encrypted fixture contains 50,000 transactions across 10
accounts and 1,000 calendar days, 9,704 split parents / 19,408 allocations,
20 spending goals, 58 retired bank rows, 5,000 rows on an explicitly excluded
duplicate connection, and 516 review-flagged rows. It also includes refunds,
income reversals, pending transactions, transfers and long synthetic notes.
Only generated data and temporary encryption keys are used.

| Operation | Before warm median | After warm median | Interpretation |
| --- | ---: | ---: | --- |
| Last 30 days report | 66.608 ms | 17.904 ms | 73.1% less time |
| Last 30 days, one account | 55.038 ms | 6.047 ms | 89.0% less time |
| All time, one account | 99.411 ms | 55.588 ms | 44.1% less time |
| Current-month spending goals | 115.573 ms | 80.602 ms | 30.3% less time |
| Last 30 days insights | 177.634 ms | 100.920 ms | 43.2% less time |
| Category detail page | 29.781 ms | 16.605 ms | 44.2% less time |
| Year-to-date report (control) | 149.281 ms | 147.664 ms | Same canonical path |
| All-time report (control) | 327.500 ms | 323.867 ms | Same canonical path |

Each repository measurement opens a new connection, measures its first query,
performs a warm-up, then measures five calls. Reference checks run outside the
stopwatch. First-query timings were 89.945 -> 26.221 ms for the last-30-days report
and 75.716 -> 8.022 ms for one account. Opening/migrating the database is excluded;
OS caches may already be warm. These are not device-cold launch measurements.

The old allocation view validates all split sets before filtering its split
branch to the selected dates/account. The optimized read first selects only
relevant parents, using the existing date/account indexes, and validates splits
within that scope. Its temporary working set excludes payees, notes and unrelated
metadata. It preserves split sums/signs, stale-parent fallback, refund signs,
pending/review exclusions, retired rows and excluded duplicate connections.

Materializing every parent is slower for broad ranges or databases with few
splits. An indexed count chooses the scoped path only when the selected raw
parent count is smaller than the total split-set count. Otherwise the query
uses the original allocation view and original filter directly. All-time /
all-account reads skip this strategy query entirely. Raw-parent counts are
conservative: hidden rows can only favor the canonical path. Counts select a
strategy; they never determine financial totals. There is no result cache,
schema change, migration or new index.

Paired controls run both strategies against the same encrypted database, using
ten measured samples and alternating order. A second pass removes only the
synthetic fixture's splits to check the split-free case. Strategy time below
is included in the selected-read timing and also measured separately.

| Paired raw SQL control | Original view | Selected path | Strategy alone |
| --- | ---: | ---: | ---: |
| Split-heavy, last 30 days | 62.270 ms | 12.553 ms | 0.060 ms |
| Split-heavy, year to date | 113.175 ms | 117.947 ms | 0.605 ms |
| Split-heavy, all time | 395.173 ms | 391.417 ms | 0.000 ms |
| No splits, last 30 days | 4.929 ms | 4.457 ms | 0.075 ms |
| No splits, year to date | 54.754 ms | 52.844 ms | 0.631 ms |
| No splits, all time | 309.851 ms | 310.861 ms | 0.000 ms |

The broad split-heavy control was 4.2% slower in this paired sample, while the
complete year-to-date report was essentially unchanged. No broad-range speedup
is claimed. The direct canonical fallback avoids the larger slowdown found with
unconditional materialization. SQL plans confirm a covering ledger_date index
for the strategy count and date-index restriction before scoped split validation.

## Search workflow

On the same fixture, the old six-read overview/search batch measured 68.054 ms;
a transaction-only search measured 4.437 ms after the changes. This is a
repository-work proxy, not a measured keystroke-to-frame delay. The search SQL
itself is unchanged. The controller now avoids unrelated account/report/planning
reads for ordinary same-day text searches, with separate generation checks for
stale refresh and pagination results. Date rollover still refreshes the broader
view. Optional previously loaded insights/goals are not included in the six-read
baseline, so their avoided work is not claimed in this comparison.

Existing pagination was retained: the final synthetic first-page read measured
2.132 ms and offset 25,000 measured 22.235 ms. No keyset-pagination rewrite or
speculative indexing was justified by this workload.

## Correctness and reproduction

The focused official Dart/Flutter MCP batch passed 15 tests with clean lib/test
analysis. The harness and helper also passed their separate analyzer check.
Differential tests cover more than 30 date/account scopes, empty and split-free
results, invalid split sums/count/signs, stale parent amounts/kinds, exclusions,
and category detail pagination. Reports, insights and goals are reconciled with
the unchanged canonical allocation view.

Every benchmark repository run independently reconciles generated facts using
integer cents: income, expenses, daily totals, category allocations, pending and
review counts, transfer counts, monthly goal actuals, and posted ledger balances.
Both before and final after runs passed; the paired raw-query results also match.
These checks do not replace the final integrated suite recorded in VALIDATION.md.

Run from a WSL checkout with the Linux Flutter/Dart environment described in
[DEVELOPING.md](DEVELOPING.md):

~~~bash
dart run tool/benchmark_reports.dart --label=after --rows=50000 --samples=5
~~~

The harness accepts only fixed synthetic sizes (10k, 50k or 100k) and sample counts
(5 or 10); it cannot accept an existing database path. It deletes its own checked
temporary directory afterward. Fixture generation/encryption is excluded from
query timings. The --label flag changes output metadata only, not application code.

The before receipt was captured before the production query rewrite, based on
checkpoint 74f44c8. Reproducing that historical baseline requires that source
plus the benchmark/helper files, rather than merely changing the label.
Local receipts are retained in outputs/validation:
report-performance-before-50k.json, report-performance-after-50k.json, and
dart-mcp-allocation-final.json. The first two include all first-query/warm
samples' summary statistics and query plans. There are no timing thresholds in
the correctness test suite; machine load and data shape affect measurements.

## Bank response buffering

A synthetic valid JSON object was padded with ASCII whitespace to 8 or 32 MiB,
received in 64 KiB chunks, and decoded in a worker isolate. Each method ran
three times in fresh Dart 3.14.2 Linux processes. These numbers isolate byte
accumulation and decoding; they do not measure provider latency, real transaction
object construction, UI responsiveness, or a native release build.

| Response | Metric | Generic integer list | Typed bytes + transfer |
| --- | --- | ---: | ---: |
| 8 MiB | Median processing | 415.06 ms | 84.93 ms |
| 8 MiB | Median peak process RSS | 352.00 MiB | 243.03 MiB |
| 32 MiB | Median processing | 1,634.28 ms | 205.77 ms |
| 32 MiB | Median peak process RSS | 832.27 MiB | 299.91 MiB |

Peak RSS includes the Dart VM and compilation overhead (starting RSS varied
around 191–203 MiB), so these are process measurements, not app memory promises.
`TransferableTypedData.fromList` still makes one bounded typed-byte copy;
the improvement avoids the much larger generic integer-list buffer and its
worker-isolate copying. The actual streamed body remains capped at 32 MiB.
Boundary acceptance/rejection, strict UTF-8, split multibyte text and retry
after an oversized response have HTTP regression coverage.

Reproduce in WSL with `dart run tool/benchmark_bank_buffer.dart`.
Evidence: `outputs/validation/bank-buffer-performance.json` and
`dart-mcp-buffer-rollover-scenario.json`.

## Interactive lantern

The controlled Flutter debug/headless workload uses 240 ambient ticks and three
warmed 300-frame CPU picture-recording trials. It compares the original controls
and renderer with the richer glass/flame/weather version. Every temporary
recorded picture is disposed; the production scene has bounded vector/gradient
caches, 48 wipe samples, and finite smoke/ember effects.

| Metric | Before | After | Change |
| --- | ---: | ---: | ---: |
| Widget rebuilds over 240 ambient ticks | 3,600 | 240 | 93.3% fewer |
| Focus control rebuilds | 960 | 0 | Removed from ambient frames |
| Footer text rebuilds | 240 | 0 | Removed from ambient frames |
| Median CPU drawing-command recording | 319.58 us/frame | 252.96 us/frame | 20.8% less |
| Mean recorded picture command bytes | 23,210 | 21,218 | 8.6% less |

These are CPU command-recording and widget-work measurements, **not GPU
rasterization or Windows FPS**. The total debug pump time is noisier and is not
used as a promised frame-rate improvement. Six deterministic visual captures
were byte-identical before/after the final gradient-cache refinement.

Reproduce the workload through the Dart/Flutter MCP using
`--test-path=test/ui/lantern_performance_test.dart`; the default `suite` label
does not overwrite the explicitly captured `before`/`after` receipts.
Evidence: `lantern-performance-comparison.json`,
`lantern-frame-work-before.json`, `lantern-frame-work-after.json`,
`lantern-cache-visual-fidelity.json` in `outputs/validation`.
