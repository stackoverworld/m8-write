// Checks that every file an update feed offers is there and carries a valid signature.
// Usage: swift scripts/verify-feed.swift <folder with appcast.xml and releases/> <public key> <version that must be first>
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4, let keyData = Data(base64Encoded: arguments[2]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
else { fail("Usage: verify-feed.swift <folder> <public key> <version>") }
let folder = URL(filePath: arguments[1], directoryHint: .isDirectory)
guard let feed = try? XMLDocument(contentsOf: folder.appending(path: "appcast.xml")) else { fail("The feed cannot be read.") }

let newest = try feed.nodes(forXPath: "(//item)[1]/*[local-name()='shortVersionString']").first?.stringValue
guard newest == arguments[3] else { fail("The feed starts with \(newest ?? "nothing") instead of \(arguments[3]).") }

let files = try feed.nodes(forXPath: "//enclosure").compactMap { $0 as? XMLElement }
guard !files.isEmpty else { fail("The feed offers no files.") }
for file in files {
    func value(_ name: String) -> String? { file.attributes?.first { $0.localName == name }?.stringValue }
    guard let name = value("url").flatMap(URL.init(string:))?.lastPathComponent else { fail("A file has no address.") }
    guard let data = try? Data(contentsOf: folder.appending(path: "releases/\(name)")) else { fail("\(name) is missing.") }
    guard value("length") == String(data.count) else { fail("\(name) has the wrong size.") }
    guard let signature = value("edSignature").flatMap({ Data(base64Encoded: $0) }), key.isValidSignature(signature, for: data)
    else { fail("\(name) has no valid signature. Is the signing key in this keychain?") }
    print("  \(name) is signed")
}
