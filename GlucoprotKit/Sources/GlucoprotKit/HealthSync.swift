import Foundation
import HealthKit
import Observation
import UIKit

/// Seul endroit de l'app qui parle à HealthKit.
final class HealthKitClient {
    /// Accès en écriture, le seul que HealthKit dévoile (la lecture refusée ressemble à une base vide).
    enum Access: Equatable { case unavailable, notDetermined, denied, partial, authorized }

    /// Un seul client (donc un seul HKHealthStore) pour l'écriture et la lecture de l'activité.
    static let shared = HealthKitClient()

    let store = HKHealthStore()

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private static let carbs = HKQuantityType(.dietaryCarbohydrates)
    private static let insulin = HKQuantityType(.insulinDelivery)
    private static let glucose = HKQuantityType(.bloodGlucose)
    private static let mgdl = HKUnit(from: "mg/dL")
    private static let bodyMass = HKQuantityType(.bodyMass)

    /// Types écrits par Gluciprote.
    static let shareTypes: Set<HKSampleType> = [
        carbs, HKQuantityType(.dietaryProtein), HKQuantityType(.dietaryFatTotal),
        HKQuantityType(.dietaryEnergyConsumed), insulin, glucose, bodyMass,
    ]
    /// Lus pour ne rien écrire en double : premier passage, glycémies d'une autre app.
    static let checkTypes: Set<HKObjectType> = [carbs, insulin, glucose]
    /// Activité, pour « Lire l'activité ».
    static let activityTypes: Set<HKObjectType> = [
        HKObjectType.workoutType(), HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.basalEnergyBurned),
    ]
    /// Mesures de la montre, lues (jamais écrites) avec l'activité ; un type refusé revient vide.
    static let vitalTypes: Set<HKObjectType> = [
        HKQuantityType(.heartRate), HKQuantityType(.restingHeartRate), HKQuantityType(.heartRateVariabilitySDNN),
        HKQuantityType(.oxygenSaturation), HKQuantityType(.respiratoryRate),
        HKQuantityType(.appleSleepingWristTemperature), HKQuantityType(.vo2Max),
        HKQuantityType(.bloodPressureSystolic), HKQuantityType(.bloodPressureDiastolic),
        HKCategoryType(.sleepAnalysis), HKCategoryType(.highHeartRateEvent), HKCategoryType(.lowHeartRateEvent),
        HKCategoryType(.irregularHeartRhythmEvent),
    ]
    /// Pouls, lu seulement pour l'îlot dynamique.
    static let heartRate = HKQuantityType(.heartRate)

    /// Le poids, demandé depuis la 3.15, n'y compte pas : tant qu'il n'est pas autorisé, les autres écritures
    /// continuent (`canWriteWeight`).
    var writeAccess: Access {
        guard Self.isAvailable else { return .unavailable }
        let statuses = Self.shareTypes.subtracting([Self.bodyMass]).map { store.authorizationStatus(for: $0) }
        if statuses.contains(.notDetermined) { return .notDetermined }
        if statuses.allSatisfy({ $0 == .sharingDenied }) { return .denied }
        if statuses.contains(.sharingDenied) { return .partial }
        return .authorized
    }

    /// Écriture du poids autorisée.
    var canWriteWeight: Bool {
        Self.isAvailable && store.authorizationStatus(for: Self.bodyMass) == .sharingAuthorized
    }

    /// Écriture du poids pas encore demandée (app mise à jour depuis une version d'avant la 3.15).
    var weightAccessNotDetermined: Bool {
        Self.isAvailable && store.authorizationStatus(for: Self.bodyMass) == .notDetermined
    }

    /// Somme d'une quantité cumulative par jour sur une période, indexée par début de journée.
    func dailySums(_ id: HKQuantityTypeIdentifier, unit: HKUnit, in interval: DateInterval) async throws -> [Date: Double] {
        let calendar = Calendar.current
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate), options: .cumulativeSum,
            anchorDate: calendar.startOfDay(for: interval.start), intervalComponents: DateComponents(day: 1))
        var result: [Date: Double] = [:]
        try await descriptor.result(for: store).enumerateStatistics(from: interval.start, to: interval.end) { statistics, _ in
            if let value = statistics.sumQuantity()?.doubleValue(for: unit) {
                result[calendar.startOfDay(for: statistics.startDate)] = value
            }
        }
        return result
    }

    /// Somme d'une quantité cumulative sur une période (échantillons entièrement dans la période).
    func sum(_ id: HKQuantityTypeIdentifier, unit: HKUnit, in interval: DateInterval) async throws -> Double {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
        let descriptor = HKStatisticsQueryDescriptor(predicate: .quantitySample(type: HKQuantityType(id), predicate: predicate),
                                                     options: .cumulativeSum)
        return try await descriptor.result(for: store)?.sumQuantity()?.doubleValue(for: unit) ?? 0
    }

    /// Dernier pouls enregistré dans Santé (montre), nil si refusé ou absent.
    func latestHeartRate() async -> (bpm: Double, at: Date)? {
        guard Self.isAvailable else { return nil }
        let descriptor = HKSampleQueryDescriptor(predicates: [.quantitySample(type: Self.heartRate)],
                                                 sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        return (bpm: sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())), at: sample.endDate)
    }

    /// Séances qui chevauchent la période.
    func workouts(in interval: DateInterval) async throws -> [HKWorkout] {
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end)
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [SortDescriptor(\.startDate)])
        return try await descriptor.result(for: store)
    }

    func requestAuthorization(share: Set<HKSampleType>, read: Set<HKObjectType>) async throws {
        try await store.requestAuthorization(toShare: share, read: read)
    }

    /// Vrai si Santé n'a jamais posé la question pour l'un de ces types, dans cette app.
    func shouldRequest(share: Set<HKSampleType>, read: Set<HKObjectType>) async -> Bool {
        (try? await store.statusForAuthorizationRequest(toShare: share, read: read)) == .shouldRequest
    }

    /// `save` et `replace` passent tous deux par ici : HealthKit remplace l'échantillon de même
    /// `HKMetadataKeySyncIdentifier` dont la `HKMetadataKeySyncVersion` est plus petite.
    func save(_ writes: [(record: HealthRecord, version: Int)]) async throws {
        try await store.save(writes.map { Self.sample($0.record, version: $0.version) })
    }

    /// Supprime nos échantillons portant ce `syncID` (ceux des autres apps ne sont jamais touchés).
    func delete(syncID: String, kind: HealthKind) async throws {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [syncID]),
            HKQuery.predicateForObjects(from: HKSource.default()),
        ])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            store.deleteObjects(of: Self.type(kind), predicate: predicate) { _, _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    /// Glucides, insuline et glycémies déjà dans Santé, toutes sources, entre `start` et `end` (±3 min).
    func existingSamples(start: Date, end: Date) async throws -> [HealthExistingSample] {
        let predicate = HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-180), end: end.addingTimeInterval(180))
        var result: [HealthExistingSample] = []
        for (type, unit) in [(Self.carbs, HKUnit.gram()), (Self.insulin, HKUnit.internationalUnit()), (Self.glucose, Self.mgdl)] {
            for sample in try await samples(type, predicate) {
                let kind: HealthKind
                switch type {
                case Self.carbs: kind = .carbs
                case Self.glucose: kind = .glucose
                default:
                    let reason = (sample.metadata?[HKMetadataKeyInsulinDeliveryReason] as? NSNumber)?.intValue
                    kind = reason == HKInsulinDeliveryReason.basal.rawValue ? .basal : .bolus
                }
                result.append(HealthExistingSample(kind: kind, date: sample.startDate, value: sample.quantity.doubleValue(for: unit)))
            }
        }
        return result
    }

    /// Gluciprote seule et Loop (qui embarque Gluciprote) : leurs glycémies ne sont jamais étrangères.
    /// L'identifiant de Loop suit l'équipe Apple (App Group `group.com.<équipe>.loopkit.LoopGroup` → `com.<équipe>.loopkit.Loop`).
    private static let ownBundles: Set<String> = ["fr.webup.glucoprot",
        AppGroup.identifier.replacingOccurrences(of: "group.", with: "").replacingOccurrences(of: ".LoopGroup", with: ".Loop")]

    /// Vrai si une autre app a écrit une glycémie depuis `since`.
    func hasForeignGlucose(since: Date) async throws -> Bool {
        let own = Self.ownBundles.union([HKSource.default().bundleIdentifier])
        return try await samples(Self.glucose, HKQuery.predicateForSamples(withStart: since, end: nil))
            .contains { !own.contains($0.sourceRevision.source.bundleIdentifier) }
    }

    private func samples(_ type: HKQuantityType, _ predicate: NSPredicate) async throws -> [HKQuantitySample] {
        let descriptor = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: predicate)], sortDescriptors: [])
        return try await descriptor.result(for: store)
    }

    private static func type(_ kind: HealthKind) -> HKQuantityType {
        switch kind {
        case .carbs: carbs
        case .protein: HKQuantityType(.dietaryProtein)
        case .fat: HKQuantityType(.dietaryFatTotal)
        case .energy: HKQuantityType(.dietaryEnergyConsumed)
        case .bolus, .basal: insulin
        case .glucose: glucose
        case .weight: bodyMass
        }
    }

    private static func unit(_ kind: HealthKind) -> HKUnit {
        switch kind {
        case .carbs, .protein, .fat: .gram()
        case .energy: .kilocalorie()
        case .bolus, .basal: .internationalUnit()
        case .glucose: mgdl
        case .weight: .gramUnit(with: .kilo)
        }
    }

    private static func sample(_ record: HealthRecord, version: Int) -> HKQuantitySample {
        var metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: record.syncID,
            // La version monotone du registre, jamais l'empreinte : HealthKit ne remplace que si elle augmente.
            HKMetadataKeySyncVersion: NSNumber(value: version),
        ]
        switch record.kind {
        case .bolus: metadata[HKMetadataKeyInsulinDeliveryReason] = NSNumber(value: HKInsulinDeliveryReason.bolus.rawValue)
        case .basal: metadata[HKMetadataKeyInsulinDeliveryReason] = NSNumber(value: HKInsulinDeliveryReason.basal.rawValue)
        default: break
        }
        return HKQuantitySample(type: type(record.kind), quantity: HKQuantity(unit: unit(record.kind), doubleValue: record.value),
                                start: record.start, end: record.end, metadata: metadata)
    }
}

