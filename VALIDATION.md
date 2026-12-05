# Verification status — December 4–5, 2026

Windows x64; Flutter 3.50.2, Dart 3.14.2 and Visual Studio 2022. Measurements below
come from this development machine and synthetic records, never a personal or
connected bank database. `Cashflow` remains the internal project name.

## Completed checks

The final combined Dart/Flutter MCP run passed **133 tests, 0 failed,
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

## Encrypted database performance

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
speedup estimates. The current v5 read benchmark above covers current balances;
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

## Limits

Android/iOS devices, a clean second Windows computer, release signing, store
distribution and real bank authorization are not covered by these results.
Database encryption, protected credentials and the portable encrypted backup
and its UI are implemented and tested. The renamed native release probe passed
after the complete app suite; cross-device automatic sync is not implemented.
The separate migration recovery snapshot requires the original device key—see
`SECURITY.md`.
Automated checks reduce risk; they cannot establish that every possible workflow
or future database is bug-free.
