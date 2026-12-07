# Lantern development

The owner prefers **Ubuntu WSL for development**. Use WSL for shell commands,
Git, editing tools, formatting, backend work, and compatible MCP checks. Do not
silently switch to PowerShell or Windows Dart/Flutter when a command fails or
takes longer. Windows-native packaging and DPAPI checks require a Windows
toolchain; explain that limitation and obtain explicit authorization before
running those Windows-only development steps. This preference is recorded for
this project, not as a global machine setting.

Use the project MCP interfaces for routine verification instead of clicking through the desktop app.

- The official Dart/Flutter MCP runs analysis and Flutter tests, and can inspect a debug app's widget tree and runtime errors. Query its actual tool schemas before calling it.
- The Cashflow MCP in `tool/mcp_server.dart` exercises the same `FinanceRepository` and money/date types as the app. It may operate only on temporary fixtures it creates itself. Never add a tool that accepts an arbitrary database path, queries a user's bank credentials, or mutates the user's personal database.
- Keep the MCP package a development dependency. Neither server belongs in the consumer app or runs in its background.
- Use Flutter widget tests and generated screenshots to check responsive layouts. Use manual desktop automation only for a specific gap that the MCP/widget checks cannot cover and explain that gap first.
- Currency values remain integer cents; refunds, income reversals, pending entries and transfers must reconcile with posted balances. Changes to these rules need meaningful invariant tests.
- Do not reset incompatible databases or mix sample records into personal data. Preserve schema/version/identity checks and atomic transfer writes.
- Bank requests require working encrypted storage and reconciliation. Bank access tokens stay in the private connector. Existing remote integrations store only their pairing credential in the app OS vault. For user-authorized app-managed local setup, the user's own Plaid API configuration may be provisioned through the app into the OS vault and sent to its bundled child over stdin; never bundle shared secrets, put credentials in argv/logs, or write plaintext configuration files. Keep Sandbox, sample, and personal databases separate. Never use real bank credentials in MCP fixtures or automated tests.
- Build commands and validation details are in `README.md` and `VALIDATION.md`. The local SDK is outside this repository; never commit SDK/cache folders, private databases, native build outputs, or credentials.
