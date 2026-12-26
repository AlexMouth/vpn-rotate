// Signature des versions publiées (Ed25519). La clé privée reste sur le Mac de l'auteur, hors du dépôt.
//   swift tools/sign.swift create          crée la clé si elle n'existe pas, affiche la clé publique
//   swift tools/sign.swift sign FICHIER    écrit FICHIER.sig
import CryptoKit
import Foundation

let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vpnrotate")
let keyFile = folder.appendingPathComponent("signature.key")

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOf: keyFile, encoding: .utf8),
          let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else {
        fail("Clé de signature absente ou illisible : \(keyFile.path)")
    }
    return key
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "create":
    // Jamais remplacée : les applications déjà installées n'acceptent que cette clé
    if !FileManager.default.fileExists(atPath: keyFile.path) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let text = Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString() + "\n"
        guard FileManager.default.createFile(atPath: keyFile.path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: 0o600]) else { fail("Écriture impossible") }
    }
    print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case "sign" where arguments.count == 2:
    let file = URL(fileURLWithPath: arguments.last!)
    let signature = try loadKey().signature(for: Data(contentsOf: file))
    try Data((signature.base64EncodedString() + "\n").utf8).write(to: file.appendingPathExtension("sig"))
default:
    fail("Usage : swift tools/sign.swift create | sign FICHIER")
}
