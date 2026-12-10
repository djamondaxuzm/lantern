# Lantern changes

## 0.6.1 preview - automatic self-employment income

- Enabling self-employment now defaults to using the selected annual income automatically. The estimate follows recorded income changes without retyping profit or entering a tax amount.
- Deduct an optional business-expense total from both the automatic business-profit base and the income-tax base once. Personal standard/custom deductions remain separate and do not reduce self-employment profit.
- Show the profit used and calculated self-employment tax directly. Keep manual mixed-income inputs for wages, spouse allocations and other income instead of assuming those are business earnings.
- Preserve previously saved self-employment inputs in manual mode. Tax profile format v2 reads v1 profiles without resetting the database or changing bank links; users can switch existing profiles to automatic mode.
- Move self-employment controls beside income, before personal deductions and tax payments. Automatic federal/California calculations do not require entering tax owed.

## 0.6.0 preview - offline annual tax estimates

- Open Tax estimate from Overview or Planning. Choose a calendar tax year, state and filing status independently of Overview filters.
- Treat recorded posted income as ordinary taxable income under an explicit assumption, with signed reversals and split-category review. Transfers, pending/review records, retired imports and excluded duplicates do not contribute. Manual annual income and additional expected income are available.
- Apply verified 2025/2026 federal and California rate schedules and basic standard deductions, or enter separate total federal/state deductions. Unsupported state calculations require a manual state estimate and never silently become zero.
- Estimate optional self-employment tax per spouse, remaining Social Security wage capacity, the half-SE-tax deduction, and Additional Medicare Tax. Business profit must already be included in the income total.
- Show annual estimated tax and separate federal/state balances after withholding and payments. Nonrefundable income-tax credits do not erase SE tax or California's high-income surcharge; a federal refund never hides state tax due.
- Save one profile per year inside the encrypted database. Schema v9 adds only the tax-profile table; existing financial records, bank links and credentials remain intact. Profiles travel in encrypted backups. Older releases cannot open a v9 database.
- No added dependency, server, bank API product, location tracking or tax-data upload. Rules are bundled and year-specific. This is a planning calculator, not tax-return preparation.
- Fix the release verifier's shutdown/inspection race and check the current database schema version when validating native packages.

## 0.5.2 preview - bank controls, offline planning and performance

- Disconnect one bank from its quick action or management card. The confirmation names the selected link; other banks and all saved financial records remain intact. Saved balances remain in totals unless separately excluded.
- Pause only the selected link before revoking access. Provider failures and encrypted-vault failures preserve retry information; acknowledgements must match the selected bank. Already-removed links can be cleaned up safely.
- Preserve offline bank names and keep restored saved history disconnected when its authorization has been removed. Do not cancel another bank's unfinished setup.
- Recover a lost disconnect response or app restart with bounded encrypted removal receipts. Completing an already-removed pending setup clears only that setup.
- Keep Disconnect all from claiming completion while an unresolved authorization remains; preserve that setup and allow targeted removal of known links.
- Review possible relinks against disconnected saved accounts as well as active links. Explicit replacement preserves old history; a selection-bound confirmation permits genuinely separate accounts with matching names.
- Receive bank responses in bounded typed-byte buffers and transfer raw bytes to the JSON worker, retaining the same 32 MiB limit and strict UTF-8 validation.
- Add Check missing accounts: read-only provider counts, import eligibility, consent/product metadata, actual transaction-update status, and a sanitized copyable support report. This distinguishes unavailable diagnostics from an empty account list.
- Select newly available loan accounts on the existing authorization, then use normal automatic balance updates without creating a duplicate bank link. Missing provider accounts cannot be manufactured by the app.
- Fix an existing-bank picker that could report success before a new selection was saved, and refresh quick removal actions immediately after a bank is authorized.
- Add a temporary what-if cash planner: choose a cash account, compare hypothetical income/outflows against saved recurring plans over 30/90/180 days, and inspect daily closing balances and a chosen cash buffer. Closing discards assumptions; actual financial records are never written.
- Transaction search reads only the filtered transaction page. It preserves current overview/goal/insight results, handles date rollover, and rejects stale full-refresh or pagination responses. Loading another page after midnight also refreshes the rolling date range before applying an offset.
- Limit category split validation to the report's date/account scope, preserving canonical split fallback and monetary results. See PERFORMANCE.md for measured results and limits.
- Refine the storm lantern with wipeable glass, ignition growth, brief smoke/embers, moving reflections and continuous wind-driven rain. Animation ticks repaint without rebuilding unchanged controls; geometry and effects remain bounded.
- No database schema change, dependency addition, new server requirement or new paid Plaid product.

