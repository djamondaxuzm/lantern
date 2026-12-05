# Your private bank connection on Windows

This setup runs a small backend on your Windows PC for **your own Plaid account and devices**. The app stores its ledger locally; the backend holds the credentials needed to request bank updates. It is not a public service for unrelated users. Anyone with its pairing key can access all of its bank connections.

The app is named **Lantern**. `Cashflow` in existing storage folders and `cashflow` in the source checkout are retained internal identifiers; changing them would strand existing records and credentials.

## Before you start

1. Install **Node.js 24 LTS for Windows** from the [official Node download page](https://nodejs.org/en/download). Select version 24 in the version selector, install its Windows `.msi`, then open a new PowerShell window. The scripts use your installed `node.exe`; they do not depend on Codex or Flutter.
2. Create your own [Plaid Dashboard account](https://dashboard.plaid.com/signup), verify your email, and apply for its **Trial plan**. Complete the Link setup requested by Plaid before connecting a real bank. Use the Transactions product.
3. Find your `client_id` and **Production secret** in your Plaid dashboard. Enter the secret only at the hidden setup prompt below. Never put it in chat, a script, GitHub, or an `.env` file.

Plaid currently offers eligible new US/Canadian teams a free Trial with **10 lifetime Production Items**. One Item represents a connection to a financial institution and can contain multiple accounts. Deleting an Item does not restore its slot; requests against existing Trial Items are not capped. Check the dashboard before creating replacements or upgrading, because paid plans have different billing. [Plaid Trial details](https://support.plaid.com/hc/en-us/articles/39994173227159-What-is-the-Plaid-Trial-plan), [pricing and limits](https://plaid.com/docs/account/billing/).

Sandbox uses fake bank data. A Trial connection to your real bank uses the **production** environment, not sandbox. Bank availability and any institution-specific authorization requirements are determined by Plaid's Link flow.

## Configure and start

For this checkout, paste these commands into PowerShell. If you moved the project, change only the folder in the first line. An administrator window is not required.

```powershell
Set-Location 'C:\Users\djamo\Documents\Codex\2026-12-04\cashflow'
node --version
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
& .\backend\windows\Setup-Private-Backend.ps1 -Environment production
& .\backend\windows\Start-Private-Backend.ps1 -Environment production
```

The version should start with `v24.`. Setup asks for your Plaid client ID and hides the secret while you enter it. It creates independent random pairing and encryption keys, protects the configuration with Windows DPAPI, and restricts the data folder to your Windows account and SYSTEM. Setup itself makes **no request to Plaid**. Repeating it keeps the existing keys and connections.

The backend runs in that PowerShell window. Leave it open while syncing; press **Ctrl+C in that window** to stop cleanly. It does not install a Windows service, schedule startup, or open a firewall port. A second start for the same environment is refused.

If Windows marks downloaded scripts as blocked, review the scripts first, then unblock only this folder's `.ps1` files before rerunning:

```powershell
Get-ChildItem -LiteralPath .\backend\windows -Filter '*.ps1' | Unblock-File
```

## Pair the app

In a **second** PowerShell window:

```powershell
Set-Location 'C:\Users\djamo\Documents\Codex\2026-12-04\cashflow'
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
& .\backend\windows\Get-Private-Backend-Status.ps1
& .\backend\windows\Copy-Private-Backend-PairingKey.ps1
```

In the app's bank connection settings, enter:

| Setting | Value |
| --- | --- |
| Backend URL on this Windows PC | `http://127.0.0.1:8787` |
| Pairing key | Paste the copied key |

The pairing key is different from your Plaid secret. After pasting, clear the clipboard with `Set-Clipboard -Value ''` and remove the entry from Windows clipboard history if enabled. Clipboard-sync software may copy clipboard contents to other devices; treat this key like a password.

Connect a bank through the authorization page, return to the app, and choose the accounts to import. The backend supports USD checking, savings, and credit-card accounts. Unsupported accounts are skipped; a selected account becoming unavailable causes that sync to fail without advancing its saved cursor. Ambiguous transfers, payments, or refunds may need classification in the app before they contribute to income/spending totals.

Opening the app requests updates when the backend is available. Bank data can arrive later than the real-world transaction: this is not a promise of live balances or instant bank refresh. Previously saved local records remain available while offline.

## Reconnect, cancel, and recover

Use **Reconnect** when an existing bank needs authorization again. Update mode keeps its existing Item instead of spending another Trial slot. Use the app's recovery action before creating another connection after an interrupted setup.

Cancelling account selection stops that setup flow; it does not silently revoke completed bank authorization. The backend keeps encrypted recovery details, attempts to recover any completed authorization, and retries when listing recoverable connections. You can then select that connection or explicitly disconnect it. Cancelling a reconnect never revokes the existing bank.

Plaid makes Hosted Link session results available for a limited period, currently up to six hours after completion. If an older unfinished setup cannot be recovered, review its status in your Plaid dashboard before starting over. A network or disk failure during the token exchange can require manual recovery; the app cannot make that remote operation and a local disk write one atomic transaction. [Plaid Link session API](https://plaid.com/docs/api/link/).

## Use a phone with the same backend

`127.0.0.1` on a phone means the phone itself, so the Windows address above will not work there. The PC must remain awake with the backend running, and the phone needs a **private HTTPS route** to it with a trusted certificate. Do not expose port 8787 directly to the internet or disable certificate checking.

One option is a private VPN plus an HTTPS reverse proxy, such as [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve), configured to forward to `http://127.0.0.1:8787`. Restrict access to your own devices, use the resulting HTTPS URL in the phone app, and retain pairing-key authentication. Follow that service's current setup and access-control documentation; the provided scripts do not install or configure it. Keep request bodies and authorization headers out of proxy logs.

Each device still has its own local database. Sharing a backend lets devices fetch the same bank records; it does **not** synchronize manual entries, notes, or categorization changes between their databases. Mobile builds and app signing are separate from this backend setup; these scripts do not publish anything to an app store.

## Where the protected files live

For Production:

```text
%LOCALAPPDATA%\Cashflow\PrivateBackend\production\config.dpapi
%LOCALAPPDATA%\Cashflow\PrivateBackend\production\bank-credentials.enc
```

The DPAPI file protects the Plaid secret and the generated keys using the Windows profile. The separate AES-GCM vault contains bank access tokens and unfinished authorization sessions. The backend handles transaction payloads in memory to return them to the app; it does not keep a transaction-history database. The launcher passes secrets only through the child process environment, never through command-line arguments or a plaintext environment file.

Windows profile protection does not protect secrets from malware already running as you, and these files are not a portable backup on their own. Losing the Windows profile or encryption key can make them unreadable. Preserve both files and your Windows recovery arrangements; do not delete or regenerate keys to fix a connection error. Moving to another Windows account or computer requires a deliberate secure migration. [Microsoft DPAPI guidance](https://learn.microsoft.com/en-us/dotnet/standard/security/how-to-use-data-protection).

To rotate **only the Plaid API secret**, stop the backend with Ctrl+C, update the secret in your own Plaid dashboard, and run:

```powershell
& .\backend\windows\Setup-Private-Backend.ps1 -Environment production -UpdatePlaidSecret
& .\backend\windows\Start-Private-Backend.ps1 -Environment production
```

This preserves the pairing key, encryption key, and bank connections. It does not change the Plaid client ID or switch environments.

If a crash leaves an “in use” vault lock, first verify the backend is no longer running. The scripts intentionally do not delete locks automatically or kill unrelated Node processes. Investigate the specific stale lock before removing it; keep the encrypted configuration and vault.

## Optional Sandbox trial

Use `-Environment sandbox` on **all four scripts** and supply your Sandbox secret. It has its own protected files, keys, and default port **8788**, separate from Production. This is suitable for learning the flow without consuming real Trial Items. No real banking credentials are needed for Sandbox.
