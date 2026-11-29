import Foundation
import UserNotifications

/// Sons d'alerte distincts, pour savoir sans regarder l'écran de quelle alerte il s'agit :
/// - chute rapide de la glycémie : trois notes qui descendent ;
/// - hypoglycémie, en cours ou prévue : deux séries de trois bips aigus.
/// Les autres alertes gardent le son de notification habituel.
/// Les sons sont fabriqués par l'app (aucun fichier à embarquer) et écrits dans `Library/Sounds`, où iOS lit les
/// sons de notification d'une app.
enum AlertSound: String, CaseIterable {
    case fall = "gluciprote-chute.wav"
    case hypo = "gluciprote-hypo.wav"

    /// Son d'une alerte de prévision ; nil : son habituel.
    static func sound(for kind: ForecastAlert.Kind) -> AlertSound? {
        switch kind {
        case .fastFall: .fall
        case .hypoNow, .hypo: .hypo
        default: nil
        }
    }

    /// Notes (fréquence en Hz, durée en s ; fréquence 0 : silence).
    var tones: [(frequency: Double, duration: Double)] {
        switch self {
        case .fall:
            [(988, 0.22), (0, 0.04), (740, 0.22), (0, 0.04), (523, 0.4)]
        case .hypo:
            [(1568, 0.12), (0, 0.08), (1568, 0.12), (0, 0.08), (1568, 0.12), (0, 0.35),
             (1568, 0.12), (0, 0.08), (1568, 0.12), (0, 0.08), (1568, 0.12)]
        }
    }

    /// Son de notification ; le son habituel si le fichier n'a pas pu être écrit.
    var notificationSound: UNNotificationSound {
        install() ? UNNotificationSound(named: UNNotificationSoundName(rawValue)) : .default
    }

    private var url: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Sounds", isDirectory: true).appendingPathComponent(rawValue)
    }

    /// Écrit le fichier s'il manque. Vrai s'il est en place.
    @discardableResult
    func install() -> Bool {
        guard let url else { return false }
        if FileManager.default.fileExists(atPath: url.path) { return true }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.wav(tones).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static let sampleRate = 22_050

    /// Fichier WAV (mono, 16 bits) : des notes pures, avec une montée et une descente courtes pour éviter les clics.
    static func wav(_ tones: [(frequency: Double, duration: Double)]) -> Data {
        var samples: [Int16] = []
        for tone in tones {
            let count = Int(tone.duration * Double(sampleRate))
            let fade = min(count / 2, sampleRate / 100)
            for index in 0..<count {
                guard tone.frequency > 0 else { samples.append(0); continue }
                let envelope = fade == 0 ? 1 : min(1, Double(index) / Double(fade), Double(count - 1 - index) / Double(fade))
                let value = sin(2 * .pi * tone.frequency * Double(index) / Double(sampleRate)) * 0.8 * envelope
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for sample in samples { append(sample) }
        return data
    }
}