## 0.5.1 preview — physical lantern controls

- Replace the lantern's sliders and switch panel with controls attached to its moving body: a brass wick wheel, ignition lever, and wind crown. Controls support drag, circular turns, scroll, keyboard and accessibility actions.
- Add layered steel and brass, curved glass reflections, responsive flame lean/flicker, ambient light, rain depth and a wet-surface reflection.
- Refine pendulum motion with smooth bounded fling speed, damped soft stops and eased wind. Flame motion continues while holding the lantern; backgrounding cancels a held pointer and pauses the scene without a catch-up jump.
- Keep the toy independent of financial data, with no network, image assets or new dependencies. Reduced motion retains direct positioning and all controls.
- No banking configuration, account selection or database migration changes in this release. The 0.5.0 loan import support remains in place; accounts absent from the bank/Plaid authorization screen still require provider investigation.

## 0.5.0 preview — bank recovery and spending overview

- Include authorized USD loan balances in debt and signed net worth. Loan accounts are balance-only; no loan transactions are invented. Repair access / add accounts now lets an existing bank authorization share additional accounts.
- Refresh usable balances even when transaction history is not ready, retaining the prior ledger and cursor and displaying a warning.
- Prevent a new authorization from silently creating another copy of the same known accounts. Stable provider identities can reuse the existing connection; heuristic matches require review.
- Manage bank connections shows live and saved accounts, per-bank failures, possible duplicates, and an explicit connection to keep. Excluding a duplicate pauses its sync and removes its accounts from current totals, spending reports, and goals without deleting records or revoking access. Restoration is explicit; unique history is retained, not merged.
- Retain installation-independent keys, connector identity, encrypted credentials, and pending authorization on updates. A new authenticated lock protocol safely recovers a crashed new-version connector while refusing to guess about older or foreign locks.
- Add Last 3 months / Last 6 months with calendar-aware boundaries, weekly/monthly buckets, zero-value gaps, and correctly spaced chart ticks.
- Add monthly category spending limits, editable amounts, exact remaining/over-limit progress, and refund credits. Goals use reviewed posted expenses across included accounts through today, independent of overview filters.
- Add an interactive category donut with the full category list and separate treatment of net-refund categories.
- Map detailed provider categories to useful labels such as Groceries, Restaurants, Coffee, Rent, Utilities, and Shopping, with readable broader fallbacks. Expose category corrections and reviewed merchant rules directly from Transactions; manual and rule categories remain protected during bank sync.
- Exclude trusted loan proceeds from earned income by classifying them as transfers. Uncertain proceeds require review. During migration, older unconfirmed provider-only loan-proceeds records are flagged for review without rewriting their money, dates, categories, or saved manual/rule/split decisions. Loan repayments are not blindly converted to transfers.
- Add a playable storm lantern from the app icon and Settings: drag or nudge it, adjust wind/brightness, switch the light, and reset. It respects reduced motion and pauses when hidden or backgrounded.
- Schema v8 adds goals and reversible bank exclusions; existing balances, source IDs, categories, and sync cursors remain in place. Schema6-to8 additions roll back together on a reserved-object conflict. Older application versions cannot open the upgraded database.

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
