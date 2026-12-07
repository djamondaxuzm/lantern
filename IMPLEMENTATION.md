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

## Storage versions

| Version | Additions |
| --- | --- |
| 1 | Manual accounts, transactions and paired transfers |
| 2 | Bank metadata, sync state/cursors, imported transaction facts |
| 3 | Manual asset/debt types and current-value adjustments |
| 4 | CSV replay receipts, recurring plans and skipped occurrences |
| 5 | Category rules and per-transaction category provenance |
| 6 | Semantic revisions, reconciliations, reviewed matches, category splits, guarded undo, OFX receipts, CSV mappings and observed net-worth history |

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

## Native security dependency

The Windows secure-storage plugin is narrowly vendored from version 4.2.2. Its documented Lantern patch prevents destructive vault resets, preserves existing ciphertext on write failure and combines with an application-wide cross-process lock. It retains OS DPAPI encryption and the original namespace. See `third_party/flutter_secure_storage_windows/LANTERN_PATCH.md`, `SECURITY.md` and bundled licenses.

## Verification

Use the official Dart/Flutter MCP for analysis and tests. The fixture MCP operates only on temporary owned databases. Native probes use an isolated synthetic entry point and vault path; never launch the normal app unattended to test a migration. Always rebuild `lib/main.dart` after a probe before packaging. `VALIDATION.md` records results, benchmark limitations and remaining platform/provider work.
