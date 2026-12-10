# Verification status - December 10, 2026

Windows x64; Flutter 3.50.2, Dart 3.14.2 and Visual Studio 2022. Measurements below
come from this development machine and synthetic records, never a personal or
connected bank database. `Cashflow` remains the internal project name.

## 0.6.1 automatic self-employment income - December 10, 2026

The complete WSL official Dart/Flutter MCP suite passed **478 tests, zero
failures, five Windows-specific skips**, with clean lib/test analysis.
Fourteen added regressions cover automatic business income and refresh,
business expenses reducing both bases once, personal deduction separation,
manual annual income replacement, tax thresholds and wage caps, inactive
manual overrides, strict v1/v2 profile compatibility, encrypted restore,
save/reopen, and the one-click correction for a saved zero manual profit.

Responsive synthetic previews were inspected at 390 and 1280 pixels. Enabling
self-employment for the fixture's $60,000 recorded income produces $8,477.73
of self-employment tax without entering profit. Adding $5,000 of business
expenses produces $55,000 of profit and $7,771.25 of SE tax; later income
refreshes both figures without rewriting the saved profile.

Evidence: `outputs/validation/dart-mcp-wsl-v061-final.json` and its event file;
`outputs/previews/tax-auto-390.png` and `tax-auto-1280.png`.
The native Windows focused MCP suite passed **63 tests, zero failures or
skips**, including the updated calculation/profile/repository checks and all
five Windows protected-storage checks, with clean focused analysis. Evidence:
`outputs/validation/dart-mcp-windows-v061-final.json`. Native bindings and the
database schema are unchanged; the 0.6.0 release-runtime probe below is historical,
not a newly executed probe for this patch.
All checks use temporary synthetic records. No personal database or real bank
credentials were opened. The existing state/year coverage limits still apply.

## 0.6.0 offline annual tax estimates - December 9, 2026

The complete WSL official Dart/Flutter MCP suite passed **464 tests, zero
failures, five Windows-specific skips**, with clean lib/test analysis. The
native Windows focused suite passed **52 tests, zero failures or skips**,
including all new tax calculation/storage tests and the five Windows vault
checks. All fixtures were temporary and synthetic; no personal financial
database or live bank credentials were opened.

The 56 new tax checks cover independently sourced 2025/2026 federal brackets,
California published schedules/examples, deduction replacement, per-authority
overpayments, unsupported-state propagation, optional per-spouse SE wage caps,
Additional Medicare thresholds, surcharge/credit separation and exact amounts.
They also cover encrypted profile persistence, v8-to-v9 migration preserving
bank metadata and ledger identity, reserved-object rollback, malformed data,
portable backup/restore, signed income reversals, valid/stale splits, pending
and review exclusions, duplicate-bank exclusions and calendar-year boundaries.

Responsive widget checks pass at 390 and 1280 pixels. The reviewed screenshots
are generated from synthetic figures. Workflow tests cover save/reopen/reset,
live income refresh, explicit manual income replacement, unsaved navigation,
canceled year selection, inactive invalid inputs and unavailable current-year
rules. A federal overpayment remains separate from a California bill.

Resolved during verification: manual annual income previously retained an
additional-income amount, canceled dropdown changes could mislabel the active
year, inactive inputs could block calculation, and tax-card controls needed
their own Material ancestor. The final full run includes these corrections.

Evidence: `outputs/validation/dart-mcp-wsl-v060-final.json`,
`dart-mcp-windows-v060-final.json`, `dart-mcp-tax-storage.json`,
`dart-mcp-tax-calculations.json`, and their referenced event files.

The isolated Windows release probe also passed **1/1** through MCP: real DPAPI,
stable isolated storage paths, SQLCipher, schema-v9 reopening, exact balances,
app-local C++/database DLLs and temporary-fixture cleanup. The test helper now
accepts an explicit, bounded module-inspection window so its normal automatic
exit cannot race DLL enumeration. Standalone report mode still exits normally.
Evidence: `dart-mcp-packaging-v060.json` and
`portable-runtime-probe-v060.json`. No normal consumer application was launched
during these checks.

