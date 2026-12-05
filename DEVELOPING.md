# Developing Lantern

This is the source and verification guide. To use the portable Windows app, see
[INSTALL.md](INSTALL.md). Bank setup is separate and optional:
[BANK_SETUP.md](BANK_SETUP.md). Read [AGENTS.md](AGENTS.md) before changing code.

The application is branded **Lantern**, but its Dart package, application IDs,
credential namespace, and original storage identity remain `cashflow`/`Cashflow`.
Changing those identifiers requires a data and credential migration.

## Toolchain

| Tool | Requirement |
| --- | --- |
| Flutter and Dart | `pubspec.yaml` requires Flutter 3.50.0 or newer and Dart `>=3.13.0 <4.0.0`. The recorded Windows validation used Flutter **3.50.2 / Dart 3.14.2**. Use Flutter's bundled Dart SDK. |
| Windows native tools | Visual Studio with **Desktop development with C++**, MSVC x64 tools, Windows SDK, CMake, and C++ ATL support for the Windows plugins. The recorded build used Visual Studio 2022. VS Code alone is not the native compiler. |
| Git | Required to clone the repository and by Flutter tooling. |
| Node.js | Use **24.x** for the MCP client and optional private backend. The Windows backend scripts explicitly reject other major versions, even though `backend/package.json` has a broader engine range. |