/// Écriture dans Santé : à chaque enregistrement, et en rattrapage au lancement.
@MainActor
@Observable
final class HealthSync {
    private(set) var role: HealthRole = .writer
    private(set) var access: HealthKitClient.Access = .notDetermined
    var authorized: Bool { access == .authorized }
    private(set) var lastRun: Date?
    private(set) var error: String?
    /// Une autre app écrit des glycémies : les nôtres ne partent plus (pas de doublon).
    private(set) var foreignGlucoseDetected = false
    /// Modifications qui reviennent à l'autre source (Gluciprote seule ou dans Loop).
    private(set) var deferredCount = 0
    /// Garde-fou : le dernier passage voulait supprimer trop d'échantillons, rien n'a été supprimé.
    private(set) var deletionsSuspended = false
    /// Incrémenté à chaque fin de demande d'accès : Journée relit alors l'activité.
    private(set) var accessRequests = 0
    /// Écriture du poids pas encore demandée : Configuration propose d'autoriser l'accès.
    private(set) var weightAccessNotDetermined = false

    /// « Écrire dans Santé » (Configuration › Santé).
    var writeEnabled: Bool {
        get { store.settings.writeEnabled }
        set { store.settings.writeEnabled = newValue }
    }
    /// « Lire l'activité » (utilisé par Analyse).
    var readEnabled: Bool {
        get { store.settings.readEnabled }
        set { store.settings.readEnabled = newValue }
    }

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let client = HealthKitClient.shared
    @ObservationIgnored private var running = false
    @ObservationIgnored private var rerunRequested = false