Tax estimates are not return preparation: automatic ordinary-income coverage
is federal/California plus the documented zero-ordinary-income states for
2025/2026. Other states require a manual amount; unmodeled credits, deductions,
local/investment taxes and residency cases are disclosed in the app and guide.

## 0.5.2 bank controls, planning and performance - December 7, 2026

The complete WSL official Dart/Flutter MCP run passed **408 tests, zero failures,
five Windows-specific skips**, with clean lib/test analysis. The final native
Windows focused run passed **35 tests, zero failures or skips**, covering
protected storage, managed connector lifecycle, bank recovery, scoped allocation
queries and bounded HTTP responses. The complete connector suite using the
bundled Windows Node 24.23.0 passed **108 tests**; the WSL connector run passed 107.

The Windows release storage probe passed with a clean exit: actual DPAPI
round-trip in an isolated synthetic profile, pinned legacy storage path and
shared vault lock, SQLCipher, schema-v8 reopening, an exact 8,766-cent balance,
and complete temporary-fixture cleanup. A loaded-module audit confirmed all
three Microsoft C++ runtimes and SQLCipher came from the probe folder, with no
loaded vanilla SQLite. The report-mode development probe now exits itself after
writing its completed result; MCP inspection mode remains available separately.

Coverage added in this pass includes:

- Targeted disconnect, incorrect acknowledgments, retry after a lost HTTP
  response, encrypted-vault reopening and cleanup after app restart. Other banks,
  saved balances and transaction/classification identities remain intact.
- Relinking disconnected saved accounts, atomic replacement rollback, and
  one-use separate-account confirmations bound to the reviewed selection.
  Canceling that review keeps the picker open. Unresolved global-disconnect
  recovery preserves both pending setup and known authorizations.
- Read-only missing-account diagnostics: strict response identity/counts,
  incomplete versus empty results, redacted support fields and explicit
  follow-up account selection without automatic reauthorization.
- Search/refresh/pagination races, workspace changes and midnight rollover.
  Search retains valid overview/goals/insights and does not run unrelated reads.
- Exact equivalence between scoped and canonical allocations, including invalid
  or stale splits, refunds, pending/review flags, retired rows, excluded duplicate
  accounts, date/account filters and category detail pagination.
- Exact 32 MiB HTTP body limits, retry after oversized responses, multibyte text
  and malformed UTF-8 rejection.
- Temporary 30/90/180-day cash scenarios: one-account scope, recurrence/skips,
  exact bounded amounts, day-end cash buffers, editing/refunds/reset/discard,
  responsive layouts and chart pointer/date alignment. No scenario writes data.
- Direct glass wiping, ignition/extinguishing effects, rotated hit regions,
  keyboard/accessibility controls, pause/idle/reduced-motion behavior and
  continuous rain drift. Six cache-refinement image comparisons were identical.

All financial fixtures and bank providers were synthetic. No personal database
or live bank credentials were opened. The one-time live account diagnostic still
requires the owner's explicit authorization; no exact upstream loan-availability
cause or successful real loan sync is claimed. No new paid Plaid product,
database migration, shared cloud service or dependency was introduced.
Removal receipts are bounded additive metadata inside the existing encrypted
connector vault; old vaults remain compatible.

Measured repository, byte-buffer and lantern workloads are documented with
before/after values and limitations in [PERFORMANCE.md](PERFORMANCE.md).
Short-range reports improve substantially; broad reports retain the original
path. A paired broad SQL sample was 4.2% slower, and no universal speedup is
claimed. Headless drawing-command measurements are not Windows GPU/FPS results.

Evidence in outputs/validation: dart-mcp-wsl-v052-final.json,
dart-mcp-windows-v052-final.json, backend-windows-v052.log,
portable-runtime-probe-v052-final.json, windows-runtime-modules-v052.json,
dart-mcp-bank-relink-final.json, dart-mcp-allocation-final.json,
dart-mcp-buffer-rollover-scenario.json and the named performance receipts.
Consumer ZIP/runtime integrity is recorded separately in consumer-package-v052.json.

This remains a Windows preview. Mobile devices, clean second-PC installation,
release signing and actual institution access were not newly verified.

## 0.5.1 physical lantern controls — December 7, 2026

