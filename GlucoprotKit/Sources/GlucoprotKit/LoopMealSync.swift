import Foundation

/// Ce qu'un repas de Gluciprote a laissé dans Loop : ses entrées de glucides, et la dose notée à la main
/// pour son bolus s'il y en a une, avec les valeurs envoyées. Une correction du repas est reportée à partir de là.
struct LoopMealLink: Codable, Hashable {
    /// syncIdentifier des entrées de glucides de Loop (`LoopCarbEntry.id`).
    var carbSyncIDs: [String]
    /// Glucides et heure envoyés à Loop.
    var sentCarbs: Double
    var sentDate: Date
    /// Dose notée à la main dans Loop (`logBolus` : stylo, ou sans pompe). Jamais un bolus de la pompe.
    var manualDoseSyncID: String?
    var sentDoseUnits: Double?
    var sentDoseDate: Date?
    /// Entrée de glucides retrouvée dans Loop, pas créée par Gluciprote : gardée pour Santé, jamais modifiée.
    var carbsReadOnly = false

    init(carbSyncIDs: [String], sentCarbs: Double, sentDate: Date, manualDoseSyncID: String? = nil,
         sentDoseUnits: Double? = nil, sentDoseDate: Date? = nil, carbsReadOnly: Bool = false) {
        self.carbSyncIDs = carbSyncIDs
        self.sentCarbs = sentCarbs
        self.sentDate = sentDate
        self.manualDoseSyncID = manualDoseSyncID
        self.sentDoseUnits = sentDoseUnits
        self.sentDoseDate = sentDoseDate
        self.carbsReadOnly = carbsReadOnly
    }

    private enum CodingKeys: String, CodingKey {
        case carbSyncIDs, sentCarbs, sentDate, manualDoseSyncID, sentDoseUnits, sentDoseDate, carbsReadOnly
        // Anciens noms de la dose (bolus au stylo seulement).
        case penDoseSyncID, sentPenUnits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        carbSyncIDs = try container.decode([String].self, forKey: .carbSyncIDs)
        sentCarbs = try container.decode(Double.self, forKey: .sentCarbs)
        sentDate = try container.decode(Date.self, forKey: .sentDate)
        manualDoseSyncID = try container.decodeIfPresent(String.self, forKey: .manualDoseSyncID)
            ?? container.decodeIfPresent(String.self, forKey: .penDoseSyncID)
        sentDoseUnits = try container.decodeIfPresent(Double.self, forKey: .sentDoseUnits)
            ?? container.decodeIfPresent(Double.self, forKey: .sentPenUnits)
        sentDoseDate = try container.decodeIfPresent(Date.self, forKey: .sentDoseDate) ?? (manualDoseSyncID == nil ? nil : sentDate)
        carbsReadOnly = try container.decodeIfPresent(Bool.self, forKey: .carbsReadOnly) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(carbSyncIDs, forKey: .carbSyncIDs)
        try container.encode(sentCarbs, forKey: .sentCarbs)
        try container.encode(sentDate, forKey: .sentDate)
        try container.encodeIfPresent(manualDoseSyncID, forKey: .manualDoseSyncID)
        try container.encodeIfPresent(sentDoseUnits, forKey: .sentDoseUnits)
        try container.encodeIfPresent(sentDoseDate, forKey: .sentDoseDate)
        try container.encode(carbsReadOnly, forKey: .carbsReadOnly)
    }
}

/// Correction à reporter dans Loop. Seule `deleteManualDose` retire de l'insuline de Loop.
enum LoopMealOp: Equatable {
    case replaceCarbs(syncID: String, carbs: Double, date: Date, mealID: UUID)
    case deleteCarbs(syncID: String, mealID: UUID)
    case replaceManualDose(syncID: String, units: Double, date: Date, mealID: UUID)
    /// Repas supprimé dont la personne a dit que le bolus n'a pas été injecté.
    case deleteManualDose(syncID: String, mealID: UUID)

    var mealID: UUID {
        switch self {
        case .replaceCarbs(_, _, _, let id), .deleteCarbs(_, let id), .replaceManualDose(_, _, _, let id),
             .deleteManualDose(_, let id): id
        }
    }
}

