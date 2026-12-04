import Foundation

// Doses proposées à valider (semi-fermée et fermée). Le moteur propose ; l'utilisateur valide ou refuse, dans Loop
// ou depuis la notification. La pompe ne parle qu'à un seul appareil : connectée au PDM, Loop ne peut rien lui
// envoyer, la proposition est une simulation (rien d'injecté, rien à faire) ; connectée à Loop, la dose validée est
// envoyée par Loop. À la validation, la dose est revérifiée sur la décision la plus récente : jamais plus
// que proposé, rien si un verrou ou une alerte de repas est apparu, rien au-delà de 10 min. Fonctions pures : rien
// n'est envoyé ni noté ici.

/// Une dose à valider.
public struct BolusProposal: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Dose de repas « par habitude » de l'algorithme sur mesure (fractions de 2 U au plus).
        case meal
        /// Repas saisi dans Gluciprote, ou dose estimée à l'heure habituelle du repas (décision de Caroline du
        /// 19/11/2026) : proposée en semi-fermée ET en fermée, même sous 120 mg/dL (seul le verrou V1 est levé).
        case enteredMeal
        /// Semi-fermée (19/11/2026) : toute correction de l'algorithme choisi, plafonnée à 5 U. Fermée : correction
        /// au-delà de la limite de validation (la dose ordinaire, jamais la correction complète).
        case correction
    }

    public var id: UUID
    /// Heure de la décision qui l'a proposée.
    public var date: Date
    public var kind: Kind
    public var units: Double
    public var glucose: Double?
    public var reason: String
    public var mode: LoopMode
    /// Pompe pas connectée à Loop (sur le PDM) : simulation, rien ne sera injecté.
    public var simulated: Bool
    /// Fin de validité choisie (dose de repas : 30 min après l'heure du repas, 29/11/2026) ; nil : 10 min.
    public var validUntil: Date?
    /// Dose de repas bloquée par ces verrous et proposée quand même, à accepter explicitement (01/12/2026). Ces
    /// verrous-là ne la retirent plus ; tout autre verrou, oui.
    public var overriddenLocks: [SafetyLock]?
    /// Les verrous en clair avec leurs valeurs (« insuline active 9 U, limite 8 U »).
    public var lockDetails: String?

    public init(id: UUID = UUID(), date: Date, kind: Kind, units: Double, glucose: Double?, reason: String,
                mode: LoopMode, simulated: Bool, validUntil: Date? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.units = units
        self.glucose = glucose
        self.reason = reason
        self.mode = mode
        self.simulated = simulated
        self.validUntil = validUntil
    }

    /// Sans réponse à cette heure, la proposition tombe (jamais moins de 10 min, jamais plus de 2 h).
    public var expires: Date {
        let ordinary = date.addingTimeInterval(BolusProposals.lifetime)
        guard let validUntil else { return ordinary }
        return min(max(validUntil, ordinary), date.addingTimeInterval(2 * 3600))
    }

    /// « Dose de repas proposée : 1,5 U ».
    public var title: String {
        let u = LoopActions.number(units)
        switch kind {
        case .meal, .enteredMeal: return "Dose de repas proposée : \(u) U"
        case .correction: return "Correction proposée : \(u) U"
        }
    }
}

public enum BolusProposals {
    /// Durée de validité d'une proposition.
    public static let lifetime: TimeInterval = 10 * 60
    /// Après une proposition close (refusée, validée, envoyée, expirée), rien n'est reproposé pendant ce délai.
    public static let quietAfterRefusal: TimeInterval = 30 * 60
    /// Plafond absolu d'une dose validée, quelle que soit la décision (défense en profondeur).
    public static let maximumUnits = 2.0
    /// Plafond d'une correction proposée (décision de Caroline du 19/11/2026).
    public static let maximumCorrectionUnits = 5.0

    public static func maximumUnits(for kind: BolusProposal.Kind) -> Double {
        switch kind {
        case .meal: return maximumUnits
        case .correction: return maximumCorrectionUnits
        // Repas saisi : le bolus maximal réglé dans Loop s'applique en plus, à la proposition et à l'envoi.
        case .enteredMeal: return BolusCeiling.limit
        }
    }

    /// Verrous qui empêchent une proposition de ce type. Repas saisi ou estimé à l'heure du repas : la glycémie
    /// sous 120 mg/dL (V1) ne bloque pas (décision du 19/11/2026) ; tous les autres verrous restent.
    public static func blocking(_ locks: [SafetyLock], for kind: BolusProposal.Kind) -> [SafetyLock] {
        kind == .enteredMeal ? locks.filter { $0 != .lowGlucose } : locks
    }

