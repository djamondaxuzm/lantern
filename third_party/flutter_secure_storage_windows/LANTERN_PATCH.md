# Lantern Windows storage safety patch

Based on `flutter_secure_storage_windows` **4.2.2**, published by the upstream
[flutter_secure_storage project](https://github.com/mogol/flutter_secure_storage/tree/develop/flutter_secure_storage_windows).
The source was copied from the official pub.dev package already resolved by
this project. The original BSD-3-Clause license, copyright, native sources,
README and changelog are retained. Local version: `4.2.2+lantern.1`.
Upstream pub.dev archive SHA-256 recorded in the package cache:
`471951813a97006d899db4948acc654a4f28c440083ea08178935ce20b173ec1`.
`lantern.patch` records the source changes relative to that release.

Only the Dart DPAPI-file backend's failure handling and file publication change:

- A read/decrypt/JSON error propagates without deleting existing ciphertext.
- Read failures and non-file paths are never treated as an empty credential map.
- Malformed map entries fail validation rather than being silently dropped.
- Writes flush encrypted bytes to a unique file beside the live file, then
  rename it into place. A failed write/rename preserves the original file and
  returns an error instead of retrying indefinitely.
- The Dart minimum is aligned with the parent app's 3.13 minimum.
  No DPAPI calls, encryption parameters, credential names,
  native registration or mobile implementations change.

`PlatformSecureVault` in the parent app separately locks the whole Windows
read/modify/write/readback operation across app processes. The upstream backend
reloads the map on every operation, so this lock prevents stale map overwrites.
Existing `.tmp` files are never used as credentials: an interrupted pre-rename
write leaves the old live file valid; an interrupted first write leaves no
committed key and no newly opened database. Temporary ciphertext can be retained
after an abrupt process termination, but is never treated as authoritative.

Regression coverage lives in `test/security/windows_vault_test.dart` in the
parent app and runs via the official Dart/Flutter MCP. Keep this patch during
dependency updates until upstream offers equivalent preservation, atomic write
and fail-closed guarantees; review upstream changes rather than replacing the
vendored folder blindly.
