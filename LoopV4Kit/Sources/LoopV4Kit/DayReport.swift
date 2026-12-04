import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

// Bilan du jour (demande de Caroline du 30/11/2026) : basale réellement délivrée, bolus faits par André et bolus
// envoyés par Loop, ce qui va, ce qui ne va pas, et les changements à envisager. Logique pure, calculée sur les
// doses réelles du journal d'insuline et les glycémies du jour. Les conseils ne changent JAMAIS un réglage : ils sont
// à confirmer sur plusieurs jours et à voir avec le diabétologue.

public struct DayReport: Codable, Equatable, Sendable {
    public var day: Date
    /// Calculé jusqu'à cette heure.
    public var until: Date
    /// Basale réellement délivrée (programmée, temporaires et coupures comprises), en U.
    public var basalDelivered: Double
    /// Ce que la basale programmée seule aurait délivré, en U.
    public var basalScheduled: Double
    /// Minutes de basale relevée au-dessus du programme, et de basale baissée ou coupée.
    public var raisedMinutes: Double
    public var loweredMinutes: Double
    /// Part de la nuit (0 h – 6 h) où la basale a été baissée ou coupée (0 à 1) ; nil si la nuit n'est pas passée.
    public var nightLoweredShare: Double?
    public var userBolusUnits: Double
    public var userBolusCount: Int
    public var appBolusUnits: Double
    public var appBolusCount: Int
    public var timeInRange: Double?
    public var lows: [Date]
    public var peak: Double?
    public var minutesAbove250: Double
    public var good: [String]
    public var bad: [String]
    public var advice: [String]

    public var totalInsulin: Double { basalDelivered + userBolusUnits + appBolusUnits }

    /// Une ligne pour la notification de 22 h.
    public var headline: String {
        "Basale \(LoopActions.number(basalDelivered)) U (programmée \(LoopActions.number(basalScheduled)) U), "
            + "bolus : toi \(LoopActions.number(userBolusUnits)) U, Loop \(LoopActions.number(appBolusUnits)) U."
            + (bad.isEmpty ? "" : " À revoir : \(bad.count) point\(bad.count > 1 ? "s" : "").")
    }
}

public enum DayReportBuilder {
    static let step: TimeInterval = 5 * 60
    /// Bolus « déclaré » et bolus envoyé du même montant à moins de 3 min : une seule dose notée deux fois.
    static let duplicateWindow: TimeInterval = 3 * 60
    /// Bolus manuel après une partie de repas automatique : double bolus possible.
    static let doubleBolusWindow: TimeInterval = 90 * 60