The complete WSL official Dart/Flutter MCP run passed **295 tests, zero failures,
five Windows-specific skips**, with clean analysis of lib/test. The focused
motion and control runs also passed (9 motion tests and 10 UI tests).

Coverage includes rotating/moving hit regions, wheel turns, scrolling, keyboard
and accessibility actions, second-pointer rejection, cancellation, short-dialog
dragging, background/hidden pause, reduced motion, flame fade and idle shutdown. A reproduced idle-wind defect now
passes: turning the crown restarts weather while the control is still held.
Motion checks cover bounds, long randomized runs and 30/60/120 Hz consistency.
Rendered previews were inspected at 390 and 1280 pixels, plus animation frames;
the weather fills the scene without vertical seams. Particle counts and renderer
caches are bounded. This is functional verification, not a native GPU benchmark.

This update changes the decorative lantern only: no database schema, bank
configuration, credential paths, account-import logic or dependencies changed.
The native security/backend results below apply to the unchanged 0.5.0 code;
they are not claimed as newly rerun checks for 0.5.1. No personal data was opened.

Evidence in outputs/validation: dart-mcp-wsl-v051-final.json,
dart-mcp-lantern-motion-refinement.json and dart-mcp-lantern-physical-controls.json.
Windows package verification is recorded separately in consumer-package-v051.json.
The user's Monterey loan remains absent from Plaid's account-selection screen;
this release does not claim to resolve that upstream availability issue.

## 0.5.0 bank recovery, spending and lantern checks — December 6, 2026

The final WSL official Dart/Flutter MCP run passed **284 tests, zero failures,
five platform-specific skips**, with clean analysis of lib/test. Native Windows
focused MCP checks passed **15 tests, zero failures or skips**. The complete
backend suite using the bundled Windows Node 24.23.0 passed **69 tests**.

The separate Windows release probe passed **1/1**: actual DPAPI round-trip,
stable original vault location and lock, SQLCipher, schema-v8 reopening,
exact 8,766-cent balance, bundled Microsoft runtimes, no loaded vanilla SQLite,
and synthetic-fixture cleanup.

New regression coverage includes:
- $25 savings plus $10,000 debt = -$9,975 net worth; lender credits retain their sign.
- Loan-only balance refresh with null cursor, transaction-download failure after
  partial pages, preserved pending history, stale cursor rejection and safe retries.
- Duplicate identity false positives, saved-public-token retries, metadata-save
  rollback, per-bank failures, and no automatic heuristic account merging.
- Atomic explicit replacement of a broken connection by an already-authorized
  duplicate; late import failure rolls back selection, balances and exclusion.
- Reversible duplicate exclusion from accounts, reports, goals and historical
  chart values; raw transactions and per-account observations remain available.
- Schema6-to8 migration, reserved-object rollback, custom-object preservation,
  encrypted backups and narrow review of uncertain legacy loan proceeds.
- 3-/6-month boundaries, short months, leap years, DST, graph bucket alignment,
  category refunds, monthly spending progress, split allocations, and protected
  manual/rule categories.
- Storm-lantern drag bounds, controls, reduced motion, hidden/background pause,
  and disposal; previews inspected at 390 and 1280 pixels.
- The complete run reproduced an autocomplete overlay blocking Save; suggestions
  now avoid the dialog footer, with an explicit one-click-save regression.

Windows backend tests include live-writer exclusion, process-crash lock recovery,
simultaneous recovery attempts, tampered/wrong-key/legacy lock refusal, and
encrypted connection/session persistence between separate installation folders.
All bank fixtures use fake providers; no personal database or real credentials
were used.

Evidence in outputs/validation: dart-mcp-wsl-v05-final.json,
dart-mcp-windows-focused-v05.json, dart-mcp-packaging-v05.json,
portable-runtime-probe-v05.json, backend-windows-v05.log, and consumer-package-v05.json.
Individual feature receipts and 390/1280 previews are retained alongside these.

Limits: live provider loan coverage still requires user authorization;
no mobile native build or app-store submission was performed. Replacing a
connection in Manage requires a new Item already authorized at the connector.
Old unique history is retained but excluded, not guessed into the replacement.
Legacy empty credential locks are never automatically assumed stale.
This is a Windows preview; test results are not a guarantee of defect-free software.

