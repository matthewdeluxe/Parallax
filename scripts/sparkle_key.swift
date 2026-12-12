// Makes the EdDSA (Ed25519) key pair Sparkle uses to check updates.
// Usage: swift scripts/sparkle_key.swift <private-key-file>
// Writes the private key (base64 32-byte seed, the format Sparkle's sign_update --ed-key-file reads) and prints the public key.
//    or: swift scripts/sparkle_key.swift --public <private-key-file>
// Prints the public key that belongs to an existing private key, without changing anything.
import Foundation
import CryptoKit

let args = CommandLine.arguments
if args.count == 3 && args[1] == "--public" {
    guard let text = try? String(contentsOfFile: args[2], encoding: .utf8),
          let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
        print("couldn't read an Ed25519 private key from \(args[2])"); exit(1)
    }
    print(key.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}
guard args.count == 2 else { print("usage: sparkle_key.swift <private-key-file> | --public <private-key-file>"); exit(2) }
let path = args[1]
if FileManager.default.fileExists(atPath: path) { print("refusing to overwrite \(path)"); exit(1) }
let key = Curve25519.Signing.PrivateKey()
let ok = FileManager.default.createFile(atPath: path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                        attributes: [.posixPermissions: 0o600])
guard ok else { print("couldn't write \(path)"); exit(1) }
print(key.publicKey.rawRepresentation.base64EncodedString())
