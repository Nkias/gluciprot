import EventKit
import Foundation
import UIKit

/// Écrit l'événement de la montre dans le calendrier « Gluciprote montre », et seulement là : aucun autre
/// calendrier n'est jamais lu pour écrire, modifié ni vidé. Un seul événement, mis à jour sur place, sans alarme.
/// Identifiants gardés dans l'App Group : Loop et Gluciprote seule retrouvent le même calendrier.
@MainActor
final class WatchCalendarWriter {
    static let defaultTitle = "Gluciprote montre"
    static let localDescription = "Sur l'iPhone (local)"

    private static let calendarKey = "glucoprot.watchCalendar.calendarID"
    private static let eventKey = "glucoprot.watchCalendar.eventID"
    private static let writtenKey = "glucoprot.watchCalendar.written"

    let eventStore: EKEventStore
    private let defaults: UserDefaults
    private let calendarTitle: String

    init(eventStore: EKEventStore = EKEventStore(),
         defaults: UserDefaults = UserDefaults(suiteName: Store.appGroup) ?? .standard,
         calendarTitle: String = WatchCalendarWriter.defaultTitle) {
        self.eventStore = eventStore
        self.defaults = defaults
        self.calendarTitle = calendarTitle
    }

    /// Accès complet au calendrier (iOS 17 : l'accès « ajout seulement » ne permet ni de relire ni de supprimer).
    static var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static var isUndetermined: Bool { EKEventStore.authorizationStatus(for: .event) == .notDetermined }

    /// Demande l'accès complet (fenêtre d'iOS, premier plan seulement). Vrai si accordé.
    func requestAccess() async -> Bool {
        let granted = (try? await eventStore.requestFullAccessToEvents()) ?? false
        // La base est relue : les calendriers n'apparaissent qu'après l'autorisation.
        if granted { eventStore.reset() }
        return granted
    }

    /// Identifiant du calendrier « Gluciprote montre » s'il a déjà été créé.
    var calendarIdentifier: String? { defaults.string(forKey: Self.calendarKey) }

    /// Nom du compte qui porte le calendrier (« Sur mon iPhone », « iCloud »…), nil s'il n'existe pas.
    var sourceDescription: String? {
        guard Self.isAuthorized, let calendar = existingCalendar() else { return nil }
        return Self.describe(calendar.source)
    }

    /// Écrit le texte dans l'unique événement (créé au besoin), de `now` − 1 min à `now` + 20 min.
    /// Renvoie faux si rien n'a été écrit : même texte, événement encore en place et loin de sa fin.
    @discardableResult
    func write(_ text: WatchCalendarText, now: Date) throws -> Bool {
        guard Self.isAuthorized else { return false }
        let calendar = try ownCalendar()
        let existing = currentEvent(in: calendar)
        let previous = defaults.data(forKey: Self.writtenKey).flatMap { try? JSONDecoder().decode(WatchCalendarWritten.self, from: $0) }
        guard WatchCalendarFormat.needsWrite(previous: previous, next: text, eventExists: existing != nil, now: now) else {
            return false
        }
        let event = existing ?? EKEvent(eventStore: eventStore)
        let interval = WatchCalendarFormat.interval(now: now)
        event.calendar = calendar
        event.title = text.title
        event.location = text.location.isEmpty ? nil : text.location
        event.notes = nil
        event.isAllDay = false
        event.startDate = interval.start
        event.endDate = interval.end
        event.alarms = nil
        // Libre : l'événement n'occupe pas l'agenda (propositions de réunion, Concentration…).
        event.availability = .free
        try eventStore.save(event, span: .thisEvent, commit: false)
        try removeStrays(in: calendar, keeping: event, around: now)
        try eventStore.commit()
        defaults.set(event.eventIdentifier, forKey: Self.eventKey)
        defaults.set(try? JSONEncoder().encode(WatchCalendarWritten(text: text, end: interval.end)), forKey: Self.writtenKey)
        return true
    }

    /// Interrupteur coupé : le calendrier « Gluciprote montre » est supprimé, avec son événement.
    func removeAll() throws {
        defer {
            defaults.removeObject(forKey: Self.calendarKey)
            defaults.removeObject(forKey: Self.eventKey)
            defaults.removeObject(forKey: Self.writtenKey)
        }
        // Seulement le calendrier de l'identifiant gardé (`existingCalendar`), jamais un autre du même nom.
        guard Self.isAuthorized, let id = calendarIdentifier, let calendar = existingCalendar(),
              calendar.calendarIdentifier == id else { return }
        try eventStore.removeCalendar(calendar, commit: true)
    }

