# Developing Lantern

This is the source and verification guide. To use the portable Windows app, see
[INSTALL.md](INSTALL.md). Bank setup is separate and optional:
[BANK_SETUP.md](BANK_SETUP.md). Read [AGENTS.md](AGENTS.md) before changing code.

The application is branded **Lantern**, but its Dart package, application IDs,
credential namespace, and original storage identity remain `cashflow`/`Cashflow`.
Changing those identifiers requires a data and credential migration.

## Default environment: Ubuntu WSL

Use Ubuntu WSL for routine development: Git, source edits, formatting, backend
work, and compatible Dart/Flutter MCP checks. This is the owner's project
preference, also recorded in [AGENTS.md](AGENTS.md). A failed or unavailable Linux
tool is not permission to switch silently to PowerShell or Windows executables.

Use a **Linux Flutter SDK and Linux Node/Git inside WSL**. Do not point WSL at
`flutter.bat`, `dart.exe`, or a Windows SDK/cache through `/mnt/c`. Windows builds
and DPAPI integration checks still need a native Windows toolchain; that is a
separate, explicitly authorized release step, not the default development path.

## Toolchain

| Tool | Requirement |
| --- | --- |
| Flutter and Dart | `pubspec.yaml` requires Flutter 3.50.0 or newer and Dart `>=3.13.0 <4.0.0`. The recorded Windows validation used Flutter **3.50.2 / Dart 3.14.2**. Use Flutter's bundled Dart SDK. |
| Windows native tools, for separately authorized packaging | Visual Studio with **Desktop development with C++**, MSVC x64 tools, Windows SDK, CMake, and C++ ATL support for the Windows plugins. The recorded build used Visual Studio 2022. These are not prerequisites for Git or backend work in WSL. |
| Git | Required to clone the repository and by Flutter tooling. |
| Node.js | Use **24.x** for the MCP client and optional private backend. The Windows backend scripts explicitly reject other major versions, even though `backend/package.json` has a broader engine range. |

