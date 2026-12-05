# MCP development tools

Routine verification uses tools, not desktop clicking. Two local STDIO MCP servers cover different layers. No network listener or hosted service is needed, and neither server is included in the consumer app.

## Lantern financial workflows

`tool/mcp_server.dart` uses the official Dart MCP package and calls the same `FinanceRepository` and domain types as the app. It does not implement a second calculation engine.

| Tool | Purpose |
| --- | --- |
| `cashflow_new_fixture` | Create an empty or sample workspace in a new temporary directory |
| `cashflow_get_state` | Read balances, report totals, categories and paginated transactions |
| `cashflow_add_account` | Add an account with an exact opening balance |
| `cashflow_add_entry` | Add income, an expense, a refund, or a pending entry |
| `cashflow_update_entry` | Correct or post a transaction |
| `cashflow_transfer` | Move funds between two accounts atomically |
| `cashflow_delete_entry` | Delete a transaction, or both sides of a transfer |
| `cashflow_close_fixture` | Close and remove that temporary workspace |

All amounts use integer cents. `cashflow_add_entry` takes signed amounts: income positive, expense negative, expense refund positive, income reversal negative. Tool schemas define the exact arguments. Dates use `YYYY-MM-DD`; invalid calendar rollovers are rejected. Transfers require a positive amount and two different accounts.

The server never accepts a database path, cannot open the app's personal database, and only knows fixtures it created in the current process. Normal disconnect closes and removes its fixtures. Abrupt process termination may leave temporary files that can be removed later. This interface is for testing; it cannot make bank payments or contact a bank.

Run the server from the project with a configured Flutter SDK:

```sh
dart run --verbosity=error tool/mcp_server.dart
```

Or on this Windows development setup:

```powershell
.\scripts\Start-Cashflow-Mcp.ps1
```

The server consumes MCP JSON-RPC messages over stdin and responds over stdout. It is not an interactive command prompt. Logs must stay on stderr. Dependencies and analytics settings should be initialized before connecting an MCP client; `--verbosity=error` suppresses native build-hook progress output.

The executable protocol check is:

```sh
dart run --verbosity=error tool/mcp_smoke.dart
```

It starts the server as a child process, performs the MCP handshake, exercises all eight tools, checks financial invariants and invalid inputs, verifies JSON-RPC-only stdout, and verifies fixture cleanup on explicit close and disconnect.

## Flutter tests and runtime inspection

The official Dart/Flutter MCP server bundled with the Dart SDK provides analysis, the Flutter test runner, app launch/stop, and debug runtime inspection. Its available tools are discovered at runtime. Some, including `run_tests` and `launch_app`, require explicit enabling with this SDK; the project configuration enables those necessary development capabilities.

`tool/dart_mcp_client.mjs` is a small local MCP client used to verify the actual server. It sends tool calls over MCP and records structured results under `outputs/validation`, instead of simulating them with console output.

From the project directory, with Node.js installed:

```powershell
node tool/dart_mcp_client.mjs
node tool/dart_mcp_client.mjs --test-path=test/offline_workflows_test.dart
node tool/dart_mcp_client.mjs --runtime
node tool/dart_mcp_client.mjs --packaging
```

The first command runs analysis and app tests against synthetic fixtures. The runtime command launches normal app startup and must not be used on a personal profile for unattended verification, because startup migrates existing databases. Instead use `--native-security` for a standalone, isolated native vault/database probe. For release checks, build `scripts/Build-Windows-Probe.ps1`, set `CASHFLOW_PORTABLE_DIR` to its marked synthetic folder, then run `--packaging`. The packaging check refuses ordinary user-app artifacts. Always rebuild `lib/main.dart` before distributing a normal release after a probe build.

Set `FLUTTER_ROOT` to use another Flutter installation. The default SDK location is the existing local `Documents/Codex/tools/flutter` setup. The live inspection requires debug mode: the current official MCP release-launch path expects a debug service that a release app does not expose. The packaging check therefore launches the release executable from a test invoked through MCP.

Financial tests check the data layer; Flutter widget tests check screen interactions and responsive layout; widget-tree/runtime inspection checks the running debug application. A backend MCP call alone does not prove that a button or screen works.

## Codex configuration

On Windows, generate this project's configuration:

```powershell
.\scripts\Configure-Mcp.ps1
```

This creates `.codex/config.toml` for the Lantern repository only. It does not change global settings, project trust, or tool approval policy. The file contains local SDK paths and is ignored by Git. The script refuses to overwrite a different existing configuration. Internal tool and script names retain `cashflow` for compatibility.

Codex loads project MCP configuration for trusted projects. Open this Lantern source folder (currently `cashflow`) in Codex and restart its MCP connections when necessary. This existing chat can also use the checked-in MCP clients directly; writing a config file does not hot-inject new tool names into an already-running session.

References: [Flutter AI tooling](https://docs.flutter.dev/ai/get-started), [Dart MCP package](https://pub.dev/packages/dart_mcp), [Codex MCP configuration](https://learn.chatgpt.com/docs/extend/mcp?surface=cli).