    /// Loop ne garde qu'environ un jour de doses : on ne lit la pompe que sur 24 h.
    static let pumpWindow: TimeInterval = 24 * 3600
    /// Loop garde 7 jours de glucides : on les lit sur 6 jours, ceux d'avant ne sont jamais supprimés.
    static let loopCarbWindow: TimeInterval = 6 * 86_400
    nonisolated private static let heartbeatKey = "glucoprot.health.inLoopHeartbeat"
    nonisolated private static let suiteName = AppGroup.identifier

    init(store: Store) {
        self.store = store
        lastRun = HealthLedger.load()?.lastWritten
        access = client.writeAccess
    }

    /// Relit le rôle et l'accès, pour Configuration › Santé.
    func refreshStatus(loop: GlucoprotLoopBridge?) {
        role = HealthRole.resolve(current: Self.source(loop), inLoopHeartbeat: Self.inLoopHeartbeat, now: .now)
        access = client.writeAccess
        weightAccessNotDetermined = client.weightAccessNotDetermined
    }

    /// Demande l'accès pour ce qui est activé : écriture (et la lecture qui évite les doublons), activité.
    func requestAuthorization() async {
        guard HealthKitClient.isAvailable else {
            access = .unavailable
            return
        }
        let (share, read) = requestedTypes
        guard !share.isEmpty || !read.isEmpty else { return }
        defer { accessRequests += 1 }
        do {
            try await client.requestAuthorization(share: share, read: read)
        } catch {
            self.error = Self.message(error)
        }
        access = client.writeAccess
        weightAccessNotDetermined = client.weightAccessNotDetermined
    }

