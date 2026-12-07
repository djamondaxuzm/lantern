# Install and update Lantern

[← README](README.md) · [User guide](USER_GUIDE.md) · [Bank setup](BANK_SETUP.md)

The current Windows build is a **portable ZIP for x64 Windows**, not an MSI/setup wizard. You can run it without installing Flutter, Dart, Node.js, or the development tools. The updated Windows package also bundles the runtime for its app-managed bank connector; no separate Node installation is needed.

## Run the Windows preview

1. Download a built **Lantern Windows ZIP** from the public repository's [Releases page](https://github.com/djamondaxuzm/lantern/releases), if a preview is listed, or obtain the package from the project owner. Choose the `Lantern-…-Windows-….zip` asset; GitHub's **Source code** ZIP contains the project files, not the runnable app.
2. In File Explorer, right-click the ZIP and choose **Extract All**. Choose a normal writable folder, such as a `Lantern` folder inside your user profile.
3. Open the extracted folder containing **`Lantern.exe`** and launch it. Do not launch from inside the ZIP or move the executable by itself.
4. Keep the adjacent DLL files and **`data`**, **`backend`**, and **`runtime`** folders together. The packaged runtime is included; an individual missing DLL should be recovered by extracting the complete package again.
5. Explore the sample data, or open **Settings → Use my own data** to begin a separate personal workspace. See [first use](USER_GUIDE.md#choose-your-workspace).

You can create a shortcut to `Lantern.exe` after choosing its permanent folder. This preview is not signed for distribution, so Windows may show an unfamiliar-publisher warning. Confirm that the package came from the project owner; do not disable Windows security to install it.

Windows has been built and tested on the development machine. A clean second-PC installation has not yet been validated.

## Where your records live

The app files are portable; **the active database and its device key are not stored in that extracted app folder**. Settings displays the current database path. On Windows, Lantern retains the compatibility directory:

```text
%APPDATA%\dev.djamondaxuzm\Cashflow
```

`Cashflow` is the previous internal name. Keep that directory and its protected key storage intact. Your Windows user profile matters: another Windows account does not automatically have access to the same data or keys.

For a movable copy of your records, create a passphrase-protected **`.lantern-backup`** through **Settings → Local data tools → Encrypted backup**. A raw `.sqlite` copy or copy of the application folder is not a substitute. [Backup and restore steps](USER_GUIDE.md#back-up-and-recover).

## Update an existing copy

1. In the current app, create an **Encrypted backup** and save its passphrase separately.
2. Close Lantern and any older preview copies before opening the update.
3. Extract the new ZIP into a **new folder** and launch its `Lantern.exe` using the same Windows user account.
4. Confirm the personal workspace and balances. Compatible databases are upgraded when opened; unsupported or unreadable databases produce an error rather than being reset.
5. Update your shortcut. Keep the prior package and pre-update backup until the new copy works as expected.

The new app reuses the existing encrypted records, bank authorization tokens, account selections, and sync history from your Windows profile. These are separate from the extracted application folder. **Do not disconnect your banks, clear app data, or restore a backup simply to update Lantern.** The connector restarts with the app and should not require bank sign-in merely because its version or installation folder changed.

Closing Lantern briefly pauses bank refreshes; it does not revoke authorization. If an older copy is still finishing a bank update, let it close before opening the new copy. If the new copy reports that the connector is busy, close any other Lantern copies and retry its saved connector setup. Keep existing files if an error persists rather than resetting credentials. A bank or Plaid can still request fresh authorization independently of an app update.

The fixed Windows profile directory contains the protected credential store and, under `data\bank-connector`, the encrypted bank-token vault. Encrypted portable backups intentionally exclude bank credentials: use them for recovery of financial records, not as the normal update method.

Do not run an older app against an upgraded database. An older version may not understand the newer schema. Restoring a backup also requires a compatible app version; do not delete database or key files to force a downgrade.

## Use another computer

**For another person starting their own records:** give them the complete application ZIP. They extract it, launch it under their own Windows account, choose **Use my own data**, and create their own accounts. They do not need your database or credentials.

**To move your existing records:**

1. On the original computer, create an **Encrypted backup** while the database can still open.
2. Transfer that `.lantern-backup` and the complete app package. Keep the backup passphrase separate from the file.
3. On the new computer, open **Settings → Local data tools → Restore backup**. Choose the file, enter the passphrase, select **Verify backup**, then **Open recovered copy**.
4. Confirm the restored accounts and activity. The recovered workspace is a separate offline copy, encrypted under a new device key. It can be used for local work, but cannot resume its old bank connections.

Bank credentials are excluded from backups. Returning to the main workspace and setting up live bank access is a separate task; Lantern does not currently merge a recovered workspace into the main one or synchronize two devices. See [bank setup](BANK_SETUP.md) before creating replacement connections.

## If Lantern does not start

| Symptom | What to check |
| --- | --- |
| No `Lantern.exe` | You may have the source ZIP. Obtain the built Windows package or build from source below. |
| Missing runtime/DLL or `data` files | Close the app and extract the complete ZIP into a new folder. Keep the package together. |
| A database is locked | Close other Lantern previews using that data, then retry. |
| Database/key/recovery error | Preserve the existing files. Follow the app's recovery message and [security recovery instructions](SECURITY.md#if-the-database-cannot-open). |
| You only see fictional accounts | Check the workspace indicator. Choose **Use my own data** from Settings. |
| Bank refresh fails | Local records remain available. Check the private backend and the connection status; [bank setup](BANK_SETUP.md) covers repair. |

If the original database cannot open, the startup recovery screen can restore a portable encrypted backup into a separate copy. Do not clear app data, delete recovery files, or regenerate device keys as a troubleshooting shortcut.

## Build from source

This is optional for someone who already has the Windows ZIP. Install Flutter and Visual Studio's C++ desktop build tools with ATL, then open PowerShell **in the source checkout** and run:

```powershell
.\scripts\Build-Windows.ps1
```

The script resolves Flutter from `PATH`, `FLUTTER_ROOT`, or the existing local SDK under `Documents\Codex\tools\flutter`. It runs dependency resolution, analysis, tests, the release build, and packaging. It prints the exact **Executable** and **Portable ZIP** paths at completion; the packaged outputs are placed in `outputs`.

For development, `.\scripts\Run-Windows.ps1` starts the app through Flutter. Use `Build-Windows.ps1 -SkipChecks` only when the **same source revision** has already passed its checks. WSL cannot build the Windows runner. See [development setup](DEVELOPING.md), [validation](VALIDATION.md), and [architecture](IMPLEMENTATION.md) for contributor details.

Removing an extracted app folder does not remove the separate Windows profile database. Export a backup before deciding to remove any personal data.
