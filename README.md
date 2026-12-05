# Lantern

Track money coming in, money going out, and the combined value of your financial accounts. Lantern is built with Flutter, Dart, and encrypted SQLite. Your ledger, planning, imports, rules, and backups work locally without a server. The internal `cashflow` identifier is retained so existing storage and keys keep working.

Optional automatic bank connections use Plaid and a private backend. Live banks require your own Plaid Trial/Production account and a running backend; no real bank has been connected during development. Start with [BANK_SETUP.md](BANK_SETUP.md) if you want bank linking. Importing downloaded statements needs no service or subscription.

## Features

- Income, spending after refunds, net cash flow, activity and category charts, calendar date ranges, and account filters.
- Current net worth: positive cash/asset balances minus debts, across all accounts, independent of the cash-flow date filter. Linked balances update after bank sync; optional manual asset/debt values update when you edit them.
- Insights with recorded net-worth history, equal-length prior-period comparisons, merchant/category drilldowns and current debt balances. Historical points are actual saved observations, not invented balances before you started using Lantern.
- Recurring-charge/paycheck suggestions with the underlying transactions, observed amount changes and a reviewed plan editor. Suggestions never create transactions or plans automatically.
- Statement reconciliation using explicit opening/closing balances and inclusive period dates. Saved verifications show when their underlying records change.
- Reviewed transfer/card-payment matching across existing transactions; source amounts/dates remain intact and corrected matches are flagged for review.
- Exact category splits, plus change history and guarded undo for supported manual/import operations. Stale or dependent records cannot be silently overwritten.
- Searchable, paginated transactions; manual accounts and entries, refunds, income reversals, and paired transfers.
- CSV statement imports with explicit date/amount column mapping, preview, row selection, classification, and duplicate review. Exact-file receipts prevent the same rows being imported again; possible matches from other files require your decision.
- CSV exports honor the current date, account, and search filters. Text is escaped for spreadsheet safety; CSV is readable and does not replace a full backup.
- Saved CSV mapping profiles and local OFX/QFX banking/card imports with stable transaction-ID receipts. Unsupported currencies, investment statements and correction records are rejected for review.
- Password-encrypted portable backups, verified before restoration into a separate workspace. Originals remain available; recovered copies are listed in Settings. Recovery also works from the startup error screen when an original device key is missing.
- Optional automatic encrypted backups to a local desktop folder, with verified rotation of owned backup files. Checks run when opening the app and after successful changes; no closed-app service or mobile document-provider scheduling is installed.
- Recurring bills and paychecks with 30/90-day cash forecasts, month-end/leap-year recurrence, pause, and reversible skipped occurrences. Plans never create actual transactions or change net worth.
- Local merchant category rules with exact/contains matching, account scope, and explicit priority. Manual/file categories are protected. Applying rules to existing history requires a preview and confirmation; rules never change amounts or financial classification.
- Private-backend pairing, Plaid-hosted authorization, account selection, repair of existing authorizations, and explicit disconnect while retaining imported history.
- Update checks on open/resume, every 15 minutes while open, and manual refresh. Automatic checks are throttled to 15 minutes; manual retries to 15 seconds. This fetches Plaid's available data, not a guaranteed immediate refresh at the bank.
- Stable provider IDs and atomic transaction/cursor commits prevent duplicate replays or skipped updates. Corrections, pending replacements, and explicit removals are applied together.
- Bank amounts, dates, and pending state remain provider-owned. Your classification, category, and notes remain editable and survive syncs.
- Ambiguous payments/transfers/refunds are flagged for review and excluded from income/spending until classified. Balances still reflect their amounts.
- Separate encrypted files and keys for sample, Sandbox, and personal records. Sandbox data never enters the personal ledger.
- Responsive desktop and phone layouts. Windows is built and native-tested; Android/iOS device validation is outstanding.

## Windows use

Open **Overview → Explore insights & history** for comparisons, net-worth history
and recurring-charge suggestions. **Accounts → Check statements & transfers**
contains saved statement checks and reviewed matches. A transaction's menu has
**Split categories**, **Match transfer** or **Review match**. **Transactions →
Change history** exposes supported undo operations. **Settings → Local data
tools** contains CSV/OFX imports and manual/automatic encrypted backups.

Extract the entire portable ZIP and run `Lantern.exe`. Keep its adjacent DLLs and `data` folder. Close older previews before opening the update so their databases can be migrated safely. Locked, incompatible, or unreadable databases produce recovery messages instead of being reset. This is a portable app, not an installed Windows service.

Development commands from this project:

```powershell
.\scripts\Run-Windows.ps1
.\scripts\Build-Windows.ps1
```

Build scripts resolve Flutter from PATH, `FLUTTER_ROOT`, or the local SDK under `Documents\Codex\tools\flutter`. Native Windows builds need Visual Studio's C++ desktop tools and ATL. Packaging creates a fresh output folder and bundles Microsoft's x64 runtime; the exact executable and ZIP paths are printed.

After the same source revision has passed the official MCP checks, `Build-Windows.ps1 -SkipChecks` packages without repeating analysis/tests. The default command always runs them.