Follow the official [Flutter Windows setup](https://docs.flutter.dev/platform-integration/windows/setup)
and [Flutter SDK installation](https://docs.flutter.dev/install) instructions.
Keep the SDK outside this checkout in a directory your user can write. Initial
SDK, package, engine, and SQLCipher native-asset downloads need network access;
a warm rebuild's timing does not represent a first installation.

From PowerShell, with access to the private repository:

```powershell
git clone https://github.com/djamondaxuzm/lantern.git
Set-Location -LiteralPath .\lantern
$env:FLUTTER_ROOT = Read-Host 'Path to the extracted Windows Flutter SDK, without quotes'
$env:PATH = "$(Join-Path $env:FLUTTER_ROOT 'bin');$env:PATH"
$env:PUB_CACHE = Join-Path $env:LOCALAPPDATA 'LanternDev\PubCache'
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
flutter --version
flutter doctor -v
flutter devices
node --version
flutter pub get
```

Resolve the Windows/Visual Studio errors reported by `flutter doctor`; Windows
must appear in `flutter devices`. If Flutter reports that plugin symlinks need
Developer Mode, enable it through Windows Settings. Keep `pubspec.lock` checked
in and start with `pub get`, rather than upgrading dependencies during setup.

The commands below run from the checkout root. `FLUTTER_ROOT` must remain set in
that terminal: the MCP client uses it directly, while PowerShell build helpers
also support Flutter on `PATH`. Their original workspace fallback is a local
convenience, not a prerequisite for a new clone.

## Code and data flow

```mermaid
flowchart LR
    UI[Flutter screens] --> C[AppController]
    C --> R[FinanceRepository requests]
    R --> W[Database worker isolate]
    W --> DB[(SQLCipher database)]
    V[OS credential vault] -->|device database key| W
    C -->|paired HTTP requests| B[Private bank backend]
    B --> P[Plaid]
    B -->|normalized bank changes| C
    W -->|verified encrypted snapshot| F[Portable backup file]
```

| Area | Responsibility |
| --- | --- |
| `lib/ui/`, `lib/app_controller.dart` | Screens, async workflow state, refreshes, and maintenance coordination. |
| `lib/domain/` | Money, calendar dates, import previews, account and report models. |
| `lib/data/finance_repository.dart` and its parts | Worker requests, migrations, transactions, reports, imports, history, reconciliation, and splits. |
| `lib/security/` | Database keys, encrypted opening/migration, portable backups, automatic backup rotation, and vault protection. |
| `lib/app_storage.dart`, `lib/workspace_recovery.dart` | Stable storage identity and selection of separately restored workspaces. |
| `backend/` | Optional authenticated bank proxy and encrypted token vault; it is not the local ledger database. |
| `tool/`, `test/` | MCP clients/servers, isolated native probes, benchmarks, and synthetic regressions. |

Money is stored as integer cents. Preserve signed account arithmetic, pending
versus posted activity, transfer neutrality, import replay receipts, and atomic
writes. Schema v6 validates application identity, version, required tables, and
canonical reserved views/triggers. Incompatible or corrupt data must fail closed,
not be reset. Migration and recovery fixtures must never use someone's personal
database or bank credentials.

## SQLCipher and credential storage are required

The native-assets hook in `pubspec.yaml` selects the encrypted SQLite build:

```yaml
hooks:
  user_defines:
    sqlite3:
      source: sqlcipher
```

Keep this hook. The locked `sqlite3` package is currently **3.9.2**; its native
assets supply SQLCipher rather than a system SQLite library. `PRAGMA key` alone
does not turn vanilla SQLite into an encrypted database. The application checks
`cipher_version` and fails if the required cipher is unavailable.

For a Windows release, the packaging helper requires this binding in
`build/windows/x64/runner/Release/data/flutter_assets/NativeAssetsManifest.json`:

```json
"package:sqlite3/src/ffi/libsqlite3.g.dart": ["absolute", "sqlcipher.dll"]
```

Do not replace that DLL with an arbitrary SQLite build or remove DLLs because
their names look redundant. The current helper excludes an old `sqlite3.dll`
only when the current native-assets map does not reference it. Native versions,
licenses, and verification evidence are recorded in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and
[VALIDATION.md](VALIDATION.md).

The Windows secure-storage dependency is deliberately overridden with
`third_party/flutter_secure_storage_windows` (upstream 4.2.2, local patch
`4.2.2+lantern.1`). Its patch preserves ciphertext on failures, rejects malformed
maps, and publishes flushed writes atomically. The app additionally locks the
complete read/modify/write operation across processes. It does not change DPAPI's
cryptography. Read [the patch and provenance](third_party/flutter_secure_storage_windows/LANTERN_PATCH.md)
before updating or removing the override.

`initializeAppStorage()` pins both database and Windows vault lookup to the
original `%APPDATA%\dev.djamondaxuzm\Cashflow` identity. Keep startup initialization
before either subsystem opens. Missing keys or corrupt vaults are recovery
conditions; deleting the vault or generating a replacement key is not a repair.
Portable passphrase backups and device-bound database files have different
recovery properties; see [SECURITY.md](SECURITY.md).

## Routine verification through MCP

Use the [official Dart/Flutter MCP server](https://docs.flutter.dev/ai/tools#dart-and-flutter-mcp-server)
through the repository's Node client. This client starts the SDK's `dart mcp-server`
over stdio, discovers tool schemas, and calls analysis/test tools. It needs no npm
dependencies or global editor configuration.

```powershell
node .\tool\dart_mcp_client.mjs --discover
node .\tool\dart_mcp_client.mjs
```

The second command analyzes `lib` and `test`, then runs the Flutter test suite.
Results are written under `outputs/validation/`, including
`dart-mcp-checks.json` and test event logs. A failed command or failed test is not
verification success. Focused checks are available when the change warrants them:

```powershell
node .\tool\dart_mcp_client.mjs --security
node .\tool\dart_mcp_client.mjs --ui
node .\tool\dart_mcp_client.mjs --test-path=test/data/ofx_import_test.dart
```

A focused run's analyzer scope is narrower than the full run. Widget tests use
synthetic data and cover responsive workflows; some save preview images under
`outputs/previews`. Do not substitute desktop clicks for these checks.

The separate financial MCP smoke client exercises the real repository through
the custom server's stdio protocol, using temporary fixtures only:

```powershell
dart run --verbosity=error tool/mcp_smoke.dart
```

`scripts/Configure-Mcp.ps1` can generate machine-local MCP launch configuration
from the selected SDK. It refuses to overwrite differing configuration. Its
generated `.codex/config.toml` contains local absolute paths and stays ignored;
do not commit another developer's machine configuration. `dart_mcp` remains a
development dependency; neither MCP server is part of the consumer runtime.

For the private backend's fake-provider checks:

```powershell
Push-Location -LiteralPath .\backend
try {
    node --test
} finally {
    Pop-Location
}
```

The backend uses Node built-ins, so no npm install is required. These checks do
not authorize or test a live bank connection. See [VALIDATION.md](VALIDATION.md)
for recorded counts and limitations instead of treating them as promises for a
future revision.

## Native security and packaging check

Changes to the vault, cipher binding, native plugins, runtime DLLs, or storage
identity need a real native check in addition to fixtures. The dedicated probe
uses isolated synthetic storage; the normal application does not.

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
& .\scripts\Build-Windows-Probe.ps1
$env:CASHFLOW_PORTABLE_DIR = Read-Host 'Paste the synthetic probe folder printed above, without quotes'
try {
    node .\tool\dart_mcp_client.mjs --packaging
} finally {
    Remove-Item Env:\CASHFLOW_PORTABLE_DIR -ErrorAction SilentlyContinue
}
```

This checks the real Windows vault, encrypted repository reopen, native library
loading, and bundled C++ runtime against a separately marked artifact. Its
`Windows-security-probe-*` folder is **not a consumer build** and must never be
distributed. The probe and consumer use the same underlying Flutter release
build tree, so explicitly rebuild `lib/main.dart` through the consumer helper
after probing. Do not ZIP the raw `build` folder.

The MCP client's `--runtime` mode launches the normal application and can open
its normal data. It is not the isolated probe and is not the routine test command.

## Build and run Windows

```powershell
& .\scripts\Build-Windows.ps1
```

The helper gets dependencies, analyzes, runs tests, and explicitly builds
`lib/main.dart` in release mode. It creates a fresh
`outputs/Lantern-<version>-Windows-<timestamp>-<suffix>` folder and matching ZIP,
then prints their paths. This is a **portable distribution**, not an MSI/setup
installer. Preserve its `data` folder and DLLs beside `Lantern.exe`.

If the same unchanged revision already passed the full MCP checks, packaging can
reuse that evidence with `Build-Windows.ps1 -SkipChecks`. This explicitly skips
analysis/tests; it does not skip compiling the normal application. The helper
finds application-local Microsoft C++ runtime files through Visual Studio's
`vswhere`, copies them from `VC/Redist/MSVC`, and verifies their hashes. It never
harvests runtime DLLs from `System32`.

To launch the normal development application:

```powershell
& .\scripts\Run-Windows.ps1
```

This uses the normal local data location. Use tests and the isolated probe when
checking migrations or destructive failure scenarios; do not use personal data
as a fixture. Keep logs, database files, encrypted vault files, SDK/cache folders,
builds, signing material, and real credentials out of commits.

## Other platforms and dependency changes

Windows x64 is the release-tested target. Android and iOS runners are present,
but that does not establish mobile release readiness. Android requires its SDK
and Java 17 tooling; the current app has a minimum API of at least 24 and the
release configuration still uses a **debug signing key**. Configure proper
signing and perform device/plugin/security checks before distributing it.

iOS requires a Mac, Xcode, an appropriate signing identity, and validation of
Keychain entitlements and native plugins. The checked-in runner uses Flutter's
generated Swift package integration and declares iOS 15.0. Linux/WSL is a
development preview path, not a validated distribution; a Linux Flutter SDK
cannot build the Windows runner. Neither mobile store publication nor a bank
subscription is supplied by this repository.

Dependency updates need particular care around the SQLCipher native hook and
manifest, the vendored Windows vault patch, `path_provider` storage identity,
the pinned `file_picker` API, direct `material_ui` imports, and SDK MCP command
flags/tool schemas. Review the lockfile diff, rerun the relevant invariant and
native checks, and update licenses when the shipped native versions change.
Never remove a security override or database validation to make an upgrade pass.
