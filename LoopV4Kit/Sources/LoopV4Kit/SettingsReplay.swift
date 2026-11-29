import Foundation

// Rejeu d'une correction des réglages sur les 14 derniers jours (spec § 11 bis), avant de l'appliquer.
// Fonction pure : le moteur tourne dans des journaux en mémoire, rien n'est écrit ni envoyé à la pompe.

/// Verdict du rejeu d'une correction.
public struct ReplayVerdict: Equatable, Sendable {
    public var accepted: Bool
    /// Raison en français.
    public var reason: String
    /// Réglages après les corrections acceptées par `AlgorithmSettings.applying`.
    public var settings: AlgorithmSettings
    /// Corrections refusées avant le rejeu (paramètre inconnu, sécurité, hors bornes).
    public var rejected: [SettingChange]
    /// Boucles rejouées.
    public var loops: Int
    public var currentTimeInRange: Double?
    public var candidateTimeInRange: Double?
    /// Plus basse glycémie simulée avec les nouveaux réglages.
    public var minimumSimulated: Double?
    /// Insuline du fantôme en plus (négatif : en moins) avec les nouveaux réglages, en U.
    public var extraGhostUnits: Double
    /// Jours dont le fichier d'entrées était illisible : absents du rejeu.
    public var skippedDays: [String] = []
    /// Boucles rejouées dont la dose du fantôme change avec les nouveaux réglages. 0 : le paramètre n'a aucun effet
    /// sur le rejeu (temps dans la cible identique par construction). Information seulement : le verdict n'en
    /// dépend pas.
    public var changedLoops: Int? = nil
}

extension DailyDebrief {
    /// Décisions gardées par le journal en mémoire du rejeu.
    static let replayJournalHours = 24.0

