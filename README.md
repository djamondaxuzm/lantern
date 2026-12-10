<p align="center">
  <img src="assets/branding/lantern-icon.png" width="112" alt="Lantern app icon">
</p>

<h1 align="center">Lantern</h1>

<p align="center">See what came in, what went out, and what stayed.</p>

<p align="center">
  <a href="INSTALL.md">Install on Windows</a> ·
  <a href="USER_GUIDE.md">User guide</a> ·
  <a href="CHANGELOG.md">What's new</a>
</p>

Lantern is a personal cash-flow tracker for understanding your accounts, spending, income, and net worth. It keeps an encrypted SQLite database on your device. Manual entries, statement imports, reports, planning, and backups work without a server or subscription.

**Status: Windows preview.** See [installation options](INSTALL.md) for the portable Windows download and launch steps. Android and iOS layouts/runners are present, but device builds and store distribution are not validated.

## What you can do

| Understand your money | Keep the records useful |
| --- | --- |
| Track income, spending after refunds, and net cash flow. | Import CSV and OFX/QFX bank/card statements with review and duplicate checks. |
| See current assets, debts, and net worth across accounts. | Split a purchase among categories without changing its total. |
| Compare periods and drill into merchants and categories. | Match transfers and credit-card payments after reviewing both sides. |
| Build net-worth history from balances actually recorded. | Reconcile statement balances and revisit changed verifications. |
| Review possible recurring charges, paychecks, and price changes. | Apply merchant category rules and undo supported changes when safe. |
| Set monthly category limits and see progress. | Correct bank categories and create reviewed merchant rules. |
| View spending as a category donut over 1, 3, or 6 months. | Review duplicate connections without deleting history. |
| Plan bills/paychecks and try 30/90/180-day cash scenarios. | Keep hypothetical purchases separate from real records. |
| Estimate annual federal and supported state income taxes. | Calculate optional self-employment tax from recorded income, with business expenses, deductions and payments saved locally. |
| Inspect missing bank accounts and disconnect an individual bank. | Preserve saved history and make encrypted local backups. |

Plans and detected patterns never create real transactions automatically. Historical charts do not invent values from before Lantern recorded them. Money is stored in integer cents; the current version supports **USD**.

## Start here

1. [Extract the Windows ZIP and launch `Lantern.exe`](INSTALL.md#run-the-windows-preview).
2. Explore the sample records, then choose **Settings → Use my own data** for a separate personal workspace.
3. [Add an account and import a statement](USER_GUIDE.md#bring-in-your-transactions). Choose its opening balance carefully so imported history is not counted twice.
4. [Create an encrypted backup](USER_GUIDE.md#back-up-and-recover) before relying on the app for your records.

The [user guide](USER_GUIDE.md) covers everyday workflows, how totals are calculated, and what to check when a balance looks wrong.

## Optional bank connections

Bank syncing uses **your own Plaid account**. The updated Windows package manages its local connector automatically: open Accounts > Bank sync, save your Plaid client ID and Production secret once, then authorize a bank. Live authorization and actual institution availability have not been verified during development.

The backend is intended for one household. Provider access, eligibility, and possible charges are governed by your Plaid plan. The app explains credential setup and bank sign-in. [Bank setup](BANK_SETUP.md) also documents existing remote connectors and device requirements. Bank data may be delayed; opening the app does not guarantee an immediate refresh at the institution.

Each device keeps its own database. Sharing a backend does **not** synchronize manual entries, notes, categories, or plans between devices.

## Local data and recovery

- Sample, Plaid Sandbox, and personal records use separate encrypted workspaces.
- Ordinary database keys belong to the device's protected credential store. Copying the app folder or a `.sqlite` file is not a portable data backup.
- A `.lantern-backup` uses a separate passphrase and can restore a verified copy on another computer. Recovered copies stay separate and offline; they do not overwrite your main workspace or reconnect banks.
- Automatic backups are opt-in and run checks while Lantern is open. There is no closed-app backup service.

Read [Storage and security](SECURITY.md) for the protection boundaries and recovery details. Keep a backup outside the original device and keep its passphrase separately.

## Build and development

Lantern uses Flutter/Dart, SQLCipher SQLite, and an optional Node.js private backend. Routine development uses **Ubuntu WSL**, with Linux Git, Node, and Flutter. Follow [Development setup](DEVELOPING.md) for Bash commands, MCP verification, and the separate Linux SDK/cache.

Producing a Windows executable still requires a native Windows Flutter/Visual Studio toolchain, including C++ ATL. That is a separate release step, not a fallback for ordinary WSL development. The Windows packaging script runs analysis/tests, creates a fresh portable folder, bundles the required x64 runtime and guides, and prints the executable and ZIP paths. `-SkipChecks` is for packaging application code after its checks have already passed.

The Windows package bundles the Node runtime used by its local bank connector. Source development and separately managed backends still need Node.js. Android needs its SDK/JDK; iOS requires macOS/Xcode and signing. The Linux runner is for WSL development and is not release-tested. Internal `cashflow` identifiers and legacy storage paths remain to preserve existing data and keys.

| Reference | Contents |
| --- | --- |
| [Installation](INSTALL.md) | Run, update, move computers, and troubleshoot startup. |
| [User guide](USER_GUIDE.md) | Accounts, imports, reports, planning, checks, and backups. |
| [Bank setup](BANK_SETUP.md) | Optional private Plaid backend and connection flow. |
| [Development setup](DEVELOPING.md) | Prepare a checkout and run contributor checks. |
| [Architecture](IMPLEMENTATION.md) | Application layers, data flow, and storage versions. |
| [Validation](VALIDATION.md) | Tests and verification limits. |
| [Performance](PERFORMANCE.md) | Reproducible report/search measurements and their limits. |
| [Security](SECURITY.md) | Encryption, credentials, backups, and recovery. |
| [Development MCP tools](MCP.md) | Synthetic-fixture and Dart/Flutter verification tools. |
| [Third-party notices](THIRD_PARTY_NOTICES.md) | Native dependencies and license texts. |

Live bank authorization, release signing, clean second-PC testing, mobile device validation, and app-store submission remain outstanding. This is a development preview, not a deployed public banking service.
