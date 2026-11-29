import Foundation
import SwiftUI

/// Valeurs lues par l'écran Loop pour son résumé (interface v5). nil : inconnu, affiché « — ».
public struct LoopSummaryInput: Sendable {
    public var pilot: PumpPilot
    public var now: Date
    /// Basale en cours et dernier bolus (journal de l'insuline).
    public var insulinStatus: InsulinStatus
    public var lastLoop: Date?
    public var insulinOnBoard: Double?
    public var todayBolus: Double?
    public var todayBasal: Double?
    public var carbsOnBoard: Double?
    public var lastCarbsDate: Date?
    public var lastCarbsGrams: Double?
    public var lastGlucose: Date?
    public var reservoir: Double?
    public var patchEnd: Date?

    public init(pilot: PumpPilot, now: Date, insulinStatus: InsulinStatus, lastLoop: Date? = nil,
                insulinOnBoard: Double? = nil, todayBolus: Double? = nil, todayBasal: Double? = nil,
                carbsOnBoard: Double? = nil, lastCarbsDate: Date? = nil, lastCarbsGrams: Double? = nil,
                lastGlucose: Date? = nil, reservoir: Double? = nil, patchEnd: Date? = nil) {
        self.pilot = pilot
        self.now = now
        self.insulinStatus = insulinStatus
        self.lastLoop = lastLoop
        self.insulinOnBoard = insulinOnBoard
        self.todayBolus = todayBolus
        self.todayBasal = todayBasal
        self.carbsOnBoard = carbsOnBoard
        self.lastCarbsDate = lastCarbsDate
        self.lastCarbsGrams = lastCarbsGrams
        self.lastGlucose = lastGlucose
        self.reservoir = reservoir
        self.patchEnd = patchEnd
    }
}

/// Résumé de l'écran Loop rangé par blocs, à la manière d'EasyLoop et d'État chez Medtrum : un titre par thème,
/// une information par ligne. Le mode de boucle est dans le bandeau juste au-dessus, il n'est pas répété.
public struct LoopSummary: Equatable, Sendable {
    public static let basalLabel = "Basale"

    public struct Row: Equatable, Sendable {
        public var label: String
        public var value: String
        /// Valeur à surveiller (boucle ou capteur muets, patch bientôt fini) : affichée en orange.
        public var isWarning: Bool
    }

    public struct Block: Equatable, Sendable {
        public var title: String
        public var rows: [Row]
    }

    public var blocks: [Block]

    static let unknown = "—"
    /// Au-delà, la boucle ou le capteur sont en retard.
    static let staleDelay: TimeInterval = 15 * 60
    /// Patch à changer bientôt.
    static let patchWarning: TimeInterval = 12 * 3600

    public static func make(_ input: LoopSummaryInput, timeZone: TimeZone = .current) -> LoopSummary {
        let now = input.now
        let loopAge = input.lastLoop.map { now.timeIntervalSince($0) }
        let glucoseAge = input.lastGlucose.map { now.timeIntervalSince($0) }
        let patchLeft = input.patchEnd.map { $0.timeIntervalSince(now) }

        let today: String
        if input.todayBolus == nil && input.todayBasal == nil {
            today = unknown
        } else {
            today = "\(units(input.todayBolus)) bolus · \(units(input.todayBasal)) basale"
        }
        let basal = input.insulinStatus.basal == "Basale inconnue"
            ? unknown : strip("Basale ", from: input.insulinStatus.basal)
        let lastMeal: String
        if let date = input.lastCarbsDate, let grams = input.lastCarbsGrams {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            // Comme « Dernier bolus » : un repas de la veille le dit.
            let day = calendar.isDate(date, inSameDayAs: now) ? "" : "hier "
            lastMeal = "\(day)\(LoopActions.time(date, timeZone)) · \(LoopActions.number(grams, digits: 0)) g"
        } else {
            lastMeal = unknown
        }

        return LoopSummary(blocks: [
            Block(title: "BOUCLE", rows: [
                Row(label: "Pompe pilotée par", value: input.pilot.title, isWarning: false),
                Row(label: "Dernière boucle", value: loopAge.map(ago) ?? unknown, isWarning: (loopAge ?? 0) > staleDelay),
            ]),
            Block(title: "INSULINE", rows: [
                Row(label: "Insuline active", value: units(input.insulinOnBoard), isWarning: false),
                Row(label: basalLabel, value: basal, isWarning: false),
                Row(label: "Dernier bolus", value: strip("Dernier bolus ", from: input.insulinStatus.lastBolus), isWarning: false),
                Row(label: "Aujourd'hui", value: today, isWarning: false),
            ]),
            Block(title: "GLUCIDES", rows: [
                Row(label: "Glucides actifs",
                    value: input.carbsOnBoard.map { "\(LoopActions.number($0, digits: 0)) g" } ?? unknown, isWarning: false),
                Row(label: "Dernier repas", value: lastMeal, isWarning: false),
            ]),
            Block(title: "APPAREILS", rows: [
                Row(label: "Capteur", value: glucoseAge.map { "mesure " + ago($0) } ?? unknown,
                    isWarning: (glucoseAge ?? 0) > staleDelay),
                Row(label: "Réservoir", value: input.reservoir.map { "\(LoopActions.number($0, digits: 0)) U" } ?? unknown,
                    isWarning: false),
                Row(label: "Fin du patch", value: patchLeft.map(remaining) ?? unknown,
                    isWarning: patchLeft.map { $0 < patchWarning } ?? false),
            ]),
        ])
    }

    private static func units(_ value: Double?) -> String {
        value.map { "\(LoopActions.number($0)) U" } ?? unknown
    }

    private static func strip(_ prefix: String, from text: String) -> String {
        text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    private static func ago(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "à l'instant" }
        if minutes < 120 { return "il y a \(minutes) min" }
        return "il y a \(minutes / 60) h"
    }

    private static func remaining(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "dépassée" }
        let minutes = Int(seconds / 60)
        let days = minutes / (24 * 60)
        let hours = minutes % (24 * 60) / 60
        if days > 0 { return "dans \(days) j \(hours) h" }
        return "dans \(hours) h \(minutes % 60) min"
    }
}

/// Blocs du résumé : titre en petites majuscules grises, puis une carte avec une ligne par information
/// (libellé à gauche, valeur à droite, orange si elle est à surveiller).
public struct LoopSummaryView: View {
    private let summary: LoopSummary
    /// Ligne « Basale » touchée : renvoie vers la configuration de la basale (nil : pas de redirection).
    private let onBasalTapped: (() -> Void)?

    public init(summary: LoopSummary, onBasalTapped: (() -> Void)? = nil) {
        self.summary = summary
        self.onBasalTapped = onBasalTapped
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(summary.blocks, id: \.title) { block in
                VStack(alignment: .leading, spacing: 6) {
                    Text(block.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    VStack(spacing: 0) {
                        ForEach(Array(block.rows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Divider().padding(.leading, 12) }
                            let content = HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(row.label)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(row.value)
                                    .multilineTextAlignment(.trailing)
                                    .foregroundStyle(row.isWarning ? Color.orange : Color.accentColor)
                                if row.label == LoopSummary.basalLabel, onBasalTapped != nil {
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                            if row.label == LoopSummary.basalLabel, let onBasalTapped {
                                Button(action: onBasalTapped) { content }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Ouvre la configuration de la basale")
                            } else {
                                content
                            }
                        }
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
