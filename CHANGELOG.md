# Lantern changes

## 0.4.0 — Unreleased - automatic local bank setup

- The Windows package includes a checksum-pinned Node runtime and its license.
- Build helpers skip Flutter's optional remote SDK-version check, avoiding an unrelated full-history fetch before packaging.
- In-app Plaid setup generates internal keys and starts the local connector automatically; existing remote settings remain under Advanced.
- Browser authorization resumes on return, with safe retries and explicit account-import confirmation.
- Protected settings updates use one lock with rollback and stale-window checks. Setup failures preserve previous connections.
- Local shutdown drains bank operations before closing the encrypted credential vault.
- Fix non-Windows backup rotation leaving old files behind. Exclusive atomic moves now preserve existing destinations and rotate verified backups correctly.
- No financial database schema, stored account identity, or historical transaction is reset.


## 0.3.0 preview — December 5, 2026

### Added

- Statement reconciliation with explicit period/opening/closing balances, exact difference checks and saved verification that detects changed underlying records.
- Reviewed transfer and credit-card-payment matching between existing entries. Matches never invent the other side or replace bank amounts/dates.
- Exact category splits with unchanged parent balances and cash-flow totals. Source corrections preserve invalid drafts and flag them for repair.
- Persistent change history and guarded undo for supported manual edits/deletions, splits and statement imports. Complete batches are checked before mutation; replay receipts remain after undo.
- Insights with actual recorded net-worth history, prior-period comparisons, category/merchant drilldowns and current debt balances.
- Conservative recurring-charge/paycheck suggestions with evidence, amount changes and a reviewed plan editor that preserves month-end anchors.
- Local OFX/QFX bank/card imports, immutable source facts, stable transaction-ID receipts, conflict review and saved CSV mapping profiles.
- Opt-in automatic encrypted desktop backups with workspace-specific policies, verification and safe rotation. No background service or new cloud dependency.

### Correctness and compatibility

- Atomic schema v6 migration retains existing financial records and adds the new metadata. Incompatible or damaged schemas are refused rather than reset.
- Identical bank refreshes no longer invalidate semantic verification; real provider corrections invalidate dependent matches/splits and remain visible for review.
- Closing the controller waits for financial maintenance and automatic backup work. Workspace switches settle the previous workspace's backup operations.
- An import's duplicate acknowledgments are restricted to the rows still selected, avoiding rejection after deselecting an acknowledged duplicate.
- Historical balances are actual observations only. Comparisons use equal calendar-day windows; recurring candidates and forecasts never create actual transactions.

Validation results and current performance measurements are recorded in VALIDATION.md.

### Performance

- Insights stop reloading when their page closes; transaction searches do not write balance snapshots or run backups.
- Database page-cache tuning reduced the new schema's synthetic 50,000-row CSV import from 29.68 to 17.16 seconds. Revision tracking and undo still make this slower than the previous schema's 13.39 seconds; all financial checks and encryption remain enabled.
- Category/merchant drilldowns and history lists are paginated. Recurring detection and OFX parsing have explicit input bounds; OFX duplicate checks use indexed transaction IDs.

## 0.2.0 preview — December 5, 2026

### Added

- Lantern branding and a geometric lantern app icon for Windows, Android and iOS.
- SQLCipher storage with separate sample, Sandbox and personal workspaces and OS-protected device keys.
- Optional private Plaid backend, account selection, incremental sync, reconnect and failed-update status.
- Current assets, debt and signed net worth; optional manual assets/debts and current-balance corrections.
- Local CSV mapping, import review, duplicate acknowledgments, exact-file replay protection and filtered exports.
- Local merchant category rules with explicit priority, protected manual categories and reviewed application to existing history.
- Recurring bills/paychecks, reversible skips and 30/90-day cash forecasts that never alter real transactions.
- Passphrase-encrypted portable backups, verified restoration into separate workspaces, recovered-copy selection and recovery from the startup error screen.
- Saved-file location display and copy action; safe desktop export to fresh files.

### Correctness and resilience

- Calendar-aware bank dates accommodate institution/device time-zone differences without permitting arbitrary future entries.
- CSV amount/date errors fail before commit; failed inserts roll back ledger rows, category metadata and replay receipts together.
- Single-sided statement transfers can be reclassified without damaging paired manual transfers.
- Category changes preserve balances, financial classifications, pending state and unresolved-review flags. Stale previews are rejected atomically.
- Monthly/yearly plans preserve their original day anchor through short months and leap years. Plans and manual valuations cannot inflate actual income/spending.
- Old schema constraints, IDs, foreign keys, indexes, triggers and views survive supported migrations. Unknown/incompatible databases are never reset.
- Lantern's visible rename retains both the legacy database path and the Windows key-vault path.
- A narrow Windows secure-storage patch removes destructive corruption resets, protects ciphertext writes and serializes credential access across app processes.
- Export collisions and partial writes preserve existing files. Backup passwords, corrupted ciphertext and missing keys fail safely.
- Repeated startup/recovery actions are guarded; closing waits for an in-flight write. Failed workspace switches retain the prior offline workspace and connection state.
- Windows packaging refreshes the old generated CMake install target after the rename, bundles the verified C++ runtime and excludes probe artifacts. The stale plaintext SQLite DLL is omitted only when current native assets do not reference it.

### Performance

- Database and heavy import work run in background isolates; transaction lists remain paginated.
- Indexed balance queries corrected the earlier encrypted-query regression.
- Reusing prepared statements reduced a synthetic encrypted 50,000-row CSV import from 18.27 to 13.39 seconds on the same schema and machine (single samples).
- See VALIDATION.md for complete results, sample counts and limits; timings exclude network/bank latency.

### Not yet verified or provided

- Actual Plaid authorization/bank availability, Android/iOS device builds, release signing and clean second-PC validation remain outstanding.
- No new cloud service is needed for the offline tools. Automatic bank linking still requires the optional private backend and a provider account.
- Backups are point-in-time copies. There is no cross-device synchronization; recovered bank history remains offline.