    /// Proposition d'un repas saisi ou estimé (`units` : dose calculée par Gluciprote). nil en boucle ouverte ou
    /// sans dose. `maxBolus` : bolus maximal réglé dans Loop.
    /// Valable jusqu'à 30 min après l'heure du repas (`mealTime` ; nil : l'heure de la saisie).
    public static let mealValidityAfterMeal: TimeInterval = 30 * 60

    public static func mealProposal(units: Double, maxBolus: Double, glucose: Double?, reason: String, mode: LoopMode,
                                    simulated: Bool, now: Date, mealTime: Date? = nil) -> BolusProposal? {
        guard mode != .open, units.isFinite, maxBolus.isFinite, maxBolus > 0 else { return nil }
        let capped = CorrectionPolicy.roundDown(min(units, maxBolus, maximumUnits(for: .enteredMeal)))
        guard capped > 0 else { return nil }
        return BolusProposal(date: now, kind: .enteredMeal, units: capped, glucose: glucose, reason: reason, mode: mode,
                             simulated: simulated,
                             validUntil: (mealTime ?? now).addingTimeInterval(mealValidityAfterMeal))
    }

    /// Correction à proposer selon le mode et l'algorithme choisi dans Réglages › Mode de boucle. nil : aucune.
    /// - Semi-fermée (19/11/2026) : TOUTE correction est proposée, jamais envoyée seule. Loop d'origine : sa
    ///   correction complète (`loopCorrection`, celle de son écran Bolus) ; sur mesure : la correction de la
    ///   décision ; Trio : son microbolus (`trioCorrection`, nil tant que Trio ne pilote pas une vraie pompe).
    /// - Fermée : seulement la correction que l'algorithme sur mesure demande de valider, quand il est choisi.
    /// Toujours arrondie vers le bas, plafonnée à `maximumCorrectionUnits`.
    public static func correctionToValidate(decision: GhostDecision, mode: LoopMode, algorithm: AutomaticAlgorithm,
                                            loopCorrection: Double, trioCorrection: Double?) -> Double? {
        let ordinary = decision.needsValidation ? decision.validationUnits : nil
        let raw: Double?
        switch mode {
        case .open: raw = nil
        case .closed where AutomaticBolus.allowed: raw = algorithm == .custom ? ordinary : nil
        case .closed, .semiClosed:
            // Sans bolus automatique (26/11/2026), la fermée propose ses corrections comme la semi-fermée.
            switch algorithm {
            case .loopOriginal: raw = loopCorrection
            case .custom: raw = ordinary ?? decision.correctionUnits
            case .trio: raw = trioCorrection
            }
        }
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        let units = CorrectionPolicy.roundDown(min(raw, maximumCorrectionUnits))
        return units > 0 ? units : nil
    }

    /// Proposition d'une décision prise en direct : la dose de repas proposée (semi-fermée), sinon la correction
    /// à valider. nil en boucle ouverte, avec un verrou actif, ou sans dose.
    /// - Parameter correction: correction à proposer (`correctionToValidate`) ; nil : aucune.
    /// - Parameter source: nom de l'algorithme qui l'a calculée, pour le motif affiché.
    public static func proposal(from decision: GhostDecision, mode: LoopMode, simulated: Bool,
                                correction: Double? = nil, source: String? = nil,
                                habitMeal: Bool = true) -> BolusProposal? {
        guard mode != .open, !decision.reconstructed, decision.locks.isEmpty, decision.alert == nil else { return nil }
        // Jamais au-delà du plafond absolu, dès la proposition. `habitMeal` : faux si l'algorithme sur mesure n'est
        // pas celui choisi (ses doses de repas « par habitude » restent alors une simulation).
        let meal = min(decision.proposedMealUnits, maximumUnits)
        if habitMeal, meal > 0, meal.isFinite {
            return BolusProposal(date: decision.date, kind: .meal, units: meal, glucose: decision.glucose,
                                 reason: decision.reason, mode: mode, simulated: simulated)
        }
        if let units = correction.map({ min($0, maximumCorrectionUnits) }), units > 0, units.isFinite {
            let reason = source.map { "Calcul : \($0). " } ?? ""
            return BolusProposal(date: decision.date, kind: .correction, units: units, glucose: decision.glucose,
                                 reason: reason + decision.reason, mode: mode, simulated: simulated)
        }
        return nil
    }

