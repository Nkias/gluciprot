import Foundation

// Montre ancienne (Apple Watch Series 2, watchOS 6 au plus) : aucune app montre possible. Gluciprote garde
// un seul événement, l'actuel, dans un calendrier à part (« Gluciprote montre ») ; le cadran « Modulaire »
// l'affiche dans sa grande complication Calendrier. Ici, la logique pure (testée dans WatchCalendarTests) :
// le texte de l'événement et la décision de le réécrire.

/// Texte de l'événement : le titre (ligne en gras de la complication, tronquée au-delà d'une vingtaine de
/// caractères) et le lieu (ligne du dessous).
struct WatchCalendarText: Codable, Equatable {
    var title: String
    var location: String
}

/// Dernier événement écrit, gardé d'un passage à l'autre (App Group : Loop et Gluciprote seule le partagent).
struct WatchCalendarWritten: Codable, Equatable {
    var text: WatchCalendarText
    /// Fin de l'événement écrit.
    var end: Date
}

enum WatchCalendarFormat {
    /// Au-delà, la glycémie est ancienne : « ⚠️ » devant le titre.
    static let staleAge: TimeInterval = 15 * 60
    /// Au-delà, le pouls n'est plus affiché (même règle que l'îlot).
    static let heartMaxAge: TimeInterval = 20 * 60
    /// L'événement va de maintenant − 1 min à maintenant + 20 min.
    static let leadTime: TimeInterval = 60
    static let duration: TimeInterval = 20 * 60
    /// Réécrit même sans changement quand il reste moins que ça : l'événement ne s'éteint pas tant que l'app tourne.
    static let renewMargin: TimeInterval = 5 * 60

    /// Dernière glycémie du capteur, déjà formatée dans l'unité choisie (« 130 », « 7,2 »), avec sa flèche.
    struct Glucose: Equatable {
        var text: String
        var arrow: String
        var measuredAt: Date
    }

    /// Avec suivi du diabète : « 14:05 🩸130→ 💉1,2 », « ⚠️ » devant si la mesure a plus de 15 min.
    /// L'insuline active n'apparaît qu'à partir de 0,05 U.
    static func diabetes(glucose: Glucose?, insulinOnBoard: Double?, heartRate: (bpm: Double, at: Date)?,
                         nextMeal: MealSchedule.MealEvent?, now: Date, calendar: Calendar = .current) -> WatchCalendarText {
        var parts: [String] = []
        if let glucose {
            parts.append(clock(glucose.measuredAt, calendar: calendar))
            parts.append("🩸" + glucose.text + glucose.arrow)
        } else {
            parts.append("🩸—")
        }
        if let iob = insulinOnBoard, iob >= 0.05 {
            parts.append("💉" + number(iob, digits: 1))
        }
        let stale = glucose.map { now.timeIntervalSince($0.measuredAt) > staleAge } ?? true
        let title = (stale ? "⚠️ " : "") + parts.joined(separator: " ")
        return WatchCalendarText(title: title, location: secondLine(heartRate: heartRate, nextMeal: nextMeal, now: now, calendar: calendar))
    }

    /// Sans suivi du diabète : calories brûlées et mangées du jour, « 🔥1840 🍜1520 » (calcul de l'îlot des calories).
    static func calories(burnedKcal: Int?, eatenKcal: Int?, heartRate: (bpm: Double, at: Date)?,
                         nextMeal: MealSchedule.MealEvent?, now: Date, calendar: Calendar = .current) -> WatchCalendarText {
        let burned = burnedKcal.map(String.init) ?? "—"
        let eaten = eatenKcal.map(String.init) ?? "—"
        return WatchCalendarText(title: "🔥\(burned) 🍜\(eaten)",
                                 location: secondLine(heartRate: heartRate, nextMeal: nextMeal, now: now, calendar: calendar))
    }

    /// Ligne du dessous : le pouls de la montre (moins de 20 min), sinon le prochain repas, sinon rien.
    /// Pas d'émoji pour le pouls : l'icône validée est le tracé ECG (SF Symbol), absent d'un texte de calendrier.
    static func secondLine(heartRate: (bpm: Double, at: Date)?, nextMeal: MealSchedule.MealEvent?,
                           now: Date, calendar: Calendar = .current) -> String {
        if let heartRate, now.timeIntervalSince(heartRate.at) < heartMaxAge {
            return "Pouls \(Int(heartRate.bpm.rounded()))"
        }
        if let nextMeal {
            return "🍽️ \(nextMeal.moment.label) \(clock(nextMeal.time, calendar: calendar))"
        }
        return ""
    }

    /// Faut-il réécrire l'événement ? Seulement si le texte change, s'il n'y en a pas (ou plus), ou s'il
    /// s'éteint bientôt. Sinon, rien : pas d'écriture inutile toutes les 5 min.
    static func needsWrite(previous: WatchCalendarWritten?, next: WatchCalendarText, eventExists: Bool, now: Date) -> Bool {
        guard let previous, eventExists else { return true }
        if previous.text != next { return true }
        return previous.end.timeIntervalSince(now) < renewMargin
    }

    /// Début et fin de l'événement écrit à `now`.
    static func interval(now: Date) -> DateInterval {
        DateInterval(start: now.addingTimeInterval(-leadTime), duration: leadTime + duration)
    }

    // MARK: - Éléments

    /// « 14:05 ».
    static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Nombre au format français (virgule), `digits` décimales au plus.
    private static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(Locale(identifier: "fr_FR")))
    }
}

/// Où créer le calendrier « Gluciprote montre ». Sur l'iPhone (local) d'abord : rien ne part ailleurs.
/// Sinon le compte du calendrier par défaut (jamais abonné ni partagé, filtré avant) : l'événement y est
/// recopié sur les autres appareils de ce compte. Aucun autre compte n'est jamais choisi.
enum WatchCalendarSource {
    enum Kind: Equatable {
        case local, iCloud, other
    }

    struct Candidate: Equatable {
        var id: String
        var kind: Kind
        /// Compte du calendrier par défaut des nouveaux événements.
        var isDefault: Bool
    }

    static func pick(_ candidates: [Candidate]) -> Candidate? {
        if let local = candidates.first(where: { $0.kind == .local }) { return local }
        return candidates.first { $0.isDefault }
    }
}
