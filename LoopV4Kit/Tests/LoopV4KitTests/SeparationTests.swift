import XCTest

/// Garantit que le paquet du fantôme n'a aucun moyen de commander la pompe.
final class SeparationTests: XCTestCase {
    func testNoPumpAccess() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LoopV4Kit")
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        let forbidden = ["import LoopKit", "PumpManager", "DoseStore", "enactBolus",
                         "enactTempBasal", "suspendDelivery", "resumeDelivery"]
        var filesRead = 0
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            filesRead += 1
            for word in forbidden {
                XCTAssertFalse(text.contains(word), "\(url.lastPathComponent) contient « \(word) »")
            }
        }
        XCTAssertGreaterThan(filesRead, 0, "aucun fichier source lu")
    }

    func testManifestDoesNotMentionLoopKit() throws {
        let manifest = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Package.swift")
        let text = try String(contentsOf: manifest, encoding: .utf8)
        XCTAssertFalse(text.contains("LoopKit"), "Package.swift mentionne LoopKit")
    }
}
