import Foundation

/// Bolus faits dans Loop sans repas de Gluciprote (bolus de correction lancé depuis l'écran Loop, par exemple) :
/// Journée les affiche à leur heure et les ajoute à l'insuline du jour. Un bolus déjà rattaché à un repas reste dans
/// ce repas, jamais compté deux fois, même si l'heure ou le bolus du repas ont été corrigés après coup.
enum CorrectionBoluses {
    /// Écart d'heure accepté entre un repas et son bolus (bolus fait un peu avant ou après l'heure du repas).
    static let tolerance: TimeInterval = 20 * 60
    /// Écart de dose accepté (arrondi de la pompe).
    static let unitTolerance = 0.05

    /// Bolus qu'aucun repas avec bolus n'absorbe, triés par heure. Les bolus automatiques de Loop n'en sont jamais.
    /// Chaque repas absorbe au plus un bolus : d'abord la dose notée pour lui dans Loop (`links`, par son
    /// syncIdentifier), sinon le plus proche dans le temps et de même dose, l'heure et la dose comparées à celles du
    /// repas comme à celles envoyées à Loop (le repas a pu être corrigé depuis).
    static func unmatched(deliveries: [InsulinDelivery], meals: [Meal], links: [UUID: LoopMealLink] = [:]) -> [InsulinDelivery] {
        var remaining = deliveries.filter { $0.kind == .bolus && $0.units > 0 && !$0.automatic }
        var pending: [Meal] = []
        for meal in meals.filter({ $0.bolus > 0 }).sorted(by: { $0.date < $1.date }) {
            if let syncID = links[meal.id]?.manualDoseSyncID,
               let index = remaining.firstIndex(where: { $0.syncIdentifier == syncID }) {
                remaining.remove(at: index)
            } else {
                pending.append(meal)
            }
        }
        for meal in pending {
            let link = links[meal.id]
            let dates = [meal.date, link?.sentDate, link?.sentDoseDate].compactMap { $0 }
            let doses = [meal.bolus, link?.sentDoseUnits].compactMap { $0 }
            func gap(_ dose: InsulinDelivery) -> TimeInterval {
                dates.map { abs(dose.start.timeIntervalSince($0)) }.min() ?? .infinity
            }
            let candidates = remaining.indices.filter { index in
                let dose = remaining[index]
                return gap(dose) <= tolerance && doses.contains { abs(dose.units - $0) <= unitTolerance + 1e-9 }
            }
            if let closest = candidates.min(by: { gap(remaining[$0]) < gap(remaining[$1]) }) {
                remaining.remove(at: closest)
            }
        }
        return remaining.sorted { $0.start < $1.start }
    }

    /// Bolus fait à part, rattaché à un repas enregistré à 0 U (01/12/2026) : de 5 min avant à 35 min après le repas.
    static let attachBefore: TimeInterval = 5 * 60
    static let attachAfter: TimeInterval = 35 * 60

    /// Bolus non automatiques, faits à part, rattachés aux repas enregistrés à 0 U : chaque bolus va au repas à 0 U
    /// le plus proche avant lui. Rien n'est écrit dans le repas (la synchro avec Loop n'en renote donc aucune dose) :
    /// le rattachement sert à l'affichage, au bilan et aux analyses.
    static func attached(deliveries: [InsulinDelivery], meals: [Meal], links: [UUID: LoopMealLink] = [:]) -> [UUID: [InsulinDelivery]] {
        let free = unmatched(deliveries: deliveries, meals: meals, links: links)
        let zeroMeals = meals.filter { $0.bolus <= 0 && !$0.items.isEmpty }.sorted { $0.date < $1.date }
        var result: [UUID: [InsulinDelivery]] = [:]
        for dose in free {
            let candidates = zeroMeals.filter {
                dose.start >= $0.date.addingTimeInterval(-attachBefore) && dose.start <= $0.date.addingTimeInterval(attachAfter)
            }
            // Le repas le plus récent avant le bolus, sinon celui juste après.
            guard let meal = candidates.last(where: { $0.date <= dose.start }) ?? candidates.first else { continue }
            result[meal.id, default: []].append(dose)
        }
        return result
    }

