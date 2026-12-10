# Bank connections in Lantern

The updated Windows package includes its own local bank connector. You do not install Node, run a terminal, edit files, choose a port, or copy an internal pairing key.

1. Open **Accounts > Bank sync > Set up bank sync**.
2. Choose **Open my Plaid API keys**. Use your own Plaid account with Production access for Transactions and complete any Link setup requested by Plaid.
3. Enter the **client ID** and **Production API secret** in Lantern. These are developer credentials, not your bank login. Lantern stores them in the device's protected credential store and generates its internal keys.
4. Choose **Continue to bank sign-in**, select your bank in the secure browser page, and authorize the accounts.
5. Return to Lantern. It checks the authorization automatically and opens account selection. Confirm which accounts to import.

The connector starts with the app and shuts down with it. No hosted service is added. Bank updates require internet; already saved records remain available offline. Each device still has its own database.

This local model requires each user to supply their own Plaid API credentials once. It does not provide shared Plaid access, unlimited free connections, or bank-only enrollment for new users. Plaid determines account eligibility, limits and pricing.

Existing remote connectors remain supported under **Advanced: use an existing connector**. Lantern does not replace or migrate their bank tokens automatically. The app-managed connector uses a separate encrypted vault under its existing application data directory and keeps its keys in the OS credential store.

The following instructions describe the older, separately managed Windows connector and remain for existing installations.

## Advanced: separately managed Windows connector

This setup runs a small backend on your Windows PC for **your own Plaid account and devices**. The app stores its ledger locally; the backend holds the credentials needed to request bank updates. It is not a public service for unrelated users. Anyone with its pairing key can access all of its bank connections.

The app is named **Lantern**. `Cashflow` in existing storage folders and `cashflow` in the source checkout are retained internal identifiers; changing them would strand existing records and credentials.

## Before you start

1. Install **Node.js 24 LTS for Windows** from the [official Node download page](https://nodejs.org/en/download). Select version 24 in the version selector, install its Windows `.msi`, then open a new PowerShell window. The scripts use your installed `node.exe`; they do not depend on Codex or Flutter.
2. Create your own [Plaid Dashboard account](https://dashboard.plaid.com/signup), verify your email, and obtain **Production access with the Transactions product** under a plan you are eligible for. Complete the Link setup requested by Plaid before connecting a real bank.
3. Find your `client_id` and **Production secret** in your Plaid dashboard. Enter the secret only at the hidden setup prompt below. Never put it in chat, a script, GitHub, or an `.env` file.

Check your dashboard for current plan eligibility, product approval, connection limits, and charges before enabling real connections. Lantern does not include a Plaid subscription or guarantee free bank access. One Plaid Item represents an institution connection and can contain multiple accounts. See [Plaid pricing and billing](https://plaid.com/docs/account/billing/).

Sandbox uses fake bank data. A connection to your real bank uses the **production** environment, not sandbox. Bank availability and institution-specific authorization requirements are determined by Plaid's Link flow. Automated checks use synthetic data; a live connection to your particular bank has not been verified by this project's test suite.

## Configure and start

Extract the **whole portable ZIP** before starting. Use the folder containing `Lantern.exe` and `backend\windows`; Node is installed separately. Developers can instead use the root of a source checkout from the public [djamondaxuzm/lantern](https://github.com/djamondaxuzm/lantern) repository. Neither Flutter nor a source checkout is needed for the portable app's backend.

Paste these commands into PowerShell and enter that folder's path when prompted, without surrounding quotes. An administrator window is not required.

```powershell
$lanternFolder = Read-Host 'Path to the extracted Lantern folder or source checkout'
Set-Location -LiteralPath $lanternFolder
node --version
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
& .\backend\windows\Setup-Private-Backend.ps1 -Environment production
& .\backend\windows\Start-Private-Backend.ps1 -Environment production
```

The version must start with `v24.`: the Windows helper explicitly checks for Node 24.x. Setup asks for your Plaid client ID and hides the secret while you enter it. It creates independent random pairing and encryption keys, protects the configuration with Windows DPAPI, and restricts the data folder to your Windows account and SYSTEM. Setup itself makes **no request to Plaid**. Repeating it keeps the existing keys and connections.

The backend runs in that PowerShell window. Leave it open while syncing; press **Ctrl+C in that window** to stop cleanly. It does not install a Windows service, schedule startup, or open a firewall port. A second start for the same environment is refused.

If Windows marks downloaded scripts as blocked, review the scripts first, then unblock only this folder's `.ps1` files before rerunning:

```powershell
Get-ChildItem -LiteralPath .\backend\windows -Filter '*.ps1' | Unblock-File
```

## Pair the app

In a **second** PowerShell window, enter the same folder again:

```powershell
$lanternFolder = Read-Host 'Path to the extracted Lantern folder or source checkout'
Set-Location -LiteralPath $lanternFolder
Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned
& .\backend\windows\Get-Private-Backend-Status.ps1 -Environment production
& .\backend\windows\Copy-Private-Backend-PairingKey.ps1 -Environment production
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

Use **Reconnect** when an existing bank needs authorization again. Plaid's [update mode](https://plaid.com/docs/link/update-mode/) reauthorizes the existing Item. Use the app's recovery action before creating another connection after an interrupted setup.

Cancelling account selection stops that setup flow; it does not silently revoke completed bank authorization. The backend keeps encrypted recovery details, attempts to recover any completed authorization, and retries when listing recoverable connections. You can then select that connection or explicitly disconnect it. Cancelling a reconnect never revokes the existing bank.

Hosted Link recovery is subject to Plaid's session availability. If an older unfinished setup cannot be recovered, review its status in your Plaid dashboard before starting over. A network or disk failure during the token exchange can require manual recovery; the app cannot make that remote operation and a local disk write one atomic transaction. See the [Plaid Link session API](https://plaid.com/docs/api/link/) for current behavior.

## Use a phone with the same backend

`127.0.0.1` on a phone means the phone itself, so the Windows address above will not work there. The PC must remain awake with the backend running, and the phone needs a **private HTTPS route** to it with a trusted certificate. Do not expose port 8787 directly to the internet or disable certificate checking.

A private VPN and an HTTPS reverse proxy can provide this route to `http://127.0.0.1:8787`. Restrict access to your own devices, use the resulting HTTPS URL in the phone app, and retain pairing-key authentication. The provided scripts do not install or configure this network setup. Keep request bodies and authorization headers out of proxy logs.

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

## Optional Sandbox setup

Use `-Environment sandbox` on **all four scripts** and supply your Sandbox secret. It has its own protected files, keys, and default port **8788**, separate from Production. Pair Lantern with `http://127.0.0.1:8788` and the Sandbox pairing key to practice with fake bank data. No real banking credentials are needed for Sandbox.
