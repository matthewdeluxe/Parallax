# Vendored Citadel

Copy of [Citadel](https://github.com/orlandos-nl/Citadel) 0.12.1 (commit `ae8562f`), MIT licensed (see `LICENSE`).
Only the library sources are included; the example server and tests are left out.

## Changes

1. **SFTP rename sends a v3 packet.** Citadel negotiates SFTP version 3 but appended the version-5
   `flags` field to `SSH_FXP_RENAME`. OpenSSH ignores the extra bytes; stricter servers reject the
   request. `SFTPSerializer.swift` now writes the flags only if they're non-zero (Parallax never sets them).
2. **No crash when an outgoing buffer is full.** Several writers reserved a length field with
   `moveWriterIndex(forwardBy:)` without making room first, which traps in NIO once the buffer is exactly
   full (seen against an asyncssh server: "new writerIndex: 2049, expected: range(0, 2048)"). The AES-CTR
   packet encryptor, `writeSSHString(String)`, `writeCompositeSSHString` and the SFTP serializer now call
   `reserveCapacity(minimumWritableBytes:)` first.

3. **Uses the vendored swift-nio-ssh** (`../swift-nio-ssh`) instead of the fork's URL, so both packages
   share the patched copy.

Drop this copy and go back to the upstream package once the fix is released there.