    /// Rejoue le moteur sur les entrées des `days` derniers jours avec les réglages actuels puis avec les
    /// corrections, et compare.
    ///
    /// Glycémie simulée : ESTIMATION. Glycémie réelle − (insuline du fantôme en plus avec les corrections,
    /// accumulée selon la courbe d'action de l'insuline sur 4 h, pic 75 min) × sensibilité. Elle ne tient compte
    /// ni des glucides ni de la réaction de Loop à cette insuline : c'est un filtre prudent, pas une prédiction.
    /// Limites : l'effet n'est évalué qu'aux boucles enregistrées (au débrief de 22 h, les doses du soir n'ont
    /// que quelques heures d'effet simulé, la nuit suivante n'est pas vue : les 13 jours précédents couvrent ce
    /// cas) ; la sensibilité est celle de la boucle observée, pas celle de l'heure de la dose.
    ///
    /// Refus : aucune correction valide, aucune donnée, sensibilité invalide, une hypo simulée créée ou aggravée
    /// (glycémie simulée sous 70 que les corrections ont fait baisser ; une hypo réelle qu'elles n'aggravent pas
    /// ne bloque pas), ou temps dans la cible (70–180) en baisse.
    /// - Parameter skippedDays: jours dont les entrées étaient illisibles, rappelés dans le verdict.
    public static func replay(changes: [SettingChange], settings: AlgorithmSettings, days: Int = 14,
                              journalInputs: [GhostInput], skippedDays: [String] = []) -> ReplayVerdict {
        let (candidate, rejected) = AlgorithmSettings.applying(changes, to: settings)
        var verdict = ReplayVerdict(accepted: false, reason: "", settings: candidate, rejected: rejected, loops: 0,
                                    currentTimeInRange: nil, candidateTimeInRange: nil, minimumSimulated: nil,
                                    extraGhostUnits: 0, skippedDays: skippedDays)
        let skippedNote = skippedDays.isEmpty ? "" : " (jours illisibles ignorés : \(skippedDays.joined(separator: ", ")))"
        func refuse(_ reason: String) -> ReplayVerdict {
            verdict.accepted = false
            verdict.reason = reason + skippedNote
            return verdict
        }
        guard candidate.version != settings.version else {
            return refuse("aucune correction valide (paramètre inconnu, sécurité ou hors bornes)")
        }
        let valid = journalInputs.filter { $0.date.timeIntervalSinceReferenceDate.isFinite }.sorted { $0.date < $1.date }
        guard let last = valid.last else { return refuse("aucune donnée à rejouer") }
        let inputs = valid.filter { $0.date >= last.date.addingTimeInterval(-Double(days) * 86400) }
        verdict.loops = inputs.count

        // Décisions du fantôme (mode `.ghost`, seul face au réel) avec les deux réglages, chacun dans un journal en
        // mémoire qui ne garde que 24 h (le moteur n'a besoin que de 6 h) : coût linéaire en nombre de boucles.
        func doses(_ s: AlgorithmSettings) -> [Double] {
            let journal = GhostJournal.inMemory(keepingHours: replayJournalHours)
            return inputs.map { GhostEngine.run($0, journal: journal, settings: s, mode: .ghost).totalUnits }
        }
        let extra = zip(doses(candidate), doses(settings)).map { $0 - $1 }
        guard extra.allSatisfy(\.isFinite) else { return refuse("doses rejouées incohérentes") }
        verdict.extraGhostUnits = extra.reduce(0, +)
        verdict.changedLoops = extra.filter { abs($0) > 1e-9 }.count

        var actual: [Double] = []
        var simulated: [Double] = []
        // Doses plus anciennes que leur durée d'action : effet complet, cumulé une fois pour toutes (deux curseurs, les
        // entrées étant triées) ; seules les doses encore en action sont recalculées : coût linéaire.
        var settledEffect = 0.0
        var firstActive = 0
        for (i, input) in inputs.enumerated() {
            while firstActive < i,
                  input.date.timeIntervalSince(inputs[firstActive].date) / 60
                    >= inputs[firstActive].curves.curve(at: inputs[firstActive].date).totalMinutes {
                settledEffect += extra[firstActive]
                firstActive += 1
            }
            guard let g = input.glucose.filter({ $0.date <= input.date && $0.mgdl.isFinite })
                .max(by: { $0.date < $1.date })?.mgdl else { continue }
            let sensitivity = input.therapy.sensitivity
            guard sensitivity.isFinite, sensitivity > 0 else { return refuse("sensibilité invalide dans les données") }
            var effect = settledEffect
            for k in firstActive...i where extra[k] != 0 {
                effect += extra[k] * inputs[k].curves.curve(at: inputs[k].date).cumulativeEffect(
                    minutes: input.date.timeIntervalSince(inputs[k].date) / 60)
            }
            actual.append(g)
            simulated.append(g - effect * sensitivity)
        }
        guard !actual.isEmpty else { return refuse("aucune glycémie à rejouer") }
        func tir(_ values: [Double]) -> Double {
            Double(values.filter { $0 >= low && $0 <= high }.count) / Double(values.count)
        }
        verdict.currentTimeInRange = tir(actual)
        verdict.candidateTimeInRange = tir(simulated)
        verdict.minimumSimulated = simulated.min()

        if let worst = zip(actual, simulated).filter({ $1 < low && $1 < $0 - 1e-9 }).min(by: { $0.1 < $1.1 }) {
            return refuse("hypo simulée : \(MealReview.number(worst.1)) mg/dL au lieu de "
                          + "\(MealReview.number(worst.0)) mg/dL")
        }
        if tir(simulated) < tir(actual) - 1e-9 {
            return refuse("temps dans la cible en baisse : \(MealReview.number(tir(simulated) * 100)) % au lieu de "
                          + "\(MealReview.number(tir(actual) * 100)) %")
        }
        verdict.accepted = true
        verdict.reason = "rejeu sur \(inputs.count) boucles : aucune hypo créée ni aggravée, temps dans la cible "
            + "\(MealReview.number(tir(simulated) * 100)) % (avant \(MealReview.number(tir(actual) * 100)) %)"
            + skippedNote
        return verdict
    }
}