    /// Types demandés à Santé selon les interrupteurs : écriture (et la lecture qui évite les doublons), activité
    /// et mesures de la montre.
    private var requestedTypes: (share: Set<HKSampleType>, read: Set<HKObjectType>) {
        Self.requestedTypes(settings: store.settings)
    }

    nonisolated static func requestedTypes(settings: Settings) -> (share: Set<HKSampleType>, read: Set<HKObjectType>) {
        var share: Set<HKSampleType> = []
        var read: Set<HKObjectType> = []
        if settings.writeEnabled {
            share = HealthKitClient.shareTypes
            read = HealthKitClient.checkTypes
        }
        if settings.readEnabled {
            read.formUnion(HealthKitClient.activityTypes)
            read.formUnion(HealthKitClient.vitalTypes)
        }
        // Pouls, calories actives et au repos demandés seulement à qui active l'îlot dynamique : « Mes îlots »
        // propose le pouls et les calories brûlées avec ou sans suivi du diabète.
        // Même chose pour la montre ancienne (pouls, calories sans suivi du diabète).
        if settings.islandEnabled || settings.watchCalendarEnabled {
            read.insert(HealthKitClient.heartRate)
            read.insert(HKQuantityType(.activeEnergyBurned))
            read.insert(HKQuantityType(.basalEnergyBurned))
        }
        return (share, read)
    }

    /// Les réglages sont partagés entre l'app seule et Loop : un interrupteur activé dans l'une n'a
    /// jamais demandé l'accès pour l'autre, qui ne lirait alors rien (l'activité restait « estimée »).
    /// Au premier plan, on pose donc la question de Santé si elle ne l'a jamais été dans cette app.
    func requestAuthorizationIfNeeded() async {
        guard HealthKitClient.isAvailable, UIApplication.shared.applicationState == .active else { return }
        let (share, read) = requestedTypes
        guard !share.isEmpty || !read.isEmpty, await client.shouldRequest(share: share, read: read) else { return }
        await requestAuthorization()
    }

    /// Amène Santé à l'état des données. Un seul passage à la fois : un appel pendant un passage
    /// en relance un autre à la fin (jamais deux écritures du même échantillon en parallèle).
    func run(store: Store, loop: GlucoprotLoopBridge?) async {
        guard !running else {
            rerunRequested = true
            return
        }
        running = true
        defer { running = false }
        await requestAuthorizationIfNeeded()
        repeat {
            rerunRequested = false
            await sync(store: store, loop: loop)
        } while rerunRequested
    }