    // MARK: - Calendrier

    /// Notre calendrier : uniquement celui que cette app a créé, retrouvé par l'identifiant gardé. Jamais un
    /// calendrier trouvé par son nom : un calendrier partagé ou d'un autre compte appelé « Gluciprote montre »
    /// recevrait sinon la glycémie et l'insuline. Identifiant perdu ou introuvable : un nouveau est créé.
    private func existingCalendar() -> EKCalendar? {
        guard let id = calendarIdentifier, let calendar = eventStore.calendar(withIdentifier: id),
              calendar.calendarIdentifier == id else { return nil }
        return calendar
    }

    private func ownCalendar() throws -> EKCalendar {
        if let calendar = existingCalendar() { return calendar }
        guard let source = chooseSource() else { throw WatchCalendarError.noSource }
        let calendar = EKCalendar(for: .event, eventStore: eventStore)
        calendar.title = calendarTitle
        calendar.source = source
        // Rouge, comme l'icône du pouls.
        calendar.cgColor = UIColor.systemRed.cgColor
        try eventStore.saveCalendar(calendar, commit: true)
        defaults.set(calendar.calendarIdentifier, forKey: Self.calendarKey)
        return calendar
    }

    /// Sur l'iPhone (local), sinon le compte du calendrier par défaut s'il n'est ni abonné ni partagé
    /// (`WatchCalendarSource.pick`). Le calendrier créé est neuf : il n'est partagé avec personne.
    private func chooseSource() -> EKSource? {
        let defaultCalendar = eventStore.defaultCalendarForNewEvents
        // Calendrier par défaut abonné ou en lecture seule (partagé par quelqu'un d'autre) : son compte est écarté.
        let defaultSourceID = defaultCalendar.flatMap { calendar in
            calendar.isSubscribed || !calendar.allowsContentModifications ? nil : calendar.source.sourceIdentifier
        }
        let usable = eventStore.sources.filter { source in
            switch source.sourceType {
            case .local: true
            case .calDAV, .exchange, .mobileMe: source.sourceIdentifier == defaultSourceID
            default: false
            }
        }
        let candidates = usable.map { source in
            WatchCalendarSource.Candidate(id: source.sourceIdentifier, kind: Self.kind(of: source),
                                          isDefault: source.sourceIdentifier == defaultSourceID)
        }
        guard let picked = WatchCalendarSource.pick(candidates) else { return nil }
        return usable.first { $0.sourceIdentifier == picked.id }
    }

    private static func kind(of source: EKSource) -> WatchCalendarSource.Kind {
        switch source.sourceType {
        case .local: .local
        case .mobileMe: .iCloud
        case .calDAV where source.title.localizedCaseInsensitiveContains("icloud"): .iCloud
        default: .other
        }
    }

    private static func describe(_ source: EKSource) -> String {
        switch kind(of: source) {
        case .local: localDescription
        case .iCloud: "iCloud"
        case .other: source.title
        }
    }

    // MARK: - Événement

    /// L'événement déjà écrit, s'il est toujours dans notre calendrier.
    private func currentEvent(in calendar: EKCalendar) -> EKEvent? {
        guard let id = defaults.string(forKey: Self.eventKey), let event = eventStore.event(withIdentifier: id),
              event.calendar?.calendarIdentifier == calendar.calendarIdentifier else { return nil }
        return event
    }

    /// Tout autre événement de notre calendrier (anciens, doublons d'un autre passage) est retiré.
    private func removeStrays(in calendar: EKCalendar, keeping kept: EKEvent, around now: Date) throws {
        let predicate = eventStore.predicateForEvents(withStart: now.addingTimeInterval(-14 * 86_400),
                                                      end: now.addingTimeInterval(14 * 86_400), calendars: [calendar])
        for event in eventStore.events(matching: predicate) where event.eventIdentifier != kept.eventIdentifier {
            // Ceinture et bretelles : jamais un événement d'un autre calendrier.
            guard event.calendar?.calendarIdentifier == calendar.calendarIdentifier else { continue }
            try eventStore.remove(event, span: .thisEvent, commit: false)
        }
    }
}

enum WatchCalendarError: Error {
    /// Aucun compte de calendrier modifiable sur l'iPhone.
    case noSource
}

