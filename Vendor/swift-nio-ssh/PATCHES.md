# Vendored swift-nio-ssh

Copy of the [Wellz26 fork of swift-nio-ssh](https://github.com/Wellz26/swift-nio-ssh) 0.3.8 (commit `053c2aa`),
Apache 2.0 licensed (see `LICENSE.txt`). Citadel needs this fork's API. Only the `NIOSSH` library is included;
the example client and server, the performance tester, the tests and the DocC catalogue are left out.

## Changes

1. **No crash when a buffer is exactly full.** The fork never picked up apple/swift-nio-ssh#150
   ("Correctly resize ByteBuffers", 2023). `writeCompositeSSHString` and the packet serializer reserved
   their length fields with `moveWriterIndex(forwardBy:)`, which traps instead of growing the buffer. That
   happens during the key exchange whenever the hash input ends a few bytes short of its capacity, which
   depends on the server's algorithm lists. So an affected server crashed Parallax on every connection.
   Found by the SFTP server self-test (asyncssh): "new writerIndex: 2049, expected: range(0, 2048)".
   Both now write zeros, as upstream does. The AES-GCM encryptor had the same pattern and was changed the same way.

Drop this copy once the fork (or upstream, if Citadel moves to it) includes the fix.