/// Repas corrigés ou supprimés dans Gluciprote après leur envoi à Loop : ses glucides actifs, et donc
/// ses doses, seraient faux. Un bolus de la pompe n'est jamais touché. Une dose notée à la main n'est
/// que remplacée, par une dose non nulle, sauf à la suppression d'un repas dont la personne a dit que
/// le bolus n'a pas été injecté (`notInjected`) : elle est alors retirée.
enum LoopMealSync {
    /// Loop garde 7 jours de glucides et de doses : au-delà, rien n'est touché.
    static let loopMemory: TimeInterval = 7 * 86_400
    static let carbsTolerance = 0.5
    static let dateTolerance: TimeInterval = 60
    static let unitsTolerance = 0.05
    /// Bolus maximal retenu quand Loop ne donne pas le sien.
    static let fallbackMaxDose = 25.0

    /// Plafond d'une dose corrigée : le bolus maximal de Loop (`LoopTherapy.maxBolus`), sinon 25 U.
    static func maxDose(loop: Double?) -> Double { loop ?? fallbackMaxDose }

    /// Dose corrigée au-dessus du plafond : elle n'est pas envoyée à Loop (`plan`). Texte de l'éditeur, nil sinon.
    static func doseOverMaxNotice(units: Double, maxDose: Double) -> String? {
        guard units > maxDose + 0.001 else { return nil }
        return "\(units.fr(2)) U dépassent le bolus maximal de Loop (\(maxDose.fr(2)) U) : cette dose n'est pas reportée dans Loop. Vérifie-la ; si elle a vraiment été injectée, note-la dans Loop."
    }

