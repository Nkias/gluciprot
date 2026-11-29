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

    /// Unités de ces bolus, ajoutées à l'insuline du jour.
    static func totalUnits(_ boluses: [InsulinDelivery]) -> Double {
        boluses.reduce(0) { $0 + $1.units }
    }
}