## 0.4.0 local connector checks — December 6, 2026

WSL Ubuntu, Flutter 3.50.2 / Dart 3.14.2, Node 24.23.0. The complete official
Dart/Flutter MCP run passed **203 tests, 0 failed, 5 platform-specific tests
skipped**. MCP analysis of `lib` and `test` reported no errors. After the final
sample-to-personal startup fix and native fixture isolation, the focused MCP
run passed **25 tests, 0 failed, 0 skipped**, including the added app-controller
reopen test. The Node backend suite passed **30 tests, 0 failed**.

Coverage includes real loopback HTTP and Node subprocess startup/shutdown,
stable connector identity and keys across restarts, API-secret rotation,
sample-to-personal workspace switching, early process exit, missing runtime,
orphaned encrypted vault protection, multi-window settings conflicts, protected
settings rollback, abandoned HTTP-response cleanup, browser retry/resume,
explicit account selection, mobile setup limitations, and backup retention.
The full suite found and reproduced a non-Windows rotation defect: hard-link
publication left the original old backup behind. Exclusive no-replace moves
now pass both retention and existing-file preservation checks.

Evidence: `outputs/validation/dart-mcp-checks.json` and its test event file,
`outputs/validation/dart-mcp-focused.json`, `final-mcp-console.log`,
`lifecycle-mcp-console.log`, and the generated
`outputs/previews/local-bank-setup-390.png`.

**Windows verification:** all **18 focused native app tests** and all **30
backend tests using the bundled Node 24.23.0 executable** passed. The separate
release-probe MCP test passed (1/1): real DPAPI round-trip, original vault path,
shared lock, SQLCipher 4.20.0 / OpenSSL 4.1.0, schema v6 reopening, exact 8,766-cent
balance, app-local Microsoft runtime DLLs, and cleanup of synthetic fixtures.
No vanilla SQLite library was loaded. Probe compilation plus isolated packaging
took 69.5 seconds on this machine.

The first broad Windows MCP analyzer timed out before running tests; it is not
reported as a pass. The targeted native run and release probe above then passed.
The Windows build helper now disables Flutter's optional remote version check,
after that check attempted an unrelated SDK-wide Git history fetch.

Native evidence: `dart-mcp-windows-focused-v04.json`,
`backend-windows-v04.log`, `dart-mcp-packaging.json`,
`portable-runtime-probe.json`, `node-runtime-v04.json`, and
`windows-release-probe-build-v04.log` in `outputs/validation`. WSL reports are
preserved as `dart-mcp-wsl-v04.json` and
`dart-mcp-wsl-lifecycle-v04.json`.

**Release limits:** all checks use synthetic fixtures. No live bank was linked,
no real Plaid secret was used, and no personal financial database was opened.
Apple and Android native behavior was not exercised. The existing 0.3.0
download does not contain these changes. This 0.4.0 package is a preview.

## 0.3.0 completed checks — December 5

The combined official Dart/Flutter MCP run passed **182 tests, 0 failed,
0 skipped**, with a clean analyzer for `lib` and `test`. The run completed at
10:08 AM Pacific (18:08 UTC). All fixtures were synthetic and isolated from
personal databases. The separate Node 24 backend suite passed **27 tests,
0 failed, 0 skipped**, using fake HTTP providers only.

New coverage includes:

- Atomic schema v6 migration, preserved existing records/custom objects, and
  refusal of altered reserved schema views and revision triggers.
- Statement opening/closing arithmetic, inclusive dates, stale-preview rejection,
  saved verification invalidation and unchanged-bank-refresh stability.
- Reviewed two-sided transfer matching, unchanged account balances, provider
  corrections, and explicit unmatching.
- Exact category splits, category drilldowns versus parent totals, invalidated
  split repair after source corrections, persistent history and atomic guarded
  undo. Import replay receipts survive undo and restoration.
- Recorded net-worth snapshots, exact previous-period comparisons, bounded
  recurring suggestions, month-end anchors, and explicit reviewed planning.
