import Foundation

/// Pesée datée. `settings.weightKg` reste le dernier poids saisi, utilisé par les calculs de besoins.
struct WeightEntry: Identifiable, Codable, Hashable {
    var id: UUID
    var date: Date
    var kg: Double

    init(id: UUID = UUID(), date: Date, kg: Double) {
        self.id = id
        self.date = date
        self.kg = kg
    }

    /// Lecture tolérante : une pesée sans identifiant en reçoit un.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try container.decode(Date.self, forKey: .date)
        kg = try container.decode(Double.self, forKey: .kg)
    }
}

/// Courbe du poids, calories dépensées et prévision (7 700 kcal = 1 kg). Tous les jours sont des débuts de journée.
enum WeightTrend {
    /// Version de la prévision du poids, notée dans le journal des prévisions.
    static let version = 1
    /// Durée du prolongement de la prévision après aujourd'hui, en jours.
    static let projectionDays = 28
    /// Jours complets dont la moyenne des bilans prolonge la prévision.
    static let averageDays = 14

    /// Calories dépensées d'un jour : énergie au repos plus énergie active.
    struct Expenditure: Equatable {
        var day: Date
        /// Énergie au repos lue dans Santé, ou à défaut le métabolisme de base × 1,2.
        var resting: Double
        /// Faux : pas d'énergie au repos dans Santé ce jour-là, elle est estimée d'après le profil.
        var restingFromHealth: Bool
        /// Énergie active de Santé, ou à défaut l'activité habituelle des réglages.
        var activity: Double
        /// Faux : pas d'énergie active dans Santé ce jour-là, l'activité est estimée.
        var fromHealth: Bool

        var total: Double { resting + activity }
    }

    struct WeightPoint: Hashable {
        var day: Date
        var kg: Double
    }

    /// Morceau de la prévision : d'une pesée à la suivante (ou à aujourd'hui), ou prolongement après aujourd'hui.
    struct Segment: Hashable {
        var points: [WeightPoint]
        var isProjection: Bool
    }

    /// nil sans profil complet (taille, année de naissance, sexe). Sans énergie au repos mesurée (lecture coupée,
    /// ou zéro), le repos est le métabolisme de base × 1,2. Sans énergie active, la dépense d'activité est
    /// l'activité habituelle des réglages (toujours calculée sur l'estimation du repos, pas sur la mesure).
    static func expenditure(day: Date, settings: Settings, weightKg: Double, activeKcal: Double?,
                            restingKcal: Double? = nil) -> Expenditure? {
        guard let basal = settings.basalMetabolism(weightKg: weightKg) else { return nil }
        let estimatedResting = basal * ActivityLevel.sedentary.factor
        let measured = (restingKcal ?? 0) > 0
        let resting = measured ? restingKcal ?? estimatedResting : estimatedResting
        if let activeKcal, activeKcal > 0 {
            return Expenditure(day: day, resting: resting, restingFromHealth: measured, activity: activeKcal, fromHealth: true)
        }
        return Expenditure(day: day, resting: resting, restingFromHealth: measured,
                           activity: max(0, basal * settings.activity.factor - estimatedResting), fromHealth: false)
    }

    /// Effet sur le poids d'un total de calories (écart mangé − dépensé) : 7 700 kcal = 1 kg, signé, arrondi à
    /// `digits` décimales (0,1 kg par défaut ; 0,01 kg pour l'îlot, où l'écart d'une journée en cours est petit).
    static func kgEquivalent(kcal: Double, digits: Int = 1) -> Double {
        let factor = pow(10, Double(digits))
        return (kcal / EnergyNeeds.kcalPerKg * factor).rounded() / factor + 0
    }

    /// Dernière pesée, la plus récente par date.
    static func latest(_ entries: [WeightEntry]) -> WeightEntry? {
        entries.max { $0.date < $1.date }
    }

    /// Poids d'un jour : la dernière pesée de ce jour ou d'avant. Avant la première pesée, la première ;
    /// sans aucune pesée, `fallback`.
    static func weight(on day: Date, entries: [WeightEntry], fallback: Double, calendar: Calendar = .current) -> Double {
        let sorted = entries.sorted { $0.date < $1.date }
        let day = calendar.startOfDay(for: day)
        return sorted.last { calendar.startOfDay(for: $0.date) <= day }?.kg ?? sorted.first?.kg ?? fallback
    }

    /// Courbe réelle : un point par jour, de la première pesée à `through`, avec le dernier poids connu.
    static func carried(entries: [WeightEntry], through: Date, calendar: Calendar = .current) -> [WeightPoint] {
        guard let first = entries.map(\.date).min() else { return [] }
        return days(from: calendar.startOfDay(for: first), to: calendar.startOfDay(for: through), calendar: calendar, inclusive: true)
            .map { WeightPoint(day: $0, kg: weight(on: $0, entries: entries, fallback: 0, calendar: calendar)) }
    }

    /// Bilan d'un jour : calories mangées moins calories dépensées. Un jour sans repas compte l'objectif `goal`.
    static func balance(day: Date, entries: [WeightEntry], meals: [Meal], settings: Settings,
                        activeKcal: [Date: Double], goal: Double, calendar: Calendar = .current) -> Double? {
        Balances(entries: entries, meals: meals, settings: settings, activeKcal: activeKcal, goal: goal, calendar: calendar)
            .balance(calendar.startOfDay(for: day))
    }