    private func sync(store: Store, loop: GlucoprotLoopBridge?) async {
        let now = Date.now
        let source = Self.source(loop)
        refreshStatus(loop: loop)
        guard store.settings.writeEnabled, role == .writer, access != .unavailable, access != .notDetermined else {
            // Rien n'est tenté : une erreur d'un passage précédent n'a plus de sens.
            error = nil
            deletionsSuspended = false
            return
        }
        // Tout refusé : rien ne part, et le registre n'est pas créé (le premier passage, qui saute ce qui est
        // déjà dans Santé, attend l'autorisation).
        guard access != .denied else {
            error = "Accès refusé par Santé"
            lastRun = now
            return
        }

        // Sans pompe, la basale du profil n'est jamais écrite : seules les doses lues dans Loop partent.
        let pumpWindowStart = now.addingTimeInterval(-Self.pumpWindow)
        var pumpDeliveries: [InsulinDelivery] = []
        let pumpConfigured = loop?.isPumpConfigured == true
        if let loop, pumpConfigured {
            // Un segment de basale en cours n'est écrit qu'une fois terminé.
            pumpDeliveries = await loop.insulinDeliveries(start: pumpWindowStart, end: now).filter { $0.end <= now }
        }
        let pumpRead = Self.pumpWasRead(configured: pumpConfigured, deliveries: pumpDeliveries)
        // Glucides saisis dans Loop (les repas de Gluciprote sont écartés par `HealthRecords.make`).
        var loopCarbs: [LoopCarbEntry] = []
        var loopCarbWindowStart: Date?
        if let loop {
            let start = now.addingTimeInterval(-Self.loopCarbWindow)
            let entries = await loop.loopCarbEntries(since: start)
            // Glucides à venir : écrits à leur heure, comme les repas repris dans Loop.
            loopCarbs = entries.filter { $0.date <= now }
            // Loop renvoie [] sur une erreur de lecture (les repas de Gluciprote y sont aussi) : rien lu, rien supprimé.
            loopCarbWindowStart = entries.isEmpty ? nil : start
        }
        // Copies des données : le registre et les calculs tournent hors du fil principal (celui de Loop aussi).
        let meals = store.meals, penBasals = store.penBasals, readings = store.glucoseReadings, weights = store.weights
        let linkedLoopCarbs = LoopMealLog.links.carbEntries
        let dropWeight = !client.canWriteWeight
        do {
            let prepared = await Task.detached(priority: .utility) {
                Self.prepare(saved: HealthLedger.load(), source: source, now: now, meals: meals, penBasals: penBasals,
                             readings: readings, pumpDeliveries: pumpDeliveries, pumpConfigured: pumpConfigured,
                             loopCarbs: loopCarbs, linkedLoopCarbs: linkedLoopCarbs, weights: weights)
            }.value
            var ledger = prepared.ledger
            let since = prepared.since, records = prepared.records
            // Entrées oubliées ou adoptées : enregistré tout de suite, même si rien n'est écrit ensuite.
            if prepared.changed { await Self.persist(ledger) }
            var existing: [HealthExistingSample] = []
            if prepared.isFirstPass {
                // Premier passage : tout l'historique, sauf ce qui est déjà dans Santé (Loop a pu l'y écrire).
                if let start = records.map(\.start).min(), let end = records.map(\.end).max() {
                    existing = try await client.existingSamples(start: start, end: end)
                }
                let found = existing
                ledger = await Task.detached(priority: .utility) {
                    var marked = ledger
                    marked.markExisting(records, existing: found, source: source)
                    return marked
                }.value
                await Self.persist(ledger)
            }
            foreignGlucoseDetected = try await client.hasForeignGlucose(since: now.addingTimeInterval(-24 * 3600))
            let planned = ledger, found = existing, dropGlucose = foreignGlucoseDetected
            let guarded = await Task.detached(priority: .utility) {
                let ops = Self.applicable(planned.plan(records: records, source: source, existing: found, since: since),
                                          ledger: planned, present: Set(records.map(\.syncID)),
                                          dropGlucose: dropGlucose, pumpRead: pumpRead, pumpWindowStart: pumpWindowStart,
                                          loopCarbWindowStart: loopCarbWindowStart, dropWeight: dropWeight)
                return Self.guardDeletions(ops, meals: meals, ledger: planned)
            }.value
            deletionsSuspended = guarded.suspended
            deferredCount = guarded.ops.filter { if case .deferred = $0 { true } else { false } }.count
            error = await write(guarded.ops, ledger: &ledger, source: source)
        } catch {
            self.error = Self.message(error)
        }
        lastRun = now
    }