- OFX/QFX limits, strict amounts/dates and stable-ID conflict/replay handling;
  CSV profile persistence, reordered headers and optional-profile corruption.
- Opt-in encrypted automatic backups, verified rotation, altered-file protection,
  workspace isolation, close-during-write behavior and restore compatibility.
- Responsive statement, split, transfer, insights and import/backup workflows.
  Search changes cannot cancel a successful write's snapshot/backup maintenance;
  closing Insights stops unnecessary hidden reloads.

The first combined pass exposed two new test-harness mistakes: a hard-coded CSV
header row was selected, and a statement assertion ran before its asynchronous
preview finished. The tests now use the preview's actual record number and wait
for the dialog's existing busy state. Production validation and exact arithmetic
assertions were retained. The complete rerun above passed.

The isolated Windows release probe then passed **1 packaging test, 0 failed,
0 skipped**, through MCP with a clean analyzer. It verified the real DPAPI vault
round trip, preserved legacy vault path, shared file lock, SQLCipher **4.20.0
community** and OpenSSL **4.1.0**. The new check also opened the actual
`FinanceRepository`, wrote synthetic activity, closed/reopened its encrypted
schema v6 database and confirmed the exact **8,766-cent ($87.66)** balance.
All synthetic fixtures were removed and the launched probe process stopped.

The bundled Microsoft C++ runtime loaded from the probe artifact; the native
assets map selected `sqlcipher.dll` and no vanilla `sqlite3.dll` loaded. Probe
compilation took **31.3 s**; build plus isolated copy took **34.04 s**. These are
warm development-machine measurements, not clean-PC install times. The normal
application is explicitly rebuilt from `lib/main.dart` after this probe before
consumer packaging; the two compiled Dart artifacts are checked to differ.

Current evidence: `dart-mcp-checks.json`, `final-v03-console.log`, the event file
named by that report, `backend-v03.tap`, `dart-mcp-packaging.json`,
`portable-runtime-probe.json`, `release-probe-build.json` and
`release-runtime-provenance.json` under `outputs/validation/`.

## 0.2.0 baseline checks

The earlier 0.2.0 combined Dart/Flutter MCP run passed **133 tests, 0 failed,
0 skipped**, with a clean analyzer. It covers integer-cent accounting, dates,
transfers, reconciliation/import cursors, backend parsing, controller races,
database/environment isolation, encrypted migration through schema v5, net worth,
CSV imports/exports, category rules, recurring plans, portable backup/recovery,
and responsive UI workflows. Completed December 5 at 11:27 UTC.

The financial audit includes a seeded 64-step mixed-source sequence compared
with an independent cents model, and a two-process SQLite race with 80 atomic
writes and 40 consistent previews. A stale final-row change rejected an entire
selected category batch without partial writes. Backup UI checks include a
wrong passphrase, duplicate restore callbacks, one recovered copy, and returning
to the original workspace. The formerly hanging UI cleanup was a fake/real
async-zone test-harness issue; bounded tests now complete successfully.

- Updated security suite: **39 passed**, including real SQLCipher DB/WAL encryption,
  wrong-key immutability, missing-key refusal, plaintext migration with matching
  totals/indexes/triggers/views, interrupted-swap recovery and protected-store
  failures. The added cases verify v5 encrypted portable backups, wrong passwords,
  tampered ciphertext, non-overwrite, schema/manifest checks, new-device keys,
  preserved ledger IDs/totals/import receipts/schedules/custom database objects,
  disabled restored bank links, stable storage paths after the Lantern rename,
  concurrent restored-copy registration, atomic preferences, failed-restore key
  cleanup, damaged-registry isolation and bounded temporary-file cleanup.
  Native Windows DPAPI fault tests additionally prove damaged ciphertext is not
  deleted, non-file paths fail closed, a blocked atomic rename preserves the
  original vault, an external process's lock times out, and concurrent map
  updates preserve all keys.
  Desktop-export regressions verify complete bytes, protected filename rejection,
  an existing destination appearing during streaming, and partial/oversized
  source cleanup. Windows uses a native no-replacement move; the POSIX hard-link
  branch is implemented but has not been executed on this Windows host.
  These overlap the combined suite; do not add the counts together.
