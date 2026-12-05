# Vendored Citadel

Copy of [Citadel](https://github.com/orlandos-nl/Citadel) 0.12.1 (commit `ae8562f`), MIT licensed (see `LICENSE`).
Only the library sources are included; the example server and tests are left out.

## Changes

1. **SFTP rename sends a v3 packet.** Citadel negotiates SFTP version 3 but appended the version-5
   `flags` field to `SSH_FXP_RENAME`. OpenSSH ignores the extra bytes; stricter servers reject the
   request. `SFTPSerializer.swift` now writes the flags only if they're non-zero (Parallax never sets them).

Drop this copy and go back to the upstream package once the fix is released there.
