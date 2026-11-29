import Foundation

/// Alertes de santé tirées du cache des mesures de la montre : cœur au repos inhabituel, oxygène bas la nuit,
/// événement cardiaque. Logique pure (aucune lecture de Santé) ; chaque alerte est un signal d'information.
enum HealthAlerts {
    /// Écart au-dessus de la moyenne de référence, en bpm.
    static let restingMargin = 7.0
    static let restingDays = 3
    static let baselineDays = 30
    static let minimumBaseline = 14
    static let oxygenFloor = 90.0
    static let oxygenNights = 2
    static let eventWindow: TimeInterval = 7 * 86_400
    static let prefix = "glucoprot.health."

    static func alerts(vitals: VitalsCache, present: Set<Vital>, now: Date, calendar: Calendar = .current) -> [ForecastAlert] {
        var found: [ForecastAlert] = []
        if present.contains(.heartEvents), let event = latestEvent(vitals: vitals, present: present, now: now) {
            let date = event.date.formatted(.dateTime.day().month(.wide).hour().minute())
            found.append(ForecastAlert(kind: .heartEvent, title: "Événement cardiaque signalé par la montre",
                                       message: "\(event.kind.label) le \(date). Signal d'information, à surveiller."))
        }
        if present.contains(.oxygen), let lowest = lowNightOxygen(vitals, now: now, calendar: calendar) {
            found.append(ForecastAlert(kind: .lowNightOxygen, title: "Oxygène bas la nuit",
                                       message: "Sous 90 % deux nuits de suite (minimum \(Int(lowest.rounded())) %). Signal d'information, à surveiller."))
        }
        if present.contains(.restingHeartRate), let (recent, usual) = highResting(vitals, now: now, calendar: calendar) {
            found.append(ForecastAlert(kind: .restingHeartHigh, title: "Cœur au repos plus haut que d'habitude",
                                       message: "\(Int(recent.rounded())) bpm ces 3 derniers jours, contre \(Int(usual.rounded())) bpm en moyenne sur 30 jours. Peut accompagner une infection, de la fatigue ou du stress — à surveiller."))
        }
        return found
    }

    /// Événement cardiaque le plus récent des 7 derniers jours.
    static func latestEvent(vitals: VitalsCache, present: Set<Vital>, now: Date) -> HeartEvent? {
        guard present.contains(.heartEvents) else { return nil }
        let start = now.addingTimeInterval(-eventWindow)
        return vitals.days.flatMap(\.heartEvents).filter { $0.date >= start && $0.date <= now }.max { $0.date < $1.date }
    }

    /// Une notification d'alerte santé par jour au plus ; un événement cardiaque une seule fois.
    static func toNotify(_ alerts: [ForecastAlert], lastNotified: Date?, lastEventNotified: Date?, latestEvent: Date?,
                         now: Date, calendar: Calendar = .current) -> ForecastAlert? {
        if let lastNotified, calendar.isDate(lastNotified, inSameDayAs: now) { return nil }
        return alerts.first { alert in
            guard alert.kind == .heartEvent else { return true }
            guard let latestEvent else { return false }
            return lastEventNotified.map { latestEvent > $0 } ?? true
        }
    }

    // MARK: Détection

    /// Valeurs des jours consécutifs se terminant aujourd'hui ou hier (du plus ancien au plus récent) et décalage de la
    /// fin en jours ; nil s'il manque une valeur.
    private static func consecutive(_ count: Int, vitals: VitalsCache, now: Date, calendar: Calendar,
                                    value: (DailyVitals) -> Double?) -> (values: [Double], endOffset: Int)? {
        let today = calendar.startOfDay(for: now)
        for endOffset in [0, 1] {
            let values = (0..<count).reversed().compactMap { back -> Double? in
                guard let day = calendar.date(byAdding: .day, value: -(back + endOffset), to: today),
                      let item = vitals.day(day, calendar: calendar) else { return nil }
                return value(item)
            }
            if values.count == count { return (values, endOffset) }
        }
        return nil
    }

    /// Moyenne des 3 derniers jours et moyenne de référence (les 30 jours d'avant), si chaque jour dépasse la référence + 7 bpm.
    private static func highResting(_ vitals: VitalsCache, now: Date, calendar: Calendar) -> (Double, Double)? {
        guard let run = consecutive(restingDays, vitals: vitals, now: now, calendar: calendar, value: \.restingHeartRate),
              let firstDay = calendar.date(byAdding: .day, value: -(restingDays - 1 + run.endOffset), to: calendar.startOfDay(for: now)),
              let from = calendar.date(byAdding: .day, value: -baselineDays, to: firstDay) else { return nil }
        let reference = vitals.days.filter { $0.day >= from && $0.day < firstDay }.compactMap(\.restingHeartRate)
        guard reference.count >= minimumBaseline else { return nil }
        let usual = reference.reduce(0, +) / Double(reference.count)
        guard run.values.allSatisfy({ $0 > usual + restingMargin }) else { return nil }
        return (run.values.reduce(0, +) / Double(run.values.count), usual)
    }

    /// Plus bas minimum d'oxygène des deux dernières nuits, si toutes deux sont sous 90 %.
    private static func lowNightOxygen(_ vitals: VitalsCache, now: Date, calendar: Calendar) -> Double? {
        guard let mins = consecutive(oxygenNights, vitals: vitals, now: now, calendar: calendar, value: \.oxygenMin)?.values,
              mins.allSatisfy({ $0 < oxygenFloor }) else { return nil }
        return mins.min()
    }
}
