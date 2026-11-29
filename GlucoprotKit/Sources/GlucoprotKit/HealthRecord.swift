import Foundation

/// Nature d'un échantillon écrit dans Santé.
enum HealthKind: String, Codable {
    case carbs, protein, fat, energy, bolus, basal, glucose, weight
}

/// Un échantillon à écrire dans Santé. `syncID` identifie la donnée de façon stable,
/// `fingerprint` change quand sa valeur ou sa date change (pour savoir quand la réécrire).
/// Ce n'est pas la version de synchronisation de HealthKit, qui doit croître strictement.
struct HealthRecord: Hashable {
    var syncID: String
    var fingerprint: Int
    var kind: HealthKind
    /// g, kcal, U, mg/dL ou kg.
    var value: Double
    var start: Date
    /// Égal à `start`, sauf pour la basale de pompe (durée du segment).
    var end: Date
}

enum HealthRecords {
    /// Avant cette heure du repas, et jusqu'à 15 min après, une dose de pompe est celle du repas
    /// (écran de bolus de Loop resté ouvert).
    static let pumpMatchBefore: TimeInterval = 3 * 60
    static let pumpMatchAfter: TimeInterval = 15 * 60

    /// Tout ce que Gluciprote doit avoir dans Santé depuis `since`. `linkedLoopCarbs` : entrées de Loop
    /// créées pour un repas de Gluciprote (`LoopMealLog`), jamais écrites à part, même si le repas a changé.
    /// Bolus : avec une pompe, sa dose fait foi (`pumpConfigured`, `knownPumpBoluses` : heures des doses de
    /// pompe déjà dans le registre, qui ne sont plus lues après 24 h). `weights` : pesées, écrites en masse corporelle.
    static func make(meals: [Meal], penBasals: [PenBasalInjection], readings: [GlucoseReading],
                     pumpDeliveries: [InsulinDelivery], loopCarbs: [LoopCarbEntry], linkedLoopCarbs: Set<UUID>,
                     since: Date, pumpConfigured: Bool = false, knownPumpBoluses: [Date] = [], weights: [WeightEntry] = [],
                     now: Date = .now) -> [HealthRecord] {
        var records: [HealthRecord] = []
        let pumpBoluses = pumpDeliveries.filter { $0.kind == .bolus && $0.start >= since && $0.units > 0 }

        // Au stylo (24 dernières heures) : le repas porte le bolus, et la dose notée dans Loop pour lui
        // (même heure à 3 min près, mêmes unités) n'est pas écrite à part.
        let penMeals = meals.filter { $0.byPen == true && $0.bolus > 0 && $0.date >= now.addingTimeInterval(-24 * 3600) }
        let carriedByPen = Set(pumpBoluses.filter { delivery in
            penMeals.contains { abs($0.date.timeIntervalSince(delivery.start)) <= 180 && abs($0.bolus - delivery.units) <= 0.05 }
        }.map(\.id))

        // Autres repas : la dose de pompe rapprochée fait foi, et le bolus du repas n'est pas écrit.
        let doses = pumpBoluses.filter { !carriedByPen.contains($0.id) }.map(\.start) + knownPumpBoluses
        let matched = pumpMatchedMeals(meals.filter { $0.byPen != true && $0.bolus > 0 && $0.date >= since }, doses: doses)

        for meal in meals where meal.date >= since {
            let prefix = "meal-\(meal.id.uuidString)"
            // Pompe configurée, repas de moins de 15 min sans dose : la pompe délivre encore, on attend sa dose.
            let awaitingPump = pumpConfigured && meal.byPen != true && meal.date <= now
                && now.timeIntervalSince(meal.date) < pumpMatchAfter
            let writesBolus = !matched.contains(meal.id) && !awaitingPump
            // Les valeurs nulles ou inconnues ne sont pas écrites (pas de total faux dans Santé).
            var values: [(String, HealthKind, Double)] = [
                ("carbs", .carbs, meal.carbs),
                ("protein", .protein, meal.protein),
                ("bolus", .bolus, writesBolus ? meal.bolus : 0),
            ]
            if let fat = meal.fat { values.append(("fat", .fat, fat)) }
            if !meal.hasUnknownKcal { values.append(("energy", .energy, meal.kcal)) }
            for (suffix, kind, value) in values where value > 0 {
                records.append(record("\(prefix)-\(suffix)", kind, value, meal.date))
            }
        }

        for entry in weights where entry.date >= since && entry.kg > 0 {
            records.append(record("weight-\(entry.id.uuidString)", .weight, entry.kg, entry.date))
        }

        for pen in penBasals where pen.date >= since && pen.units > 0 {
            records.append(record("pen-basal-\(pen.id.uuidString)", .basal, pen.units, pen.date))
        }

        // Glucides saisis dans Loop ; ceux qui viennent d'un repas de Gluciprote sont déjà écrits avec lui
        // (lien enregistré, ou à défaut, pour les repas d'avant ce lien, même heure et même quantité).
        for entry in loopCarbs where entry.date >= since && entry.grams > 0 && !linkedLoopCarbs.contains(entry.id)
            && !LoopCarbMatching.isFromGluciprote(entry: entry, meals: meals) {
            records.append(record("loop-carbs-\(entry.id.uuidString)", .carbs, entry.grams, entry.date))
        }

        // Une mesure par minute (le Libre et Loop lisent souvent le même capteur).
        var seenMinutes = Set<Int>()
        for reading in readings.sorted(by: { $0.date < $1.date }) where reading.date >= since && reading.mgdl > 0 {
            let minute = Int(reading.date.timeIntervalSince1970 / 60)
            guard seenMinutes.insert(minute).inserted else { continue }
            records.append(record("glucose-\(minute)", .glucose, reading.mgdl, reading.date))
        }

        for delivery in pumpDeliveries where delivery.start >= since && delivery.units > 0 {
            let startSecond = Int(delivery.start.timeIntervalSince1970.rounded())
            switch delivery.kind {
            case .bolus:
                if carriedByPen.contains(delivery.id) { continue }
                records.append(record("pump-bolus-\(startSecond)", .bolus, delivery.units, delivery.start))
            case .basal:
                records.append(record("pump-basal-\(startSecond)", .basal, delivery.units, delivery.start, end: delivery.end))
            }
        }

        return records.sorted { ($0.start, $0.syncID) < ($1.start, $1.syncID) }
    }