    /// Registre et records du passage, calculés sur des copies (hors du fil principal) :
    /// - fenêtre : tout l'historique au premier passage, 30 jours ensuite ; entrées de plus de 35 jours oubliées ;
    /// - dans Loop, les entrées de l'app seule sont adoptées (`adoptStandaloneEntries`) ;
    /// - doses de pompe du registre : rapprochées des repas de plus de 24 h, qui ne sont plus lues.
    /// `changed` : registre existant modifié, à réécrire.
    nonisolated static func prepare(saved: HealthLedger?, source: HealthSource, now: Date, meals: [Meal],
                                    penBasals: [PenBasalInjection], readings: [GlucoseReading],
                                    pumpDeliveries: [InsulinDelivery], pumpConfigured: Bool, loopCarbs: [LoopCarbEntry],
                                    linkedLoopCarbs: Set<UUID>, weights: [WeightEntry] = [])
        -> (ledger: HealthLedger, isFirstPass: Bool, changed: Bool, since: Date, records: [HealthRecord]) {
        var ledger = saved ?? HealthLedger(activation: .distantPast)
        let since = HealthLedger.window(saved: saved, now: now)
        let count = ledger.entries.count
        ledger.purge(now: now)
        let adopted = source == .inLoop && ledger.adoptStandaloneEntries()
        let knownPumpBoluses = ledger.entries.filter { $0.key.hasPrefix("pump-bolus-") }.map(\.value.start)
        let records = HealthRecords.make(meals: meals, penBasals: penBasals, readings: readings, pumpDeliveries: pumpDeliveries,
                                         loopCarbs: loopCarbs, linkedLoopCarbs: linkedLoopCarbs, since: since,
                                         pumpConfigured: pumpConfigured, knownPumpBoluses: knownPumpBoluses, weights: weights, now: now)
        return (ledger, saved == nil, saved != nil && (adopted || ledger.entries.count != count), since, records)
    }

    /// Plus de suppressions que ça en un passage : on suspend, il y a sans doute un problème de données.
    nonisolated static let maxDeletionsPerPass = 20
    nonisolated static let deletionsSuspendedMessage = "Suppressions dans Santé suspendues : vérifie tes données"

    /// Garde-fou : plus de 20 suppressions, ou un journal vide alors que le registre a des repas (fichier perdu
    /// ou illisible) : aucune suppression n'est faite, le reste du plan part.
    nonisolated static func guardDeletions(_ ops: [HealthOp], meals: [Meal], ledger: HealthLedger) -> (ops: [HealthOp], suspended: Bool) {
        func isDelete(_ op: HealthOp) -> Bool { if case .delete = op { true } else { false } }
        let deletions = ops.filter(isDelete).count
        let mealsLost = meals.isEmpty && ledger.entries.keys.contains { $0.hasPrefix("meal-") }
        guard deletions > 0, deletions > maxDeletionsPerPass || mealsLost else { return (ops, false) }
        return (ops.filter { !isDelete($0) }, true)
    }

    /// Écrit le registre hors du fil principal.
    private static func persist(_ ledger: HealthLedger) async {
        _ = await Task.detached(priority: .utility) { ledger.save() }.value
    }

    /// Loop renvoie [] sur toute erreur de lecture : une pompe configurée sans aucune dose sur 24 h
    /// n'a pas été lue, et ses doses ne doivent pas être supprimées de Santé.
    nonisolated static func pumpWasRead(configured: Bool, deliveries: [InsulinDelivery]) -> Bool {
        configured && !deliveries.isEmpty
    }