Bank setup additionally needs Node.js 24 LTS on the private backend machine. Node is not required for offline/manual app use. The backend belongs to one household, not unrelated public customers. A phone needs a private HTTPS route to it; phone localhost cannot reach a Windows PC.

Android needs its SDK and a compatible JDK; iOS needs macOS/Xcode and signing. The Linux runner is for WSL development and needs GTK and libsecret; it has not been release-tested. WSL cannot build the Windows runner.

## Storage and security

SQLCipher encrypts SQLite and its WAL. Random database keys and the backend pairing credential use the operating system's protected credential store. Secure-storage failure never falls back to plaintext. Compatible old databases migrate through a verified encrypted copy with crash-recovery files; records, balances, and schema identity are preserved.

Plaid developer secrets and bank access tokens stay on the backend. Its credential vault uses AES-256-GCM; Windows setup uses DPAPI and restricted permissions. Transaction history is stored on the device, not in a backend ledger. The backend only processes bank responses in memory. TLS validation remains enabled, redirects are refused, and nonlocal app-to-backend URLs require HTTPS. No analytics or bank-payload logging is added.

Settings shows the active database path. `sample.sqlite`, `sandbox.sqlite`, and `personal.sqlite` are independent. Internal storage names are retained for compatibility.

**Back up before depending on local storage:** ordinary database keys are device/account bound. Settings → Encrypted backup creates a portable `.lantern-backup` with a separate passphrase. Keep that file and its passphrase somewhere safe; losing both the device key and a usable portable backup makes the database unrecoverable. Migration recovery files still require the original device key. Read [SECURITY.md](SECURITY.md). Encryption cannot protect data from malware running in an unlocked user session.

Restored workspaces are deliberately offline: historical bank balances remain visible, but backend credentials are excluded and old sync cursors are cleared. Return to the main workspace for existing live connections. Manual records, notes, categories, and plans do not sync between devices.

## Financial rules

- USD only; no exchange rates or automatic investment/property valuation. Bank sync supports checking, savings, and credit cards. Additional assets or debts can be entered manually.
- Money is bounded integer cents. Decimal provider amounts are validated before conversion.
- Manual balances equal opening balance plus posted signed activity. Linked accounts display bank-reported balances; separately labeled recorded activity may cover only partial history.
- Net worth sums current signed balances. Credit-card overpayments count as positive assets and checking overdrafts as debt. A manual balance update changes valuation, not income or spending.
- Income is posted income less reversals; spending is posted expenses less refunds. Transfers/card payments, pending entries, and unresolved classifications are excluded from cash-flow totals.
- Last 30 days includes today and the preceding 29 calendar dates. Report end boundaries are exclusive tomorrow. Malformed updates do not advance sync cursors.
- Bank timestamps mean retrieval time, not a guarantee that the institution refreshed then. Failed sync keeps the last saved balance with an error/staleness indication.
- CSV imports add statement activity to the chosen manual account. If its opening balance was today's bank balance, use Update balance after importing history to reconcile it. Different CSV files may describe the same transaction; review duplicate candidates rather than assuming every bank exports a stable transaction ID.
- Cash forecasts start from checking, savings, and cash balances, excluding investment/property values, credit limits, and credit-card balances. They include only the plans you enter and can omit variable spending. A credit-card payment is a planned outgoing amount from its paying cash account. Skipping a planned occurrence does not mark any real transaction paid.
- Background SQLite and JSON processing keep heavy work off the UI isolate; transaction pages contain at most 50 rows.
- Repair uses Plaid update mode. Re-creating the same bank can consume another Trial Item and create separate history; use repair/recovery instead. Existing manual accounts are not silently merged with bank accounts.

## Verification and remaining work

The custom fixture MCP and official Dart/Flutter MCP cover real SQLite invariants, widget workflows, a simulated HTTP backend, and native protected-storage probes. [VALIDATION.md](VALIDATION.md) records tests and timings; [MCP.md](MCP.md) describes the tools. All tests use synthetic data.

Live Plaid authorization, hosted deployment, mobile builds, clean second-PC validation, signing, store submission, and cross-device synchronization remain unverified or unimplemented. Shared backend access does not synchronize manual records, notes, or categories between devices. This is a development preview, not a publicly deployed financial service.

## Source map

| Layer | Location |
| --- | --- |
| Screens and forms | `lib/ui/` |
| Workspace and sync coordination | `lib/app_controller.dart` |
| Backend HTTP client | `lib/banking/` |
| Money/date types and provider snapshots | `lib/domain/` |
| Schema, imports, transactions, reports | `lib/data/finance_repository.dart` |
| Encryption, migration, key storage | `lib/security/` |
| CSV, rules, and schedule persistence | `lib/data/finance_*.dart` |
| Calendar forecasting and CSV mapping | `lib/domain/` |
| Portable restoration and workspace selection | `lib/workspace_recovery.dart` |
| Private Plaid API and credential vault | `backend/` |
| Windows backend setup | `backend/windows/` |

## Feature references

The offline roadmap was informed by [Actual's backup/export workflow](https://actualbudget.org/docs/backup-restore/backup/) and [Money Manager Ex's CSV and scheduled-transaction tools](https://moneymanagerex.org/moneymanagerex/). Lantern's implementation is independent; it does not require their services.

Native notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and `licenses/`.

