# Lantern architecture

Lantern is a local Flutter/Dart finance app backed by SQLCipher SQLite. Windows is the validated desktop target; Android and iOS runners are present but require device validation. Internal package/storage identifiers remain `cashflow` to preserve compatibility. Helium is a separate project and is not modified here.

## Data flow

```mermaid
flowchart LR
  UI[Flutter screens] --> C[AppController]
  C --> W[Repository worker isolate]
  W --> DB[(Encrypted SQLite)]
  C --> V[OS protected key storage]
  Files[Local CSV / encrypted backups] --> W
  OFX[Local OFX/QFX files] --> W
  W --> Export[Native local export]
  C -. optional .-> B[Private household backend]
  B --> P[Plaid]
  B --> BV[(Encrypted credential vault)]
```

The main isolate owns interface state and protected-store access. One background isolate owns each database connection and all SQL work. Heavy JSON decoding and standalone backup verification also run outside the UI isolate. Amounts use bounded integer cents; dates are calendar values rather than timestamps.

`AppController` coordinates asynchronous reads using generation IDs, serializes user writes, tracks pending writes during close, and prevents financial edits during bank sync. Search, dates, account selection and pagination affect reports/transaction lists; they never change current net worth. Workers use parameterized queries, atomic transactions and explicit schema validation; incompatible files are not reset.

## Financial facts and classifications

Manual accounts use opening balance plus posted activity. Bank accounts use the provider-reported current balance, with recorded activity shown separately because imported history may be incomplete. Positive balances contribute to assets and negative balances to debt, including overdrafts and credit-card overpayments. Pending transactions do not enter posted cash-flow reports.

Income reversals subtract from income; refunds subtract from spending. Paired manual transfers update both accounts atomically and are excluded from income/spending. Bank or CSV statement-side transfers never fabricate a missing counterpart. Ambiguous imported financial classifications require review and remain excluded until resolved; their real amounts still contribute where appropriate to recorded account activity.

Category rules change only categories. Provenance protects manual and file-defined categories. Literal merchant matching uses explicit priority and optional account scope. Existing-history previews are transaction snapshots; commit rejects changes to the rule catalog or any selected record. Rules do not alter amounts, dates, pending status or unresolved financial review flags.

## Local workflows

- CSV documents are size/row bounded, parsed in the worker and retained under short-lived IDs. Explicit column/date mappings produce a preview. Commit uses the worker's retained facts, rechecks exact-file receipts and duplicate acknowledgments, and inserts all selected rows atomically. Closing the dialog releases retained buffers.
- CSV receipts prevent replay even after a row is intentionally deleted. A different export file has no universal stable bank transaction ID: potential duplicates must be reviewed. CSV exports honor the report date/account/search filters and escape spreadsheet formula text reversibly in Lantern's versioned format.
- Recurring plans are separate records, never ledger entries. Their calendar engine anchors month-end/leap-day dates, supports reversible skipped occurrences, and projects checking/savings/cash only. Forecasts are estimates that exclude unentered variable spending.
- Portable backups are SQLCipher snapshots protected by a separate passphrase. Full authentication/schema/integrity checks precede restoring to a new file and new OS-vault key. Backend credentials are excluded. Restored copies are registered and selectable; source databases are preserved and bank syncing is disabled in recovered copies.
- Desktop exports choose a folder and publish a uniquely named file without replacing existing files. Mobile exports use the system document provider. The interface exposes the final saved location.

- Spending goals are optional local category limits for the current calendar month. Actual spending is summed from valid category allocations through today, with refunds offsetting spending; pending and unresolved entries are excluded. Goals do not create transactions or change balances. Their calculation deliberately ignores report date, search and account filters.

## Storage versions

| Version | Additions |
| --- | --- |
| 1 | Manual accounts, transactions and paired transfers |
| 2 | Bank metadata, sync state/cursors, imported transaction facts |
| 3 | Manual asset/debt types and current-value adjustments |
| 4 | CSV replay receipts, recurring plans and skipped occurrences |
| 5 | Category rules and per-transaction category provenance |
| 6 | Semantic revisions, reconciliations, reviewed matches, category splits, guarded undo, OFX receipts, CSV mappings and observed net-worth history |
| 7 | Optional calendar-month spending goals by category |
| 8 | Reversible duplicate-bank exclusions and reporting-view filtering |
| 9 | Encrypted annual tax profiles; existing financial records are preserved |

