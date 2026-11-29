import Foundation

/// Ratio d'une plage horaire, comme dans Loop : il s'applique de `startMinutes` jusqu'à la plage suivante.
/// La plage de minuit est `Settings.carbRatio` ; celles-ci la suivent (ex. 18 h : 6 g/U, ratio du soir).
struct CarbRatioSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    /// Minutes depuis minuit, par pas de 30 min, toujours après minuit.
    var startMinutes: Int
    /// Grammes de glucides couverts par 1 U.
    var grams: Double
}

extension Settings {
    /// Programme complet sur 24 h, trié : minuit (`carbRatio`) puis les plages ajoutées.
    var carbRatioSchedule: [CarbRatioSegment] {
        var seen: Set<Int> = [0]
        let later = carbRatioSegments
            .filter { $0.startMinutes > 0 && $0.startMinutes < 1440 }
            .sorted { $0.startMinutes < $1.startMinutes }
            .filter { seen.insert($0.startMinutes).inserted }
        return [CarbRatioSegment(startMinutes: 0, grams: carbRatio)] + later
    }

    /// Plusieurs ratios dans la journée.
    var hasCarbRatioPlages: Bool { carbRatioSchedule.count > 1 }

    /// Tous les ratios sont utilisables (un ratio nul rendrait le calcul impossible).
    var carbRatiosArePositive: Bool { carbRatioSchedule.allSatisfy { $0.grams > 0 } }

    /// Plage en vigueur à cette heure murale (heure du téléphone).
    func carbRatioSegment(at date: Date, calendar: Calendar = .current) -> CarbRatioSegment {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let schedule = carbRatioSchedule
        return schedule.last { $0.startMinutes <= minute } ?? schedule[0]
    }

    /// Ratio (g/U) à utiliser pour un repas pris à cette heure.
    func carbRatio(at date: Date, calendar: Calendar = .current) -> Double {
        carbRatioSegment(at: date, calendar: calendar).grams
    }

    /// « 6 g » avec un seul ratio ; « 6 g, ratio de 18 h » quand il y a des plages.
    func carbRatioText(at date: Date, calendar: Calendar = .current) -> String {
        let segment = carbRatioSegment(at: date, calendar: calendar)
        guard hasCarbRatioPlages else { return "\(segment.grams.fr()) g" }
        return "\(segment.grams.fr()) g, ratio de \(Self.minutesText(segment.startMinutes))"
    }

    /// Programme en texte, pour les exports : « 0 h : 10 g/U ; 18 h : 6 g/U ».
    var carbRatioScheduleText: String {
        carbRatioSchedule.map { "\(Self.minutesText($0.startMinutes)) : \($0.grams.fr()) g/U" }.joined(separator: " ; ")
    }

    /// Pour les exports JSON : le ratio seul, ou les plages (« à partir de » HH:MM et g/U) s'il y en a plusieurs.
    var carbRatioExport: Any {
        guard hasCarbRatioPlages else { return carbRatio }
        return carbRatioSchedule.map { segment -> [String: Any] in
            ["a_partir_de": String(format: "%02d:%02d", segment.startMinutes / 60, segment.startMinutes % 60), "g_par_U": segment.grams]
        }
    }

    /// 1080 → « 18 h », 1110 → « 18 h 30 ».
    static func minutesText(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
    }
}