    public enum Check: Equatable, Sendable {
        /// Dose à faire (≤ dose proposée).
        case give(Double)
        case expired
        /// Plus à donner, avec la raison en clair.
        case noLongerNeeded(String)
    }

    /// Revérification au moment de valider. `latest` : décision en direct la plus récente (nil : aucune connue).
    /// `latestCorrection` : correction que l'algorithme choisi demande à la décision la plus récente (0 : plus
    /// aucune) ; nil : pas recalculable (algorithme sur mesure en simulation, qui compte ses propres doses comme
    /// données), la dose proposée est alors gardée, sous les seuls verrous.
    public static func check(_ proposal: BolusProposal, latest: GhostDecision?, latestCorrection: Double? = nil,
                             now: Date) -> Check {
        // Heure de l'iPhone antérieure à la proposition (horloge changée) : dans le doute, expirée.
        guard now < proposal.expires, now >= proposal.date.addingTimeInterval(-60) else { return .expired }
        guard proposal.units > 0, proposal.units.isFinite, proposal.units <= maximumUnits(for: proposal.kind) else {
            return .noLongerNeeded("Dose incohérente")
        }
        guard let latest, latest.date > proposal.date, !latest.reconstructed else { return .give(proposal.units) }
        let locks = blocking(latest.locks, for: proposal.kind).filter { !(proposal.overriddenLocks ?? []).contains($0) }
        if !locks.isEmpty {
            return .noLongerNeeded("Verrous apparus depuis : " + locks.map(\.label).joined(separator: ", "))
        }
        // Les alertes de repas du sur mesure concernent ses doses « par habitude », pas un repas saisi.
        if let alert = latest.alert, proposal.kind != .enteredMeal {
            return .noLongerNeeded("Alerte repas depuis : \(alert.label)")
        }
        switch proposal.kind {
        case .enteredMeal:
            return .give(proposal.units)
        case .meal:
            // Le moteur ne repropose pas une dose de repas déjà proposée : rien à recalculer, seulement la sécurité.
            return .give(proposal.units)
        case .correction:
            guard let current = latestCorrection else { return .give(proposal.units) }
            guard current > 0, current.isFinite else { return .noLongerNeeded("La correction n'est plus nécessaire") }
            return .give(min(proposal.units, current))
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Carte de l'écran principal de Loop, au-dessus du bandeau du mode : la dose à valider et ses deux boutons.
/// Affichage seulement : « Valider » ne fait que lancer la revérification (Loop).
public struct BolusProposalCard: View {
    let proposal: BolusProposal
    let onValidate: () -> Void
    let onRefuse: () -> Void
    /// « Modifier » (01/12/2026) : ouvre l'écran Bolus avec la dose proposée, à ajuster.
    let onModify: (() -> Void)?

    public init(proposal: BolusProposal, onValidate: @escaping () -> Void, onRefuse: @escaping () -> Void,
                onModify: (() -> Void)? = nil) {
        self.proposal = proposal
        self.onValidate = onValidate
        self.onRefuse = onRefuse
        self.onModify = onModify
    }

    private var locked: Bool { !(proposal.overriddenLocks ?? []).isEmpty }

    private var tint: Color { proposal.simulated ? .gray : .blue }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label((proposal.simulated ? "Simulation · " : "") + proposal.title, systemImage: "syringe")
                .font(.headline)
            Text(proposal.simulated
                 ? "Pompe connectée au PDM : Loop ne peut rien lui envoyer. Rien n'est injecté, rien à faire. Valider ou refuser est seulement noté au journal."
                 : "À valider avant \(proposal.expires.formatted(date: .omitted, time: .shortened)) : Loop enverra la dose à la pompe.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if locked {
                Text("⚠️ Verrou de sécurité : " + (proposal.lockDetails ?? "")
                     + ". Loop n'enverra la dose que si tu l'acceptes explicitement.")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(action: onValidate) {
                    Text(locked ? "Envoyer quand même" : "Valider").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(locked ? .orange : tint)
                if let onModify, !proposal.simulated {
                    Button(action: onModify) {
                        Text(locked ? "Changer la dose" : "Modifier").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button(role: .destructive, action: onRefuse) {
                    Text(locked ? "Ne rien envoyer" : "Refuser").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.5), lineWidth: 1))
    }
}
#endif