    /// Moyenne des bilans des 14 derniers jours complets (aujourd'hui exclu).
    static func averageBalance(entries: [WeightEntry], meals: [Meal], settings: Settings, activeKcal: [Date: Double],
                               goal: Double, now: Date, calendar: Calendar = .current) -> Double? {
        let balances = Balances(entries: entries, meals: meals, settings: settings, activeKcal: activeKcal, goal: goal, calendar: calendar)
        return balances.average(before: calendar.startOfDay(for: now))
    }

    /// Prévision en pointillé : chaque segment part d'une pesée et cumule les bilans des jours complets jusqu'à la
    /// pesée suivante ; le dernier s'arrête aujourd'hui (le jour en cours ne compte qu'à partir de demain), puis la
    /// courbe se prolonge 28 jours avec la moyenne des 14 derniers jours complets. Vide sans pesée ou sans profil.
    static func forecast(entries: [WeightEntry], meals: [Meal], settings: Settings, activeKcal: [Date: Double],
                         goal: Double, now: Date, calendar: Calendar = .current) -> [Segment] {
        let sorted = entries.sorted { $0.date < $1.date }
        let today = calendar.startOfDay(for: now)
        let balances = Balances(entries: sorted, meals: meals, settings: settings, activeKcal: activeKcal, goal: goal, calendar: calendar)
        guard !sorted.isEmpty, balances.balance(today) != nil else { return [] }

        var segments: [Segment] = []
        for (index, entry) in sorted.enumerated() {
            let start = calendar.startOfDay(for: entry.date)
            let end = index + 1 < sorted.count ? calendar.startOfDay(for: sorted[index + 1].date) : today
            var kg = entry.kg
            var points = [WeightPoint(day: start, kg: kg)]
            for day in days(from: start, to: end, calendar: calendar, inclusive: false) {
                kg += (balances.balance(day) ?? 0) / EnergyNeeds.kcalPerKg
                points.append(WeightPoint(day: calendar.date(byAdding: .day, value: 1, to: day) ?? day, kg: kg))
            }
            segments.append(Segment(points: points, isProjection: false))
        }

        if let last = segments.last?.points.last, let average = balances.average(before: today) {
            let points = (0...projectionDays).map { offset in
                WeightPoint(day: calendar.date(byAdding: .day, value: offset, to: last.day) ?? last.day,
                            kg: last.kg + Double(offset) * average / EnergyNeeds.kcalPerKg)
            }
            segments.append(Segment(points: points, isProjection: true))
        }
        return segments
    }

    /// Point de départ, une seule fois : sans historique, le poids des réglages est daté du premier repas
    /// enregistré, à défaut de maintenant.
    static func seed(entries: [WeightEntry], weightKg: Double, meals: [Meal], now: Date) -> WeightEntry? {
        guard entries.isEmpty, weightKg > 0 else { return nil }
        return WeightEntry(date: meals.map(\.date).min() ?? now, kg: weightKg)
    }

    /// Ajoute une pesée ; une pesée du même jour est remplacée (même identifiant, pour Santé). Triées par date.
    static func recording(_ kg: Double, on date: Date, in entries: [WeightEntry], calendar: Calendar = .current) -> [WeightEntry] {
        var entries = entries
        if let index = entries.firstIndex(where: { calendar.isDate($0.date, inSameDayAs: date) }) {
            entries[index].kg = kg
            entries[index].date = date
        } else {
            entries.append(WeightEntry(date: date, kg: kg))
        }
        return entries.sorted { $0.date < $1.date }
    }

    /// Poids plausible d'un adulte : en dehors, une saisie est une frappe en cours ou une erreur.
    static let plausibleKg = 25.0...300.0

    /// Champ Poids de Configuration validé (fin de saisie, page quittée) : le poids à enregistrer comme pesée du
    /// jour, ou nil s'il est inchangé (à 10 g près), illisible ou hors de 25–300 kg.
    static func configurationWeight(_ text: String, current: Double, locale: Locale = .current) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let kg = try? Double(trimmed, format: .number.locale(locale)),
              plausibleKg.contains(kg), abs(kg - current) > 0.01 else { return nil }
        return kg
    }

    /// Jours de `start` à `end` (exclu, ou inclus).
    private static func days(from start: Date, to end: Date, calendar: Calendar, inclusive: Bool) -> [Date] {
        var result: [Date] = []
        var day = start
        while inclusive ? day <= end : day < end {
            result.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    /// Bilans par jour, avec les calories des repas regroupées une seule fois.
    private struct Balances {
        let entries: [WeightEntry]
        let settings: Settings
        let activeKcal: [Date: Double]
        let goal: Double
        let calendar: Calendar
        let eaten: [Date: Double]

        init(entries: [WeightEntry], meals: [Meal], settings: Settings, activeKcal: [Date: Double], goal: Double, calendar: Calendar) {
            self.entries = entries
            self.settings = settings
            self.activeKcal = activeKcal
            self.goal = goal
            self.calendar = calendar
            eaten = Dictionary(grouping: meals) { calendar.startOfDay(for: $0.date) }.mapValues { $0.reduce(0) { $0 + $1.kcal } }
        }

        func balance(_ day: Date) -> Double? {
            let kg = WeightTrend.weight(on: day, entries: entries, fallback: settings.weightKg, calendar: calendar)
            guard let spent = WeightTrend.expenditure(day: day, settings: settings, weightKg: kg, activeKcal: activeKcal[day]) else { return nil }
            return (eaten[day] ?? goal) - spent.total
        }

        func average(before today: Date) -> Double? {
            let values = (1...WeightTrend.averageDays).compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: today).flatMap(balance)
            }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
    }
}