    /// Opérations à faire dans Loop. Un repas n'est supprimé de Loop que s'il a été supprimé dans
    /// Gluciprote (`deletedMeals`) : un repas seulement absent (fusion, fichier illisible) ne l'est jamais.
    /// Une dose corrigée au-dessus de `maxDose` n'est pas envoyée (faute de frappe probable).
    /// `notInjected` : repas supprimés dont le bolus n'a pas été injecté ; leur dose notée à la main est retirée.
    static func plan(meals: [Meal], links: [UUID: LoopMealLink], deletedMeals: Set<UUID>, notInjected: Set<UUID> = [],
                     now: Date, maxDose: Double = fallbackMaxDose) -> [LoopMealOp] {
        let oldest = now.addingTimeInterval(-loopMemory)
        let byID = Dictionary(meals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ops: [LoopMealOp] = []
        // Ordre stable d'un passage à l'autre.
        for (mealID, link) in links.sorted(by: { $0.value.sentDate < $1.value.sentDate }) where link.sentDate >= oldest {
            guard let meal = byID[mealID] else {
                // Les glucides partent ; l'insuline du repas reste dans Loop, sauf bolus pas injecté.
                if deletedMeals.contains(mealID), !link.carbsReadOnly {
                    ops += link.carbSyncIDs.map { .deleteCarbs(syncID: $0, mealID: mealID) }
                }
                if deletedMeals.contains(mealID), notInjected.contains(mealID), let dose = link.manualDoseSyncID {
                    ops.append(.deleteManualDose(syncID: dose, mealID: mealID))
                }
                continue
            }
            guard meal.date >= oldest else { continue }
            // Un repas lié à plusieurs entrées n'est pas recopié : on ne saurait pas laquelle garder.
            if !link.carbsReadOnly, link.carbSyncIDs.count == 1, let carbID = link.carbSyncIDs.first {
                if meal.carbs < carbsTolerance {
                    ops.append(.deleteCarbs(syncID: carbID, mealID: mealID))
                } else if abs(meal.carbs - link.sentCarbs) > carbsTolerance
                            || abs(meal.date.timeIntervalSince(link.sentDate)) > dateTolerance {
                    ops.append(.replaceCarbs(syncID: carbID, carbs: meal.carbs, date: meal.date, mealID: mealID))
                }
            }
            // Bolus passé à 0 : rien n'est retiré, seule une dose non nulle remplace l'ancienne.
            if let dose = link.manualDoseSyncID, let units = link.sentDoseUnits, let date = link.sentDoseDate, meal.bolus > 0,
               doseOverMaxNotice(units: meal.bolus, maxDose: maxDose) == nil,
               abs(meal.bolus - units) > unitsTolerance || abs(meal.date.timeIntervalSince(date)) > dateTolerance {
                ops.append(.replaceManualDose(syncID: dose, units: meal.bolus, date: meal.date, mealID: mealID))
            }
        }
        return ops
    }

    /// Ce qui suit un repas dans Loop (lien envoyé il y a moins de 7 jours), pour les textes.
    struct Follow: Equatable {
        /// Repas lié à Loop.
        var linked = false
        /// Ses glucides y sont corrigés et supprimés : une seule entrée, créée par Gluciprote (règle du plan).
        var carbs = false
        /// Sa dose notée à la main y est corrigée.
        var dose = false
    }

    static func follow(mealID: UUID, links: [UUID: LoopMealLink], now: Date) -> Follow {
        guard let link = links[mealID], link.sentDate >= now.addingTimeInterval(-loopMemory) else { return Follow() }
        return Follow(linked: true, carbs: !link.carbsReadOnly && link.carbSyncIDs.count == 1, dose: link.manualDoseSyncID != nil)
    }

    /// Glucides liés mais pas suivis (entrée retrouvée dans Loop, ou dose seule).
    static let carbsStayInLoop = "Les glucides de ce repas restent dans Loop : corrige-les ou supprime-les dans Loop."

    /// Pied de l'éditeur d'un repas lié ; nil sinon (textes habituels).
    static func editNotice(_ follow: Follow, mealCarbs: Double) -> String? {
        guard follow.linked else { return nil }
        var parts = ["Modifier ici ne refait aucun bolus."]
        if follow.carbs {
            parts.append(follow.dose
                         ? "Les glucides, l'heure et la dose notée à la main corrigés partent aussi dans Loop."
                         : "Les glucides et l'heure corrigés partent aussi dans Loop.")
        } else {
            if mealCarbs >= carbsTolerance { parts.append(carbsStayInLoop) }
            if follow.dose { parts.append("La dose notée à la main corrigée part aussi dans Loop.") }
        }
        parts.append("Aucune insuline n'y est retirée : un bolus de la pompe n'y change jamais, et un bolus mis à 0 y reste. Si une injection n'a pas eu lieu, supprime-la dans Loop, depuis le graphique Insuline active.")
        return parts.joined(separator: " ")
    }

    /// Met le lien à jour selon la réponse de Loop. Échec : rien ne change, l'opération sera retentée.
    /// Introuvable (lecture réussie) : l'identifiant est oublié, sans nouvel essai. Un lien vide est retiré.
    static func record(_ op: LoopMealOp, result: LoopEditResult, in links: inout [UUID: LoopMealLink]) {
        guard var link = links[op.mealID] else { return }
        switch (op, result) {
        case (_, .failed):
            return
        case (.replaceCarbs(let old, let carbs, let date, _), .done(let newSyncID)):
            link.carbSyncIDs = link.carbSyncIDs.map { $0 == old ? (newSyncID ?? old) : $0 }
            link.sentCarbs = carbs
            link.sentDate = date
        case (.replaceCarbs(let old, _, _, _), .notFound), (.deleteCarbs(let old, _), _):
            link.carbSyncIDs.removeAll { $0 == old }
        case (.replaceManualDose(_, let units, let date, _), .done(let newSyncID)):
            link.manualDoseSyncID = newSyncID ?? link.manualDoseSyncID
            link.sentDoseUnits = units
            link.sentDoseDate = date
        case (.replaceManualDose, .notFound), (.deleteManualDose, _):
            link.manualDoseSyncID = nil
            link.sentDoseUnits = nil
            link.sentDoseDate = nil
        }
        links[op.mealID] = link.carbSyncIDs.isEmpty && link.manualDoseSyncID == nil ? nil : link
    }

    /// Reporte les corrections dans Loop, une à une. Les liens sont relus avant chaque écriture :
    /// un repas a pu être lié pendant l'attente.
    @MainActor
    static func run(meals: [Meal], deletedMeals: Set<UUID>, notInjected: Set<UUID> = [], loop: LoopMealCorrecting,
                    now: Date = .now, maxDose: Double = fallbackMaxDose,
                    loadLinks: () -> [UUID: LoopMealLink] = { LoopMealLog.links.byMeal },
                    saveLinks: ([UUID: LoopMealLink]) -> Void = { LoopMealLog.links.byMeal = $0 }) async {
        for op in plan(meals: meals, links: loadLinks(), deletedMeals: deletedMeals, notInjected: notInjected,
                       now: now, maxDose: maxDose) {
            let result: LoopEditResult
            switch op {
            case .replaceCarbs(let syncID, let carbs, let date, _):
                result = await loop.replaceCarbs(syncID: syncID, carbs: carbs, date: date)
            case .deleteCarbs(let syncID, _):
                result = await loop.deleteCarbs(syncID: syncID)
            case .replaceManualDose(let syncID, let units, let date, _):
                result = await loop.replaceManualDose(syncID: syncID, units: units, date: date)
            case .deleteManualDose(let syncID, _):
                result = await loop.deleteManualDose(syncID: syncID)
            }
            guard result != .failed else { continue }
            var links = loadLinks()
            record(op, result: result, in: &links)
            saveLinks(links)
        }
    }
}
