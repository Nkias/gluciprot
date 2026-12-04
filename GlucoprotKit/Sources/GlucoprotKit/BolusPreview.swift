import Foundation

/// Bolus prévisionnel d'un repas préparé (onglet Préparer, bandeau de l'écran Repas) : même calcul que
/// l'écran Repas, avec la mesure du capteur de moins de 15 min. Sans mesure récente, pas de chiffre.
enum BolusPreview: Equatable {
    case noRecentGlucose
    /// `glucose` dans l'unité des réglages, arrondie comme dans l'écran Repas.
    case result(BolusResult, glucose: Double, readingDate: Date)

    /// Au-delà, la mesure est trop ancienne pour calculer un bolus.
    static let maxReadingAge: TimeInterval = 15 * 60

    /// Dernière mesure du capteur (Loop ou LibreLinkUp) de moins de 15 min.
    static func freshReading(store readings: [GlucoseReading], libre: GlucoseReading?, now: Date = .now) -> GlucoseReading? {
        let reading = [readings.last(where: { $0.source.isSensor }), libre]
            .compactMap { $0 }
            .max { $0.date < $1.date }
        guard let reading, now.timeIntervalSince(reading.date) < maxReadingAge else { return nil }
        return reading
    }

    /// Glycémie d'une mesure dans l'unité des réglages, arrondie à la précision affichée.
    static func roundedGlucose(_ reading: GlucoseReading, unit: GlucoseUnit) -> Double {
        let scale = pow(10, Double(unit.fractionDigits))
        return (reading.value(in: unit) * scale).rounded() / scale
    }

    static func make(carbs: Double, reading: GlucoseReading?, settings: Settings, insulinOnBoard: Double,
                     meals: [Meal], now: Date = .now) -> BolusPreview {
        guard let reading, now.timeIntervalSince(reading.date) < maxReadingAge else { return .noRecentGlucose }
        let glucose = roundedGlucose(reading, unit: settings.glucoseUnit)
        let result = BolusCalculator.compute(
            carbs: carbs, glucose: glucose, settings: settings, at: now, insulinOnBoard: insulinOnBoard,
            carbsOnBoard: GlucoseModel.carbsOnBoard(meals: meals, at: now),
            carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: meals, at: now, settings: settings)
        )
        return .result(result, glucose: glucose, readingDate: reading.date)
    }
}

/// Insuline active retirée du bolus, lue comme dans l'écran Repas.
@MainActor
enum ActiveInsulin {
    /// Sans Loop : estimation à partir des bolus des repas enregistrés, et de ceux des repas supprimés.
    static func estimate(store: Store) -> Double {
        BolusCalculator.activeInsulin(loop: nil, pumpConfigured: false, meals: store.insulinMeals, deletedMeals: LoopMealLog.deletedMealsByID,
                                      settings: store.settings)
    }

    static func current(store: Store, loop: GlucoprotLoopBridge?) async -> Double {
        guard let loop else { return estimate(store: store) }
        let meals = store.insulinMeals, deleted = LoopMealLog.deletedMealsByID, settings = store.settings
        // Dans Loop : sa valeur avec pompe ; sans pompe, la plus grande de sa valeur et de l'estimation.
        let pumpConfigured = loop.isPumpConfigured
        let value = await loop.insulinOnBoard()
        return BolusCalculator.activeInsulin(loop: value, pumpConfigured: pumpConfigured, meals: meals,
                                             deletedMeals: deleted, settings: settings)
    }
}
