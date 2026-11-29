import Foundation
import UserNotifications

/// Enregistrement d'un repas validé, commun à l'écran Repas et au bouton « J'ai injecté » de l'alerte
/// avant le repas : liens avec Loop, journal des prévisions, contrôle après le repas, brouillon effacé.
extension Store {
    /// `loopCarbEntry` : l'entrée de glucides créée dans Loop pour ce repas ; `manualDose` : la dose notée dans Loop
    /// (`logBolus`). `delay` : minutes entre le bolus et le repas, pour le contrôle après le repas.
    @MainActor
    func commitMeal(_ meal: Meal, inLoop: Bool, loopCarbEntry: UUID?, manualDose: String?,
                    forecastContext: ForecastJournal.MealContext, delay: Double, monitor: AlertMonitor,
                    quantities: [(foodID: UUID, quantity: Double, mode: QuantityMode)], draftID: UUID?) {
        // Dans Loop, glucides et bolus viennent d'y être enregistrés : le repas ne doit pas être repris.
        // Dose refusée : pas marqué, `importMeals` la renvoie (sans renvoyer les glucides déjà là).
        if inLoop && settings.tracksGlucose && LoopMealLog.isLogged(bolus: meal.bolus, manualDose: manualDose) {
            LoopMealLog.insert(meal.id)
        }
        // Une correction du repas dans Journée part ensuite dans Loop (`LoopMealSync`).
        if loopCarbEntry != nil || manualDose != nil {
            LoopMealLog.link(meal: meal.id, LoopMealLink(
                carbSyncIDs: loopCarbEntry.map { [$0.uuidString] } ?? [], sentCarbs: meal.carbs, sentDate: meal.date,
                manualDoseSyncID: manualDose, sentDoseUnits: manualDose == nil ? nil : meal.bolus,
                sentDoseDate: manualDose == nil ? nil : meal.date))
        }
        meals.append(meal)
        // Journal des prévisions : la courbe sur 3 h et le bolus (ou le resucrage) de ce repas.
        recordForecasts(for: meal, context: forecastContext)
        if settings.tracksGlucose && settings.forecastAlerts && meal.carbs >= 5 {
            let minutes = BolusTiming.checkMinutes(carbs: meal.carbs, bolus: meal.bolus, delay: delay, settings: settings, at: meal.date)
            monitor.watch(meal, checkAt: Date.now.addingTimeInterval(minutes * 60))
        }
        rememberQuantities(quantities)
        // L'alerte « c'est l'heure du bolus » de ce repas n'a plus lieu d'être (bouton « J'ai injecté » compris).
        let key = PreBolusLog.key(for: meal.resolvedMoment, on: meal.date)
        let alerts = ["gluciprote.prebolus.\(key)", "gluciprote.prebolus.fallback.\(key)"]
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: alerts)
        // Filet de sécurité de ce repas (programmé dans Loop ; sans effet dans Gluciprote seule).
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: alerts)
        // Repas préparé enregistré pour de bon : son brouillon disparaît de l'onglet Préparer.
        if let draftID { deleteDraft(draftID) }
    }
}
