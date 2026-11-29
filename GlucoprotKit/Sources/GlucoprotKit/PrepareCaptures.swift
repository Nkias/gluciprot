import SwiftUI

#if DEBUG
/// Captures dans le simulateur seulement : `-GluciproteCaptures prepare|meal` ouvre l'onglet et remplit
/// l'onglet Préparer d'un modèle, d'un brouillon et d'une mesure récente ; `menu` ouvre le menu ☰,
/// `menu-reglages` ouvre Configuration depuis le menu, `sommeil` ouvre Suivi avec des nuits myAir inventées. Sans l'argument, rien ne se passe.
enum PrepareCaptures {
    static var screen: String? { UserDefaults.standard.string(forKey: "GluciproteCaptures") }

    @MainActor
    static func apply(store: Store, navigation: AppNavigation) {
        guard let screen else { return }
        if screen == "menu" || screen == "menu-reglages" {
            if screen == "menu" { navigation.isMenuOpen = true } else { navigation.open(.settings) }
            return
        }
        // `ecran-<nom>` : ouvre un écran du menu (`ecran-careAgenda`, `ecran-mealHistory`).
        if screen.hasPrefix("ecran-") || screen == "journee" {
            // Repas et mesures inventés sur 12 jours, seulement dans le simulateur, pour voir Journée et l'archive.
            // Remplace les repas du simulateur à chaque lancement de capture.
            let calendar = Calendar.current
            let item = MealItem(foodName: "Pâtes complètes", quantity: 180, unit: "g", grams: 180, carbs: 45, protein: 9, salt: 0,
                                kcal: 240, portions: 1, potassiumRich: false)
            let today = calendar.startOfDay(for: .now)
            var meals: [Meal] = [], readings: [GlucoseReading] = []
            func add(_ date: Date, _ mgdl: Double, after: Double) {
                meals.append(Meal(date: date, items: [item], glucose: nil, bolus: 3.5))
                readings.append(GlucoseReading(date: date.addingTimeInterval(120), mgdl: mgdl, source: .loop))
                readings.append(GlucoseReading(date: date.addingTimeInterval(7200), mgdl: after, source: .loop))
            }
            // Aujourd'hui : un repas d'il y a 2 h 10 s'il tombe aujourd'hui, sinon juste après minuit.
            let recent = Date.now.addingTimeInterval(-7800)
            add(recent >= today ? recent : today.addingTimeInterval(60), 142, after: 168)
            for back in 1...12 {
                let day = calendar.date(byAdding: .day, value: -back, to: today) ?? today
                for (hour, mgdl) in [(8, 62.0), (12, 142.0), (19, 210.0)] {
                    add(day.addingTimeInterval(Double(hour) * 3600), mgdl, after: mgdl + 30 - Double(back * 5))
                }
            }
            store.meals = meals
            store.mergeSensorReadings(readings.filter { $0.date < .now })
            if screen == "journee" {
                // Journée défile jusqu'au repas d'aujourd'hui.
                if let first = meals.first { navigation.showInDay(first) } else { navigation.tab = .day }
            } else if let menu = MenuScreen(rawValue: String(screen.dropFirst("ecran-".count))) {
                navigation.open(menu)
            }
            return
        }
        if screen == "sommeil" {
            // 40 nuits inventées, seulement dans le simulateur, pour voir la carte Sommeil de Suivi.
            if store.sleepNights.isEmpty {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd"
                store.mergeSleepNights((1...40).map { back in
                    let day = Calendar.current.date(byAdding: .day, value: -back, to: .now) ?? .now
                    let usage = back % 9 == 0 ? 170.0 : 380 + Double((back * 37) % 140)
                    return MyAirNight(startDate: formatter.string(from: day), totalUsage: usage, sleepScore: 70 + Double(back % 25),
                                      usageScore: nil, ahiScore: nil, maskScore: nil, leakScore: nil,
                                      ahi: 1 + Double((back * 13) % 60) / 10, maskPairCount: 1, leakPercentile: Double(back % 30))
                })
            }
            navigation.tab = .trends
            return
        }
        if screen == "mealhours" {
            store.settings.mealTimes[MealMoment.breakfast.rawValue] = 6 * 60 + 45
            if store.settings.mealTimeRules.isEmpty {
                store.settings.mealTimeRules = [MealTimeRule(moment: .breakfast, weekdays: MealTimeRule.weekend, minutes: 8 * 60 + 30)]
            }
            return
        }
        navigation.tab = screen == "meal" ? .meal : .prepare
        func food(_ name: String) -> Food? { store.foods.first { $0.name.lowercased().hasPrefix(name) } }
        func entry(_ name: String, _ grams: Double) -> MealTemplate.Entry? {
            food(name).map { MealTemplate.Entry(foodID: $0.id, quantity: grams, mode: .grams) }
        }
        if store.mealModels.isEmpty {
            var model = MealModel.empty(name: "Féculent · viande · légume")
            model.slots[0].options = [entry("riz", 150), entry("pâtes", 180), entry("pomme de terre", 200)].compactMap { $0 }
            model.slots[0].defaultIndex = 0
            model.slots[1].options = [entry("poulet", 120)].compactMap { $0 }
            model.slots[1].defaultIndex = 0
            model.slots[2].options = [entry("haricot", 150)].compactMap { $0 }
            model.slots[2].defaultIndex = 0
            store.mealModels = [model]
            store.addDraft(moment: .lunch, entries: model.entries(choosing: model.defaultChoice))
        }
        if BolusPreview.freshReading(store: store.glucoseReadings, libre: nil) == nil {
            store.mergeSensorReadings([GlucoseReading(date: .now.addingTimeInterval(-120), mgdl: 162, source: .libre)])
        }
    }
}

/// `-GluciproteCaptures mealhours` : la page « Heures des repas » par-dessus l'app.
struct MealHoursCapture: ViewModifier {
    func body(content: Content) -> some View {
        content.sheet(isPresented: .constant(PrepareCaptures.screen == "mealhours")) {
            NavigationStack {
                SettingsPage(title: "Heures des repas") { MealHoursSection(footer: "") }
            }
        }
    }
}
#endif
