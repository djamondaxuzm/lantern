# Third-party components

## Windows protected storage

The app vendors `flutter_secure_storage_windows` **4.2.2+lantern.1**, based on
upstream 4.2.2, under its original **BSD 3-Clause** license, copyright German
Saprykin. The full license is retained at
`licenses/flutter_secure_storage_windows-LICENSE.txt` (also retained in the
vendored source directory) and included by Flutter's
generated dependency license bundle. The local patch preserves failed-read
ciphertext and publishes complete DPAPI files atomically; it changes no
cryptography. Exact provenance and patch scope are documented in
`third_party/flutter_secure_storage_windows/LANTERN_PATCH.md`.

## Native database encryption

Lantern selects the SQLCipher native asset provided by Dart's `sqlite3` 3.9.2
package. This is the SQLCipher Community build, not a commercial/FIPS-certified
edition. Its release assets are checked against SHA-256 hashes in that package.

| Component | Version | License text included here |
| --- | --- | --- |
| SQLCipher | 4.20.0 | `licenses/SQLCipher-4.20.0-LICENSE.md` (BSD 3-Clause) |
| SQLite, incorporated by SQLCipher | See the SQLCipher source release | `licenses/SQLite-LICENSE.md` (public-domain dedication) |
| OpenSSL, statically linked on Windows, Android and Linux | 4.1.0 | `licenses/OpenSSL-4.1.0-LICENSE.txt` (Apache 2.0) |

Apple targets use their native cryptography provider rather than this OpenSSL
build. Other Dart/Flutter dependency licenses remain in Flutter's generated
license bundle. The native license texts above are also bundled as app assets
and registered with Flutter's license registry.

Provenance:

- [sqlite3 3.9.2 native build workflow](https://github.com/simolus3/sqlite3.dart/blob/sqlite3-3.9.2/.github/workflows/compile_sqlite.yml)
- [Pinned SQLCipher release](https://github.com/simolus3/sqlite3.dart/blob/sqlite3-3.9.2/tool/compile/download_sqlite.dart)
- [Native SBOM generation](https://github.com/simolus3/sqlite3.dart/blob/sqlite3-3.9.2/tool/generate_sbom.dart)
- [SQLCipher license source](https://github.com/sqlcipher/sqlcipher/blob/v4.20.0/LICENSE.md)
- [SQLite dedication source](https://github.com/sqlcipher/sqlcipher/blob/v4.20.0/SQLITE_LICENSE.md)
- [OpenSSL license source](https://github.com/openssl/openssl/blob/openssl-4.1.0/LICENSE.txt)

When updating the native asset package, recheck its pinned component versions
and update these unmodified license texts before distributing the app.

## Bundled Node.js runtime

The updated Windows package includes Node.js 24.23.0 for its app-owned local bank connector. Its official distribution license and third-party notices are copied to runtime/NODE-LICENSE.txt alongside runtime/node.exe. The archive is verified against a pinned official SHA-256 before packaging; npm and headers are not bundled. Source: https://nodejs.org/dist/v24.23.0/ .