    /// Opérations du plan à exécuter vraiment.
    /// - glycémies écrites par une autre app : les nôtres ne partent plus, ni ne sont supprimées ;
    /// - dose de pompe absente : elle n'a pas été supprimée, la pompe n'a juste pas été lue (pas de pompe
    ///   ou plus de 24 h) ; on ne la supprime pas de Santé et on ne la compte pas en attente.
    /// - glucides de Loop absents : de même, si Loop n'a pas été lu (`loopCarbWindowStart` nil) ou avant sa fenêtre ;
    /// - poids pas autorisé (`dropWeight`) : rien n'est écrit ni supprimé, les pesées partiront une fois l'accès donné.
    nonisolated static func applicable(_ ops: [HealthOp], ledger: HealthLedger, present: Set<String>, dropGlucose: Bool,
                           pumpRead: Bool, pumpWindowStart: Date, loopCarbWindowStart: Date? = nil,
                           dropWeight: Bool = false) -> [HealthOp] {
        func notRead(_ syncID: String) -> Bool {
            guard !present.contains(syncID) else { return false }
            let start = ledger.entries[syncID]?.start ?? .distantPast
            if syncID.hasPrefix("pump-") { return !pumpRead || start < pumpWindowStart }
            if syncID.hasPrefix("loop-carbs-") {
                guard let loopCarbWindowStart else { return true }
                return start < loopCarbWindowStart
            }
            return false
        }
        return ops.filter { op in
            switch op {
            case .save(let record, _), .replace(let record, _):
                return !(dropGlucose && record.kind == .glucose) && !(dropWeight && record.kind == .weight)
            case .delete(let syncID, let kind):
                return !(dropGlucose && kind == .glucose) && !(dropWeight && kind == .weight) && !notRead(syncID)
            case .deferred(let syncID):
                return !(dropWeight && syncID.hasPrefix("weight-")) && !notRead(syncID)
            }
        }
    }

    /// Écrit le plan. `confirm` n'est appelé qu'après une écriture réussie. Renvoie la dernière erreur.
    private func write(_ ops: [HealthOp], ledger: inout HealthLedger, source: HealthSource) async -> String? {
        var failure: String?
        var writes: [(record: HealthRecord, version: Int, op: HealthOp)] = []
        for op in ops {
            switch op {
            case .save(let record, let version), .replace(let record, let version): writes.append((record, version, op))
            default: break
            }
        }
        // Par nature et par paquets : une nature refusée dans Santé n'empêche pas les autres.
        let byKind = Dictionary(grouping: writes) { $0.record.kind }
        for kind in byKind.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let all = byKind[kind] ?? []
            for offset in stride(from: 0, to: all.count, by: 200) {
                let batch = Array(all[offset..<min(offset + 200, all.count)])
                do {
                    try await client.save(batch.map { ($0.record, $0.version) })
                    for write in batch { ledger.confirm(write.op, source: source) }
                    await Self.persist(ledger)
                } catch {
                    failure = Self.message(error)
                    break
                }
            }
        }
        for op in ops {
            guard case .delete(let syncID, let kind) = op else { continue }
            do {
                try await client.delete(syncID: syncID, kind: kind)
                ledger.confirm(op, source: source)
                await Self.persist(ledger)
            } catch {
                failure = Self.message(error)
            }
        }
        return failure
    }

    private static func source(_ loop: GlucoprotLoopBridge?) -> HealthSource { loop == nil ? .standalone : .inLoop }

    /// Gluciprote tourne dans Loop : l'app seule le voit et n'écrit pas dans Santé.
    static func recordInLoopHeartbeat(_ date: Date = .now) {
        UserDefaults(suiteName: suiteName)?.set(date, forKey: heartbeatKey)
    }

    /// Dernier signe de vie de Gluciprote dans Loop (écrit par Loop). Lu aussi par `NotificationRole`.
    nonisolated static var inLoopHeartbeat: Date? {
        UserDefaults(suiteName: suiteName)?.object(forKey: heartbeatKey) as? Date
    }

    private static func message(_ error: Error) -> String {
        if let error = error as? HKError, error.code == .errorAuthorizationDenied || error.code == .errorAuthorizationNotDetermined {
            return "Accès refusé par Santé"
        }
        return error.localizedDescription
    }
}