- Windows native debug probe: real OS-vault round trip, encrypted reopening,
  expected SQLCipher 4.20.0/OpenSSL 4.1.0, zero runtime errors and verified exit.
- Final renamed **release-mode packaging check: 1 passed, 0 failed, 0 skipped
  through MCP**, with a clean analyzer. The Lantern executable used an isolated
  legacy Cashflow vault directory, acquired the shared vault file lock, completed
  a real DPAPI key round trip, reopened encrypted data and removed its fixtures.
  SQLCipher reported **4.20.0 community** and **OpenSSL 4.1.0**. All three C++
  runtime DLLs (**14.38.33135.0**) loaded from the artifact and matched the
  installed Visual Studio 2022 x64 redistributable source.
  The final native-assets manifest mapped the SQLite binding to `sqlcipher.dll`;
  module inspection confirmed that local DLL loaded and the stale `sqlite3.dll`
  present in the reused build folder did not. The check stopped its own process.
  Successful probe compilation took **35.0 seconds**; build plus isolated copy
  took **37.81 seconds**. These exclude SDK downloads and are not installer-time
  measurements. The first attempt caught and corrected a cached CMake install
  prefix left over from the Cashflow-to-Lantern rename.
- Final Node 24 backend suite: **27 passed, 0 failed**. Providers are fake HTTP
  fixtures; real Plaid login,
  bank availability and production authorization have not been validated here.
- Fixture MCP: eight tools, 30 calls, 12 deliberately invalid requests rejected,
  JSON-RPC-only stdout, explicit-close and disconnect cleanup verified.

The native probes use their own entry point and temporary data. They do not
open the normal application's databases. A normal production build must follow
any probe build before packaging; never distribute a marked probe folder.

## Schema v5 performance baseline (0.2.0)

50,000 synthetic transactions and 50,000 category-provenance rows on schema v5;
**20 warmed calls per operation**, including worker-isolate round trips.
Independent reference totals and posted balances matched.

| Operation | Median | Maximum observed |
| --- | ---: | ---: |
| Last-30-days report | 7.22 ms | 10.15 ms |
| First 50 transactions | 2.64 ms | 4.98 ms |
| Search, first 50 matches | 2.65 ms | 6.64 ms |
| Posted account balances | 14.73 ms | 17.74 ms |

The preceding encrypted benchmark measured 10.35/2.70/2.69/22.70 ms respectively.
No query code changed during this final audit; the lower observations show no
measured regression and should not be attributed to a new optimization.

The first encrypted bank-query implementation regressed to **314.25 ms** median
for balances. Indexed posted sums and sparse retired-entry lookups reduced it
to **22.70 ms (92.8% lower)** without stored summary totals or a larger cache.
This comparison is between the regressed and corrected encrypted implementation,
not proof that encryption itself improves speed. The earlier plaintext preview
measured 33.59 ms, but it used an older schema and different query work.

### CSV import

On the same schema v5 and 50,000-row fixture, reusing prepared statements reduced
atomic import time from **18.27 to 13.39 seconds (26.7% less time)**. Input was
2.10 MB; export was 6.34 MB. These are single samples per operation, not medians.

| CSV operation | Observed time |
| --- | ---: |
| Inspect 50,000 rows | 163 ms |
| Review preview | 1.87 s |
| Atomic import | 13.39 s |
| Export | 794 ms |
| Exact-replay preview | 1.95 s |
| Exact-replay commit | 374 ms |

Reference totals matched and replay added zero rows. Earlier schema v4 measured
9.49 seconds without persistent category provenance, so v5 is not claimed to be
faster than v4 overall. The retained category protections add write work.

### Earlier bank-import measurements

These measurements predate schema v5/category rules; they are retained as
baseline evidence rather than presented as timings of the final rules-enabled
bank importer.

| Encrypted bank import with 50,000 existing records | Observed time | Samples |
| --- | ---: | ---: |
| Initial 50,000-record import | 25.17 s | 1 cold sample |
| Repeat full 50,000-record payload | 26.15 s median | 3 |
| Correct 5,000 existing records | 3.08 s median | 5 |
| Empty incremental sync | 36.38 ms median | 20 |