Schema migrations are separate from plaintext-to-SQLCipher conversion. They preserve identity, rows, foreign keys and existing constraints; transactional validation refuses unsupported layouts. The schema-v3 account constraint widening preserves the original table definition, custom indexes/triggers/views and references. Later migrations add tables rather than rebuild the ledger.

Sample, Plaid Sandbox and personal data have separate encrypted files and keys. Recovered workspaces use unique IDs, files and keys. On Windows both database and DPAPI storage remain anchored at the legacy application support path despite the Lantern product rename.

## Integrity and insights

`ledger_read` remains one row per active financial transaction. `ledger_allocations`
substitutes valid category split rows for category reporting only; account balances,
cash-flow totals, merchants and recurrence detection still use the parent amounts.
Invalidated split drafts remain available for repair, while reports fall back to
the parent category and exact amount. No split creates another ledger transaction.

Reconciliation fingerprints an explicitly anchored statement period. Transfer
matching links two reviewed existing entries with opposite amounts and different
accounts. Provider corrections can invalidate either interpretation; identical
refresh metadata does not. Semantic revision triggers support atomic preview and
undo checks. Undo validates the complete affected batch and its dependencies before
restoration, retains import replay receipts, and never overwrites bank-owned facts.

Daily net-worth samples contain actual current account balances, with bank retrieval
ages; missing dates are not filled with fabricated history. Insights use one read
snapshot, bounded merchant/category groups and paginated details. Recurrence
detection scans at most 10,000 eligible observations over 1,100 days, requires at
least three consistent observations, and produces reviewed suggestions only.
Prior-period comparison uses the preceding equal number of calendar days.

## Optional bank path

```mermaid
sequenceDiagram
  participant App as Lantern
  participant Backend as Private backend
  participant Plaid
  participant DB as Local encrypted database
  App->>Backend: Pair and verify environment/instance
  Backend->>Plaid: Create hosted authorization
  Plaid-->>App: User completes bank authorization
  App->>Backend: Select accounts and request delta using saved cursor
  Backend->>Plaid: Paginated transaction sync
  Plaid-->>Backend: Added/modified/removed facts
  Backend-->>App: Normalized integer-cent delta + cursor
  App->>DB: Validate and commit facts + cursor atomically
  DB-->>App: Updated balances, reports and review state
```

The backend is for one household, not a multi-tenant public service. It holds developer secrets and encrypted access tokens, not a ledger cache. Existing remote connections store only their pairing credential in protected storage. The Windows app-managed connector additionally stores the user's own Plaid configuration in the OS vault and passes it to a bundled child process over stdin; the app generates local keys, chooses a loopback port, and starts/stops that process automatically. HTTPS is mandatory except loopback development. Automatic foreground checks are throttled; provider refresh timing is not a guaranteed live bank feed.

## Bank connection recovery and updates

Normal app updates replace the application package, not its support directory.
The app-managed connector keeps its encrypted Items, account identity metadata,
and unfinished authorization sessions in the existing profile. Saved database
selection, selected bank accounts, cursors and OS-vault credential identifiers
remain stable. Portable backup restore is a separate offline recovery operation
and does not recreate live authorization.

The connector records bounded institution/account identifiers, names, masks,
types and subtypes inside its encrypted credential vault. It does not persist
account balances or transaction history there. Review requests fetch account
details with at most four provider calls at once; a failed bank can still show
its saved local accounts without hiding the other banks. Account and persistent
IDs can establish a duplicate before public-token exchange, including when an
unfinished exchange is retried. Name/mask matches are review suggestions only;
ambiguous matches never silently choose an Item or revoke another authorization.