    /// - Parameters:
    ///   - scheduledRate: basale programmée à une heure donnée (U/h), nil si inconnue.
    ///   - autoMealSends: heures des parties de repas envoyées par Loop (journal des actions).
    public static func build(dayStart: Date, now: Date, timeZone: TimeZone, entries: [InsulinLogEntry],
                             scheduledRate: (Date) -> Double?, glucose: [GlucosePoint],
                             autoMealSends: [Date] = []) -> DayReport {
        let dayEnd = dayStart.addingTimeInterval(24 * 3600)
        let until = min(now, dayEnd)
        let real = entries.filter { $0.injected }
        let basalEntries = real.filter { $0.kind != .bolus }.sorted { $0.date < $1.date }

        // Basale, pas de 5 min.
        var delivered = 0.0, scheduledTotal = 0.0, raised = 0.0, lowered = 0.0
        var nightSteps = 0.0, nightLowered = 0.0
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var t = dayStart
        while t < until {
            let length = min(step, until.timeIntervalSince(t))
            let scheduled = scheduledRate(t)
            let running = basalEntries.last { $0.date <= t && ($0.end ?? $0.date) > t }
            let rate: Double? = running.map { $0.kind == .suspend ? 0 : ($0.rate ?? scheduled ?? 0) } ?? scheduled
            if let rate, rate.isFinite { delivered += rate * length / 3600 }
            if let scheduled, scheduled.isFinite {
                scheduledTotal += scheduled * length / 3600
                if let rate {
                    if rate > scheduled + 0.01 { raised += length / 60 }
                    if rate < scheduled - 0.01 { lowered += length / 60 }
                }
                if NightWindow.contains(t, timeZone: timeZone) {
                    nightSteps += length
                    if let rate, rate < scheduled - 0.01 { nightLowered += length }
                }
            }
            t = t.addingTimeInterval(step)
        }

        // Bolus du jour, doublons « déclaré + envoyé » retirés.
        let boluses = real.filter { $0.kind == .bolus && $0.date >= dayStart && $0.date < until && ($0.units ?? 0) > 0 }
            .sorted { $0.date < $1.date }
        var duplicates: [InsulinLogEntry] = []
        let kept = boluses.filter { entry in
            guard entry.declared else { return true }
            let twin = boluses.contains { other in
                !other.declared && abs(other.date.timeIntervalSince(entry.date)) < duplicateWindow
                    && abs((other.units ?? 0) - (entry.units ?? 0)) < 0.01
            }
            if twin { duplicates.append(entry) }
            return !twin
        }
        let app = kept.filter { $0.automatic }
        let user = kept.filter { !$0.automatic }
        let appUnits = app.compactMap(\.units).reduce(0, +)
        let userUnits = user.compactMap(\.units).reduce(0, +)

        // Glycémies.
        let day = glucose.filter { $0.date >= dayStart && $0.date < until && $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        let tir: Double? = day.isEmpty ? nil : Double(day.filter { (70...180).contains($0.mgdl) }.count) / Double(day.count)
        var lows: [Date] = []
        var inLow = false
        for point in day {
            if point.mgdl < 70 {
                if !inLow { lows.append(point.date) }
                inLow = true
            } else if point.mgdl >= 80 {
                inLow = false
            }
        }
        var above250 = 0.0
        for (a, b) in zip(day, day.dropFirst()) where a.mgdl > 250 {
            above250 += min(b.date.timeIntervalSince(a.date), 15 * 60) / 60
        }
        let peak = day.map(\.mgdl).max()

        // Ce qui va, ce qui ne va pas, conseils.
        let time: (Date) -> String = { date in
            let f = DateFormatter()
            f.locale = Locale(identifier: "fr_FR")
            f.timeZone = timeZone
            f.dateFormat = "HH:mm"
            return f.string(from: date)
        }
        let n: (Double) -> String = { LoopActions.number($0) }
        var good: [String] = [], bad: [String] = [], advice: [String] = []
        if let tir {
            let pct = n((tir * 100).rounded())
            if tir >= 0.7 { good.append("\(pct) % du temps dans la cible (70 à 180).") }
            else { bad.append("Seulement \(pct) % du temps dans la cible (70 à 180) ; l'objectif est 70 %.") }
        }
        if !day.isEmpty {
            if lows.isEmpty { good.append("Aucune hypo (rien sous 70).") }
            else { bad.append("Hypo\(lows.count > 1 ? "s" : "") à " + lows.map(time).joined(separator: ", ") + ".") }
        }
        if above250 >= 60 {
            bad.append("\(BasalCutPolicy.durationText(above250 * 60)) au-dessus de 250\(peak.map { " (pic \(n($0.rounded())))" } ?? "").")
        } else if let peak, !day.isEmpty, peak <= 250 {
            good.append("Pic du jour à \(n(peak.rounded())), jamais au-dessus de 250.")
        }
        for entry in duplicates {
            bad.append("Bolus de \(n(entry.units ?? 0)) U noté deux fois à \(time(entry.date)) (déclaré et envoyé par Loop) : compté une fois ; vérifie qu'il n'a pas été fait deux fois.")
        }
        for send in autoMealSends where send >= dayStart && send < until {
            if let extra = user.first(where: { $0.date > send && $0.date.timeIntervalSince(send) < doubleBolusWindow
                                                && ($0.units ?? 0) >= 1 }) {
                let msg = "Bolus à la main de \(n(extra.units ?? 0)) U à \(time(extra.date)), après une partie du repas déjà envoyée par Loop à \(time(send)) : risque de double bolus."
                if !bad.contains(msg) { bad.append(msg) }
            }
        }
        if app.isEmpty && !user.isEmpty {
            good.append("Tous les bolus ont été faits ou validés par toi.")
        }
        if raised >= 180 {
            advice.append("La basale a été relevée \(BasalCutPolicy.durationText(raised * 60)) aujourd'hui : la basale programmée de jour est peut-être trop basse. Si ça se répète plusieurs jours, à voir avec ton diabétologue.")
        }
        if let share = nightSteps >= 3 * 3600 ? nightLowered / nightSteps : nil, share >= 0.5 {
            advice.append("Basale baissée ou coupée \(n((share * 100).rounded())) % de la nuit : la basale de nuit programmée est peut-être trop haute. Si ça se répète plusieurs jours, à voir avec ton diabétologue.")
        }
        if !lows.isEmpty {
            advice.append("Après une hypo, regarde la dose faite dans les 3 h avant : repas surestimé ou bolus en trop.")
        }
        if let tir, tir < 0.7, lows.isEmpty, above250 >= 60 {
            advice.append("Beaucoup de temps haut sans hypo : les doses de repas sont peut-être un peu faibles (ratio glucides). À confirmer sur plusieurs jours.")
        }
        return DayReport(day: dayStart, until: until, basalDelivered: delivered, basalScheduled: scheduledTotal,
                         raisedMinutes: raised, loweredMinutes: lowered,
                         nightLoweredShare: nightSteps >= 3 * 3600 ? nightLowered / nightSteps : nil,
                         userBolusUnits: userUnits, userBolusCount: user.count, appBolusUnits: appUnits,
                         appBolusCount: app.count, timeInRange: tir, lows: lows, peak: peak, minutesAbove250: above250,
                         good: good, bad: bad, advice: advice)
    }
}

/// Dernier bilan calculé par Loop (après chaque boucle), lu par l'onglet Log et la notification de 22 h.
public final class DayReportStore: @unchecked Sendable {
    public static let shared = DayReportStore()
    private let lock = NSLock()
    private var stored: DayReport?