The added indexes increased the measured 5,000-record correction time from
2.83 to 3.08 seconds (about 8.8%); first-import and full-repeat timings remained
similar. All reference totals and duplicate checks passed. Initial large imports
remain noticeably slower than small cursor deltas. These exclude network/provider
time, UI rendering and mobile performance; single cold samples are not precise
speedup estimates. The earlier v5 read benchmark above covers those balances;
the bank-import benchmark has not been rerun with category-rule provenance.

## Reproduce and interpret

- `node tool/dart_mcp_client.mjs`: official MCP analyzer and combined tests.
- `node tool/dart_mcp_client.mjs --security`: scoped encrypted-storage checks.
- `node tool/dart_mcp_client.mjs --test-path=test/offline_workflows_test.dart`:
  focused integrated backup/import/workspace checks.
- `node tool/dart_mcp_client.mjs --native-security`: isolated debug native probe.
- `scripts/Build-Windows-Probe.ps1`, then set `CASHFLOW_PORTABLE_DIR` to its
  marked output and run `node tool/dart_mcp_client.mjs --packaging`: isolated
  release/runtime check. It refuses normal app artifacts.
- `dart run tool/benchmark.dart` and `dart run tool/benchmark_bank_import.dart`:
  temporary encrypted fixtures, independently reconciled totals.

Raw evidence is ignored by Git under `outputs/validation/`: `dart-mcp-checks.json`,
`dart-mcp-security.json`, `dart-mcp-native-security.json`, `dart-mcp-packaging.json`,
`portable-runtime-probe.json`, `release-probe-build.json`,
`release-runtime-provenance.json`, `benchmark-encrypted-50000-v5.json`,
`benchmark-csv-50000-v5-baseline.json`, `benchmark-csv-50000-v5-optimized.json`,
`financial-oracle-mcp-checks.json`, `benchmark-bank-import-indexed.json` and
`backend-final.tap`.

## Schema v6 integrity overhead and page-cache comparison

The same encrypted 50,000-row CSV fixture took **29.683 s** to import after
adding revision tracking and undo history, versus **13.388 s** on schema v5.
A cache-only change (`PRAGMA main.cache_size = -16384`) reduced the v6 import to
**17.159 s**, **42.2% below the v6 default-cache run**. This still adds about
**3.77 s (28.2%)** compared with v5; it is not an overall v5-to-v6 speedup.
Each import is one synthetic sample, not a statistical median or UI latency.
Both v6 runs independently reconciled income, expenses and account balances;
reimporting the same file added zero rows. With the larger cache, preview took
1.530 s, export 0.499 s, and replay commit 0.316 s.

The main database page-cache target is now **16 MiB per open repository
connection**, allocated as needed rather than reserved up front. This is about
14 MiB above SQLite's usual default target, not a limit on total app RAM; CSV
previews, temporary tables, native bookkeeping and UI memory are separate.
SQLite documents these [page-cache semantics](https://www.sqlite.org/pragma.html#pragma_cache_size).
SQLCipher memory wiping, encryption, atomic writes, revision triggers, replay
receipts and undo guards remain enabled.

Before that cache change, schema v6's 50,000-row query benchmark (20 warm samples)
measured medians of **9.01 ms** for a 30-day report, **3.52 ms** for the first
transaction page, **3.65 ms** for a search page, and **12.63 ms** for balances.
These are repository round trips, not UI frame timings. No query code changed
in the cache experiment. Evidence: `benchmark-encrypted-50000-v6.json`,
`benchmark-csv-50000-v6.json`, and `benchmark-csv-50000-v6-cache16.json` under
`outputs/validation/`.

## Limits

Android/iOS devices, a clean second Windows computer, release signing, store
distribution and real bank authorization are not covered by these results.
Database encryption, protected credentials and the portable encrypted backup
and its UI are implemented and tested. The renamed native release probe passed
for 0.2.0; current 0.3.0 native evidence is listed with its completed checks above.
Cross-device automatic sync is not implemented.
The separate migration recovery snapshot requires the original device key—see
`SECURITY.md`.
Automated checks reduce risk; they cannot establish that every possible workflow
or future database is bug-free.