    /// Repas rapprochés un à un d'une dose de pompe, dans [heure − 3 min, heure + 15 min] : les paires les
    /// plus proches d'abord, une dose ne sert qu'à un repas. Les doses sont comparées à la seconde.
    static func pumpMatchedMeals(_ meals: [Meal], doses: [Date]) -> Set<UUID> {
        let seconds = Set(doses.map { Int($0.timeIntervalSince1970.rounded()) }).sorted()
        var pairs: [(gap: TimeInterval, meal: Meal, dose: Int)] = []
        for meal in meals {
            for dose in seconds {
                let gap = TimeInterval(dose) - meal.date.timeIntervalSince1970
                if gap >= -pumpMatchBefore && gap <= pumpMatchAfter { pairs.append((abs(gap), meal, dose)) }
            }
        }
        var matchedMeals = Set<UUID>(), usedDoses = Set<Int>()
        // Ordre total (identifiant en dernier) : le même rapprochement d'un passage à l'autre.
        for pair in pairs.sorted(by: { ($0.gap, $0.meal.date, $0.dose, $0.meal.id.uuidString) < ($1.gap, $1.meal.date, $1.dose, $1.meal.id.uuidString) })
        where !matchedMeals.contains(pair.meal.id) && !usedDoses.contains(pair.dose) {
            matchedMeals.insert(pair.meal.id)
            usedDoses.insert(pair.dose)
        }
        return matchedMeals
    }

    private static func record(_ syncID: String, _ kind: HealthKind, _ value: Double, _ start: Date, end: Date? = nil) -> HealthRecord {
        let end = end ?? start
        return HealthRecord(syncID: syncID, fingerprint: stableFingerprint(value, start, end), kind: kind, value: value, start: start, end: end)
    }

    /// Hash stable d'un lancement à l'autre (`Hasher` est aléatoire à chaque lancement) : FNV-1a
    /// sur la valeur arrondie au centième et les dates à la seconde.
    private static func stableFingerprint(_ value: Double, _ start: Date, _ end: Date) -> Int {
        var hash: UInt64 = 14695981039346656037
        for number in [Int64((value * 100).rounded()), Int64(start.timeIntervalSince1970.rounded()), Int64(end.timeIntervalSince1970.rounded())] {
            for shift in stride(from: 0, to: 64, by: 8) {
                hash = (hash ^ UInt64(truncatingIfNeeded: number >> Int64(shift)) & 0xff) &* 1099511628211
            }
        }
        return Int(truncatingIfNeeded: hash)
    }
}

/// Rapprochement des glucides de Loop avec les repas de Gluciprote.
enum LoopCarbMatching {
    /// Vrai si l'entrée de Loop est celle d'un repas de Gluciprote (à 3 min et 0,5 g près). Filet pour les
    /// repas enregistrés avant `LoopMealLog.Links`.
    static func isFromGluciprote(entry: LoopCarbEntry, meals: [Meal]) -> Bool {
        meals.contains {
            $0.carbs > 0 && abs($0.date.timeIntervalSince(entry.date)) <= 180 && abs($0.carbs - entry.grams) <= 0.5
        }
    }
}