/// Met à jour l'événement de la montre à partir des données de l'app (nouvelle mesure, repas, réveil,
/// boucle de Loop). Un seul écrivain par iPhone : Gluciprote dans Loop si Loop tourne, sinon l'app seule
/// (même règle que les notifications, `NotificationRole`).
@MainActor
final class WatchCalendar {
    static let shared = WatchCalendar()

    let writer = WatchCalendarWriter()
    private let health = HealthKitClient.shared
    /// Un seul passage à la fois : deux passages parallèles pourraient créer deux événements.
    private var running = false
    private var rerun: (store: Store, loop: GlucoprotLoopBridge?)?

    private init() {}

    /// Cette app écrit-elle dans le calendrier ? Sur l'iPhone de Loop, c'est Gluciprote dans Loop.
    static var isWriterHere: Bool { NotificationRole.current == .schedules }

    /// Recalcule et écrit l'événement si son texte a changé. Interrupteur coupé : calendrier supprimé.
    func refresh(store: Store, loop: GlucoprotLoopBridge?) async {
        guard !running else {
            rerun = (store, loop)
            return
        }
        running = true
        defer { running = false }
        var next: (store: Store, loop: GlucoprotLoopBridge?)? = (store, loop)
        while let pass = next {
            rerun = nil
            await apply(store: pass.store, loop: pass.loop)
            next = rerun
        }
    }

    /// Interrupteur activé : accès demandé, puis premier événement. Faux si l'accès est refusé.
    func enable(store: Store, loop: GlucoprotLoopBridge?) async -> Bool {
        if !WatchCalendarWriter.isAuthorized {
            guard await writer.requestAccess() else { return false }
        }
        await refresh(store: store, loop: loop)
        return true
    }

    /// Interrupteur coupé : événement et calendrier supprimés.
    func disable() {
        try? writer.removeAll()
    }

    private func apply(store: Store, loop: GlucoprotLoopBridge?) async {
        guard Self.isWriterHere else { return }
        guard store.settings.watchCalendarEnabled else {
            // Coupé ici ou dans l'autre app : le calendrier est retiré s'il existe encore.
            if writer.calendarIdentifier != nil { disable() }
            return
        }
        // Activé dans l'autre app (réglage partagé) : l'accès est demandé ici à la première ouverture.
        if WatchCalendarWriter.isUndetermined && UIApplication.shared.applicationState == .active {
            _ = await writer.requestAccess()
        }
        guard WatchCalendarWriter.isAuthorized else { return }
        let text = await currentText(store: store, loop: loop)
        _ = try? writer.write(text, now: .now)
    }

    /// Texte de l'événement maintenant (aussi l'aperçu des réglages).
    func currentText(store: Store, loop: GlucoprotLoopBridge?, now: Date = .now) async -> WatchCalendarText {
        let settings = store.settings
        let heartRate = await health.latestHeartRate()
        let nextMeal = MealSchedule.nextMeal(settings: settings, meals: store.meals, now: now)
        guard settings.tracksGlucose else {
            // Même calcul que l'îlot des calories (Santé, sinon estimation au prorata).
            let calories = await IslandController.shared.caloriesState(store: store, now: now, remember: false)
            return WatchCalendarFormat.calories(burnedKcal: calories.burnedKcal, eatenKcal: calories.eatenKcal,
                                                heartRate: heartRate, nextMeal: nextMeal, now: now)
        }
        // Glycémie, flèche et unité comme dans l'îlot (mesures du capteur, de Loop dans Loop).
        let state = IslandContent.make(form: .normal, readings: store.glucoseReadings, settings: settings, meals: store.insulinMeals,
                                       heartRate: nil, activeKcal: nil, insulinOnBoard: nil, now: now)
        let glucose = state.measuredAt.map { WatchCalendarFormat.Glucose(text: state.glucoseText, arrow: state.arrow, measuredAt: $0) }
        let insulin: Double?
        if let loop {
            insulin = await loop.insulinOnBoard()
        } else {
            insulin = BolusCalculator.activeInsulin(loop: nil, pumpConfigured: false, meals: store.insulinMeals,
                                                    deletedMeals: LoopMealLog.deletedMealsByID, at: now,
                                                    settings: settings)
        }
        return WatchCalendarFormat.diabetes(glucose: glucose, insulinOnBoard: insulin, heartRate: heartRate,
                                            nextMeal: nextMeal, now: now)
    }
}