Duplicate exclusions are local, reversible records. A confirmed exclusion pauses
that connection's updates and filters its accounts and transactions out of active
balances, reports, goals and forecasts. Raw account/transaction rows, cursors,
category annotations and connector tokens remain saved. Restoring the connection
includes those records again and may reintroduce double counting. Exclusion does
not merge unique history into the connection being kept, and previously recorded
net-worth observations are not rewritten. The keeper must already be included
and successfully imported; chains of exclusions are rejected. For a broken old
connection and an unimported authorized replacement, an explicit review fetches
the new snapshot first, then saves its account selection, imports it and excludes
the old connection in one transaction. A failed fetch or local commit leaves the
old included balances and history unchanged. This path does not merge history.
Replacement currently requires a new Item that is already authorized. It does
not create a new authorization to replace a single revoked Item. Repair access
remains the first route for that case; when Plaid cannot repair or reuse the
existing Item, a separate explicit replacement-authorization flow is still
needed. Lantern does not automatically create or revoke Items to bypass that
provider state.

Current account balances are validated separately from transaction deltas.
Loans contribute signed debt balances without requesting unsupported loan
transaction history. If a known provider error interrupts transaction retrieval,
the app can commit fresh balances while preserving its previous ledger and
cursor. Partial pages are discarded. A complete supported-account delta and its
cursor are still committed together.

The Node credential vault holds an OS-owned guard through reads, queued saves
and final close. Windows uses an exclusive named pipe and Linux uses an abstract
Unix socket. Both are released by the OS on process exit. An authenticated,
versioned ownership marker permits recovery only for the same canonical vault
path/key after the guard is acquired. Empty legacy or unknown markers are never
guessed stale from timestamps or process IDs. Other platforms retain conservative
exclusive-file locking without automatic crash-lock recovery; see SECURITY.md.

## Native security dependency

The Windows secure-storage plugin is narrowly vendored from version 4.2.2. Its documented Lantern patch prevents destructive vault resets, preserves existing ciphertext on write failure and combines with an application-wide cross-process lock. It retains OS DPAPI encryption and the original namespace. See `third_party/flutter_secure_storage_windows/LANTERN_PATCH.md`, `SECURITY.md` and bundled licenses.

## Verification

Use the official Dart/Flutter MCP for analysis and tests. The fixture MCP operates only on temporary owned databases. Native probes use an isolated synthetic entry point and vault path; never launch the normal app unattended to test a migration. Always rebuild `lib/main.dart` after a probe before packaging. `VALIDATION.md` records results, benchmark limitations and remaining platform/provider work.

## Annual tax estimates

Schema v9 adds a strictly validated, bounded, versioned JSON profile per calendar year in the existing encrypted database. It does not alter ledger rows or connector credentials. All prior additive migrations and the tax-table migration share the existing atomic upgrade path; a reserved-object conflict rolls back the upgrade. Portable backups include tax profiles.

Tax profile JSON v2 adds the self-employment income-source flag and explicit business-expense total without another database-schema migration. Strict v1 parsing preserves already-enabled self-employment profiles in manual mode, including intentional zero profits and wage inputs. Previously disabled self-employment profiles default to the automatic flow when enabled. New profiles default to automatic income. Reading an older profile does not rewrite it; saving writes v2, which is preserved by encrypted backup/restore.

Tax income uses the same canonical ledger/allocation semantics as reports: signed income reversals and valid splits survive, while transfers, pending/review records, retired imports and excluded duplicate accounts do not count. The year query is independent of UI report filters. Profile/income requests use workspace identity guards; calculation itself is pure integer-cent arithmetic with pinned 2025/2026 rule sets. No network call or geolocation is needed.

Automatic self-employment explicitly treats all selected annual income as the user's own business income. Recorded income plus additions, or a manual annual replacement, minus the entered business-expense total produces both the SE profit and the ordinary-income basis; the income is never added twice and those expenses are never deducted twice. Profit is floored at zero, with loss limitations disclosed. Personal standard/custom deductions do not reduce SE profit. Manual mode retains the per-spouse net-profit and wage-cap inputs for mixed-income households and ignores automatic-mode expenses. Resolved profit and applied expenses are returned with the estimate so the UI shows the basis used, rather than a stale saved income amount.

The state registry distinguishes verified calculation, no general ordinary-income tax for the selected years, and an unknown state estimate requiring an explicit manual amount. Unknown is not zero. Separate federal/state balances prevent one authority's refund from concealing tax due to another.