    public var latest: DayReport? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    public func set(_ report: DayReport) {
        lock.lock(); stored = report; lock.unlock()
    }
}

#if canImport(SwiftUI)
/// Carte « Bilan du jour » en tête de l'onglet Log.
struct DayReportSection: View {
    let report: DayReport

    var body: some View {
        Section {
            let n: (Double) -> String = { LoopActions.number($0) }
            row("Basale délivrée", "\(n(report.basalDelivered)) U", detail: "programmée : \(n(report.basalScheduled)) U")
            row("Bolus faits par toi", "\(n(report.userBolusUnits)) U", detail: "\(report.userBolusCount) bolus, validés ou faits à la main")
            row("Bolus envoyés par Loop", "\(n(report.appBolusUnits)) U", detail: "\(report.appBolusCount) bolus automatiques")
            row("Total", "\(n(report.totalInsulin)) U", detail: nil)
            ForEach(report.good, id: \.self) { Label($0, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            ForEach(report.bad, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            ForEach(report.advice, id: \.self) { Label($0, systemImage: "lightbulb").foregroundStyle(.blue) }
        } header: {
            Text("Bilan du jour (jusqu'à \(report.until.formatted(date: .omitted, time: .shortened)))")
        } footer: {
            Text("Les conseils ne changent aucun réglage : à confirmer sur plusieurs jours et à voir avec ton diabétologue.")
        }
        .font(.callout)
    }

    private func row(_ title: String, _ value: String, detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(value).font(.body.weight(.semibold)).monospacedDigit()
        }
    }
}
#endif