Follow the [Flutter SDK installation](https://docs.flutter.dev/install)
instructions for Linux when setting up WSL. The
[Windows setup guide](https://docs.flutter.dev/platform-integration/windows/setup)
applies only to the separate Windows packaging toolchain.
Keep the SDK outside this checkout in a directory your user can write. Initial
SDK, package, engine, and SQLCipher native-asset downloads need network access;
a warm rebuild's timing does not represent a first installation.

From an Ubuntu WSL terminal, with access to the private repository. If you
already have the checkout, enter it instead of cloning another copy:

```bash
git clone https://github.com/djamondaxuzm/lantern.git
cd lantern
read -r -p 'Path to your Linux Flutter SDK: ' FLUTTER_ROOT
export FLUTTER_ROOT
export PATH="$FLUTTER_ROOT/bin:$PATH"
export PUB_CACHE="$HOME/.cache/lantern/pub-cache"
export FLUTTER_SUPPRESS_ANALYTICS=true
command -v git node flutter dart
flutter --version
flutter doctor -v
node --version
flutter pub get
```

Keep `pubspec.lock` checked in and start with `pub get`, rather than upgrading
dependencies during setup. Resolve missing Linux dependencies reported by the
selected tools. Linux desktop preview additionally needs its compiler/build
dependencies, GTK and secure-storage dependencies, and an available display such
as WSLg. It is separate from headless source and backend work; no GUI launch is
needed to edit or publish the repository.

The commands below run from the checkout root. `FLUTTER_ROOT` must remain set in
that terminal because the MCP client uses it directly. Its original workspace
fallback is a local convenience, not a prerequisite for a new clone.

### Shared Windows checkout

WSL can edit the existing checkout under `/mnt/c`; these are the same files seen
by Windows. Do not run Windows and WSL package resolution/builds concurrently or
reuse a Windows `.dart_tool` package configuration as Linux verification evidence.
Use the Linux SDK/cache and resolve dependencies in the environment doing the
check. A separate checkout inside the WSL filesystem avoids sharing generated
tool state and can improve filesystem-heavy operations.

An existing NTFS checkout may contain CRLF files. Until its local Git settings
are aligned, use these read-only checks to avoid reporting every line ending as
a source edit:

```bash
git -c core.autocrlf=true status --short
git -c core.autocrlf=true diff --check
git -c core.autocrlf=true diff --stat
```

Do not normalize the entire checkout, reset files, or overwrite local changes to
hide those differences. GitHub authentication used inside WSL must work there;
do not assume Windows credential configuration is automatically shared.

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

```bash
node tool/dart_mcp_client.mjs --discover
node tool/dart_mcp_client.mjs
```

The second command analyzes `lib` and `test`, then runs the Flutter test suite.
Results are written under `outputs/validation/`, including
`dart-mcp-checks.json` and test event logs. A failed command or failed test is not
verification success. Focused checks are available when the change warrants them:

```bash
node tool/dart_mcp_client.mjs --security
node tool/dart_mcp_client.mjs --ui
node tool/dart_mcp_client.mjs --test-path=test/data/ofx_import_test.dart
```

A focused run's analyzer scope is narrower than the full run. Widget tests use
synthetic data and cover responsive workflows; some save preview images under
`outputs/previews`. Do not substitute desktop clicks for these checks.

The separate financial MCP smoke client exercises the real repository through
the custom server's stdio protocol, using temporary fixtures only:

```bash
dart run --verbosity=error tool/mcp_smoke.dart
```

The client selects the Linux Dart executable when run under WSL. Native
Windows/DPAPI tests are platform-specific; a Linux pass or skip does not verify
their Windows behavior. Report the actual platform and any skips or unavailable
checks. The historical Windows results in [VALIDATION.md](VALIDATION.md) are not
evidence that this revision's WSL suite has run.

`scripts/Configure-Mcp.ps1` is a Windows-only convenience helper, not a WSL setup
step. The Node MCP client above needs no generated editor config. Local
`.codex/config.toml` files contain machine paths and stay ignored; do not reuse
Windows executable paths in a Linux launch configuration or commit another
developer's configuration. `dart_mcp` remains a development dependency; neither
MCP server is part of the consumer runtime.

For the private backend's fake-provider checks:

```bash
(cd backend && node --test)
```

The backend uses Node built-ins, so no npm install is required. These checks do
not authorize or test a live bank connection. See [VALIDATION.md](VALIDATION.md)
for recorded counts and limitations instead of treating them as promises for a
future revision.

The Windows helpers in [BANK_SETUP.md](BANK_SETUP.md) protect production secrets
with Windows DPAPI. They are consumer setup instructions, not a reason to move
routine development out of WSL. Do not copy real credentials into fixtures or
invent a plaintext WSL substitute for that protected setup.

## Windows-only native security and packaging check

Changes to the vault, cipher binding, native plugins, runtime DLLs, or storage
identity need a real native check in addition to fixtures. The dedicated probe
uses isolated synthetic storage; the normal application does not. These checks
require Windows and **explicit authorization to leave the WSL development
workflow**. A Linux Flutter SDK cannot build the Windows runner or exercise DPAPI.

For that authorized release step, `scripts/Build-Windows-Probe.ps1` creates the
isolated probe artifact. Set `CASHFLOW_PORTABLE_DIR` to its printed output folder
in the Windows verification process, then run the MCP client's `--packaging`
mode there. Clear that environment variable afterward. These are Windows-only
references, not commands to execute automatically from WSL.

This checks the real Windows vault, encrypted repository reopen, native library
loading, and bundled C++ runtime against a separately marked artifact. Its
`Windows-security-probe-*` folder is **not a consumer build** and must never be
distributed. The probe and consumer use the same underlying Flutter release
build tree, so explicitly rebuild `lib/main.dart` through the consumer helper
after probing. Do not ZIP the raw `build` folder.

The MCP client's `--runtime` mode launches the normal application and can open
its normal data. It is not the isolated probe and is not the routine test command.

## Separately authorized Windows release

`scripts/Build-Windows.ps1` requires the native Windows Flutter/Visual Studio
toolchain. Do not call it from WSL as a fallback or assume invoking a Windows
executable through WSL makes it a Linux build.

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

The Windows-only `scripts/Run-Windows.ps1` helper launches the normal app and
uses its normal local data location. Use tests and the isolated probe when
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