    /// Pré-bolus fait à part dans Loop (04/12/2026, 15,5 U déclarées 29 min avant le dîner, ignorées par la prévision) :
    /// rattaché au repas s'il est fait jusqu'à 45 min avant, ou jusqu'à 35 min après.
    static let preBolusWindow: TimeInterval = 45 * 60

    /// Doses de Loop à compter dans les calculs de Gluciprote, selon le mode (règle de Caroline, 04/12/2026) :
    /// - pompe pilotée par Loop : TOUT ce qui a été délivré (bolus faits à part, doses automatiques, écart de basale) ;
    /// - mode PDM (pompe simulée) : seulement les bolus faits à part ou déclarés par l'utilisateur, seule insuline
    ///   réellement reçue (les doses automatiques et les basales de la pompe simulée ne sont jamais arrivées).
    static func countedLoopDoses(_ deliveries: [InsulinDelivery], pilotsRealPump: Bool) -> [InsulinDelivery] {
        deliveries.filter { dose in
            switch dose.kind {
            case .bolus: return dose.units > 0 && (pilotsRealPump || !dose.automatic)
            case .basal: return pilotsRealPump && (dose.netUnits ?? 0) != 0
            }
        }
    }

    /// Écart de basale (délivré − programmé, négatif pendant une baisse ou une coupure) en doses de 30 min au plus,
    /// datées au milieu de chaque tranche.
    static func netBasalDoses(_ dose: InsulinDelivery) -> [(date: Date, units: Double)] {
        guard dose.kind == .basal, let net = dose.netUnits, net != 0 else { return [] }
        let length = max(dose.end.timeIntervalSince(dose.start), 0)
        let count = max(1, Int((length / (30 * 60)).rounded(.up)))
        let slice = length / Double(count)
        return (0..<count).map { (dose.start.addingTimeInterval(slice * (Double($0) + 0.5)), net / Double(count)) }
    }

    /// Repas tels que la prévision et les alertes doivent les voir (04/12/2026) : chaque bolus de Loop (fait à part,
    /// déclaré, ou automatique quand Loop pilote la pompe) s'ajoute au repas le plus proche, de 45 min avant à 35 min
    /// après ; sinon il devient une dose seule à son heure (repas sans aliment). L'écart de basale devient des doses
    /// seules, négatives pendant une baisse. Une dose déjà notée dans un repas n'est jamais comptée deux fois
    /// (`unmatched`). Passer `countedLoopDoses(…)` : le choix du mode est fait là. Rien n'est écrit dans le Store.
    static func mealsWithLoopBoluses(meals: [Meal], deliveries: [InsulinDelivery],
                                     links: [UUID: LoopMealLink] = [:]) -> [Meal] {
        let free = unmatched(deliveries: deliveries, meals: meals, links: links)
        let automatic = deliveries.filter { $0.kind == .bolus && $0.automatic && $0.units > 0 }
        let basal = deliveries.flatMap(netBasalDoses)
        guard !free.isEmpty || !automatic.isEmpty || !basal.isEmpty else { return meals }
        var result = meals
        for item in basal {
            result.append(Meal(date: item.date, items: [], glucose: nil, bolus: item.units))
        }
        for dose in (free + automatic).sorted(by: { $0.start < $1.start }) {
            let candidates = result.indices.filter { index in
                let meal = result[index]
                return !meal.items.isEmpty
                    && dose.start >= meal.date.addingTimeInterval(-preBolusWindow)
                    && dose.start <= meal.date.addingTimeInterval(attachAfter)
            }
            if let index = candidates.min(by: {
                abs(result[$0].date.timeIntervalSince(dose.start)) < abs(result[$1].date.timeIntervalSince(dose.start))
            }) {
                result[index].bolus += dose.units
            } else {
                result.append(Meal(date: dose.start, items: [], glucose: nil, bolus: dose.units))
            }
        }
        return result.sorted { $0.date < $1.date }
    }

    /// Unités de ces bolus, ajoutées à l'insuline du jour.
    static func totalUnits(_ boluses: [InsulinDelivery]) -> Double {
        boluses.reduce(0) { $0 + $1.units }
    }
}
