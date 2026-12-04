import SwiftUI
import UIKit

/// Réponse de Loop à une correction de repas.
public enum LoopEditResult: Equatable {
    /// Fait ; `syncID` : l'identifiant de l'entrée ou de la dose après remplacement.
    case done(syncID: String?)
    /// Lecture réussie, mais l'entrée ou la dose n'est plus dans Loop (supprimée à la main, ou trop ancienne).
    case notFound
    /// Refus ou lecture impossible : à retenter.
    case failed
}

/// Corrections de repas reportées dans Loop (`LoopMealSync`). Aucune ne retire d'insuline.
@MainActor
public protocol LoopMealCorrecting: AnyObject {
    /// Corrige une entrée de glucides de Loop (repas modifié dans Gluciprote).
    func replaceCarbs(syncID: String, carbs: Double, date: Date) async -> LoopEditResult

    /// Supprime une entrée de glucides de Loop (repas supprimé dans Gluciprote).
    func deleteCarbs(syncID: String) async -> LoopEditResult

    /// Remplace une dose notée à la main (`logBolus`) par une dose non nulle. Jamais un bolus de la pompe.
    func replaceManualDose(syncID: String, units: Double, date: Date) async -> LoopEditResult

    /// Retire une dose notée à la main (`logBolus`) : repas supprimé, bolus pas injecté. Jamais un bolus de la pompe.
    func deleteManualDose(syncID: String) async -> LoopEditResult
}

/// Ce que Glucoprot demande à Loop. Implémenté dans l'app Loop (`GlucoprotLoopConnector`),
/// pour que GlucoprotKit ne dépende pas de LoopKit.
@MainActor
public protocol GlucoprotLoopBridge: LoopMealCorrecting {
    /// Une pompe est connectée dans Loop et transmet : c'est Loop qui envoie le bolus.
    var isPumpConfigured: Bool { get }

    /// Loop pilote une vraie pompe (pas le PDM, pas le simulateur) : l'écran Loop ne peut pas être masqué.
    var pilotsRealPump: Bool { get }

    /// « Aucune », « Connectée » ou « Sans données (pas de patch ?) ».
    var pumpStatus: String { get }

    /// Qui pilote la pompe, en clair : « PDM ou app Medtrum », ou « Loop · » suivi du nom de l'algorithme choisi.
    var pumpPilotSummary: String { get }

    /// Algorithme choisi pour piloter la pompe : « loop-origine », « sur-mesure » ou « trio » (même pompe sur le PDM).
    var pumpPilotAlgorithmID: String { get }

    /// Qui pilotait la pompe entre deux dates (mode de boucle et algorithme), pour la bande « Boucle » du Suivi.
    func pilotHistory(start: Date, end: Date) -> [PilotPeriod]

    /// Prévision sur mesure calculée dans Loop avec toutes les doses de Loop (mg/dL), nil si elle a plus de 15 min.
    var customForecastFromLoop: [(date: Date, mgdl: Double)]? { get }

    /// « Capteur défaillant » déclaré par l'utilisateur : début de la déclaration en cours, nil sinon. Tant qu'elle
    /// tient, Loop est en boucle ouverte (aucun bolus ni basale automatique) et sa garde anti-hypo ne lit plus le
    /// capteur : la glycémie se saisit à la main. Elle ne tombe jamais seule ; la lever remet le mode choisi.
    var sensorFaultySince: Date? { get }
    /// Nom du mode de boucle qui reviendra quand le capteur sera déclaré rétabli (« Fermée », par exemple).
    var modeAfterSensorFault: String { get }
    func setSensorFaulty(_ faulty: Bool)

    /// Redirige vers le seul écran où cela se change : Loop › Réglages › Mode de boucle (pilote de la pompe,
    /// algorithme, mode). Gluciprote ne duplique pas ce réglage.
    func presentPumpPilotSettings()

    /// Ouvre l'écran de bolus de Loop avec les glucides du repas et le bolus choisi dans Repas,
    /// prérempli. Loop affiche sa propre recommandation et envoie la dose à la pompe après confirmation.
    /// `completion` reçoit nil si l'écran a été fermé sans rien enregistrer, sinon le bolus
    /// demandé à la pompe (0 si les glucides ont été enregistrés sans bolus), et l'identifiant de
    /// l'entrée de glucides créée dans Loop (`LoopCarbEntry.id`, nil si inconnu). `detail` : le calcul en clair
    /// (« repas 5,16 U + correction 1,6 U − insuline active 1,61 U = 5,1 U »), montré quand Loop a déjà envoyé une
    /// partie du repas (04/12/2026).
    func presentBolus(carbs: Double, bolus: Double, date: Date, foodType: String, detail: String?,
                      completion: @escaping @MainActor (_ bolus: Double?, _ carbEntryID: UUID?) -> Void)

    /// Ouvre l'écran de bolus de Loop sans glucides (bolus de correction), exactement celui du bouton bolus
    /// de l'écran Loop : mêmes verrous, même confirmation. Rien n'est écrit dans Gluciprote : la dose
    /// remonte dans Journée par `insulinDeliveries` (`CorrectionBoluses`).
    func presentCorrectionBolus()

    /// Semi-fermée et fermée (décision du 19/11/2026) : dose de repas PROPOSÉE à valider dans Loop (carte et
    /// notification « Valider » / « Refuser »), pour un repas saisi ou à l'heure habituelle d'un repas, même sous
    /// 120 mg/dL. `units` : dose calculée par Gluciprote. Sans effet en boucle ouverte ; seule la validation fait
    /// partir la dose (et seulement si Loop pilote la pompe).
    func proposeMealBolus(units: Double, reason: String)

    /// Même chose, valable jusqu'à 30 min après `mealTime` (heure du repas ; nil : heure de la saisie), 29/11/2026.
    func proposeMealBolus(units: Double, reason: String, mealTime: Date?)

    /// Repas automatique (29/11/2026) : à l'heure de l'alerte de repas, Loop envoie la dose estimée en plusieurs fois
    /// (40 %, puis le reste quand la glycémie monte) ; fermée : envoyée seule ; semi-fermée : chaque envoi proposé à
    /// valider. Vrai si Loop prend le repas en charge maintenant (sinon : proposition ordinaire).
    var automaticMealDosing: Bool { get }

    /// Lance le repas automatique. Loop revérifie tout ; s'il ne peut pas démarrer, il propose la dose à valider.
    func startAutomaticMeal(units: Double, carbs: Double, moment: String, mealTime: Date, reason: String)

    /// Unités déjà envoyées par Loop pour un repas automatique récent (01/12/2026), nil : aucun.
    var recentAutomaticMealUnits: Double? { get }

    /// « Envoyer le reste » d'un repas automatique (04/12/2026) : fenêtre de Loop (taille du repas ou glucides
    /// estimés, dose calculée, Face ID).
    func presentAutoMealRemainder()

    /// Repas finalement plus petit que ce que Loop a envoyé (04/12/2026), « Couper la basale » choisi : Loop met la
    /// basale à 0 le temps de retirer `units` (30 min à 2 h). Renvoie le message à afficher.
    func suspendBasalForExcess(units: Double) async -> String

    /// Bouton « Alertes » de Loop (04/12/2026), repris dans Configuration : tout coupé sauf l'hypo. `alertsMuteStatus` :
    /// nil si les alertes sont actives, sinon « Coupées jusqu'à 23:00 ». `alertsMuteChoices` : (id, libellé) des
    /// durées ; vide quand Loop ne gère pas le bouton.
    var alertsMuteStatus: String? { get }
    var alertsMuteChoices: [(id: String, label: String)] { get }
    func muteAlerts(choice: String)
    func unmuteAlerts()

    /// Sécurité levée : sans pompe, Loop calcule quand même sa prévision, en supposant délivrée
    /// la basale de ses Réglages thérapeutiques. Désactivé par défaut.
    var predictionWithoutPump: Bool { get set }

    /// Boucle fermée active : Loop règle lui-même la basale, une basale temporaire manuelle serait écrasée.
    var isClosedLoopEnabled: Bool { get }

    /// Réglages thérapeutiques actuellement enregistrés dans Loop.
    func therapy() -> LoopTherapy

    /// Appelé quand les réglages thérapeutiques changent dans Loop (Réglages › Réglages thérapeutiques).
    var onTherapyChange: (() -> Void)? { get set }

    /// Ouvre les réglages de Loop : le seul endroit où les réglages du traitement (basale, ratio, sensibilité,
    /// cible, sécurités) se modifient. Gluciprote les lit et n'écrit jamais dans Loop ni dans la pompe.
    func presentTherapySettings()

    /// Avec pompe : envoie une basale temporaire (durée 0 : l'annule). Renvoie le message d'erreur, nil si la pompe l'a acceptée.
    func setTempBasal(unitsPerHour: Double, duration: TimeInterval) async -> String?

    /// Sans pompe : enregistre les glucides dans Loop, sans bolus. `carbEntryID` : l'entrée créée (`LoopCarbEntry.id`).
    func addCarbs(_ carbs: Double, date: Date, foodType: String) async -> (saved: Bool, carbEntryID: UUID?)

    /// Note dans Loop une dose déjà injectée (stylo, ou hors de l'app), sans rien envoyer à la pompe.
    /// Renvoie le syncIdentifier de la dose notée, nil si Loop l'a refusée.
    @discardableResult
    func logBolus(units: Double, date: Date) async -> String?

    /// Ajoute à Loop les glucides et le bolus d'un repas enregistré ailleurs (Gluciprote seule),
    /// sauf s'il les a déjà à cette heure. `saved` est faux si Loop a refusé ; `carbEntryID` est l'entrée
    /// de glucides créée ou retrouvée (`LoopCarbEntry.id`), `carbEntryFound` vrai si elle était déjà là ;
    /// `manualDoseID` : la dose notée par `logBolus`, nil si aucune.
    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?)

    /// Activité en direct de Loop (son îlot), le réglage de Loop › Paramètres › Gestion des alertes › Activité en direct.
    var liveActivityEnabled: Bool { get set }

    /// Insuline encore active selon Loop, en U. `nil` si Loop ne la connaît pas.
    func insulinOnBoard() async -> Double?

    /// Glycémies du capteur connues de Loop, en mg/dL.
    func glucoseSamples(since start: Date) async -> [(date: Date, mgdl: Double)]

    /// Insuline délivrée sur la période : bolus et basale (programmée ou temporaire), selon Loop.
    func insulinDeliveries(start: Date, end: Date) async -> [InsulinDelivery]

    /// Glucides saisis dans Loop depuis `start` et jamais écrits dans Santé par Loop. Gluciprote écarte
    /// ceux de ses repas (`LoopCarbMatching`) avant de les écrire dans Santé.
    func loopCarbEntries(since start: Date) async -> [LoopCarbEntry]

    /// Export complet de Loop et de Gluciprote (Sauvegarde › Changement de compte Apple), nil : section masquée.
    var fullBackup: LoopFullBackup? { get }

    /// Loop v4 : l'utilisateur fait lui-même ses bolus de repas (boucle ouverte, semi-fermée, ou Loop qui ne délivre
    /// rien, pompe sur le PDM) : l'alerte « c'est l'heure du bolus » et son filet de sécurité partent.
    var userGivesMealBoluses: Bool { get }

    /// Loop v4 : heures habituelles des repas principaux pour le type du jour de `now` (semaine ou week-end).
    func preBolusHabits(now: Date) -> [PreBolusHabit]

    /// Loop v4 : repas habituels attendus dans les 4 h qui suivent `now`, avec les doses que l'algorithme prévoit
    /// (graphe de l'écran Principal). Affichage seul.
    func expectedMeals(now: Date) -> [ExpectedMealInfo]

    /// Loop v4 : l'utilisateur saute ou diffère un repas principal du jour de `day`, ou le rétablit. Un repas sauté
    /// ne reçoit ni pré-bolus, ni dose de repas, ni alerte « c'est l'heure du bolus » ce jour-là.
    func changeMeal(_ moment: PreBolusHabit.Moment, on day: Date, to change: MealChangeRequest)

    /// Loop ne délivre pas lui-même (pompe simulée ou absente) : un bolus fait au PDM ou au stylo s'y note à la main.
    var recordsDosesOnly: Bool { get }
}

/// Réglages thérapeutiques de Loop, en mg/dL. Calculés depuis la Configuration de Gluciprote.
public struct LoopTherapy: Codable, Equatable {
    public struct BasalItem: Codable, Equatable {
        public var startMinutes: Int
        public var unitsPerHour: Double

        public init(startMinutes: Int, unitsPerHour: Double) {
            self.startMinutes = startMinutes
            self.unitsPerHour = unitsPerHour
        }
    }

    /// Ratio (g de glucides pour 1 U) par plage horaire, trié, la première à minuit ; nil : inconnu.
    /// Une seule plage : un ratio toute la journée.
    public var carbRatios: [RatioItem]?
    /// mg/dL de baisse pour 1 U.
    public var sensitivity: Double?
    public var target: Double?
    public var preMealTarget: Double?
    public var workoutTarget: Double?
    public var suspendThreshold: Double?
    public var maxBolus: Double?
    public var maxBasalRate: Double?
    /// Valeur brute d'ExponentialInsulinModelPreset.
    public var insulinModel: String?
    /// Programme de basale sur 24 h ; vide : aucun.
    public var basal: [BasalItem] = []
    /// Historique daté des réglages d'insuline de Loop (durée d'action, pic, délai) : la seule source de la durée.
    /// Lu seulement (Loop → Gluciprote) ; nil quand Gluciprote envoie ses réglages.
    public var insulinActions: [InsulinActionEntry]?

    public struct RatioItem: Codable, Equatable {
        public var startMinutes: Int
        public var gramsPerUnit: Double

        public init(startMinutes: Int, gramsPerUnit: Double) {
            self.startMinutes = startMinutes
            self.gramsPerUnit = gramsPerUnit
        }
    }

    public init() {}
}

/// Période pendant laquelle un même mode de boucle et un même algorithme pilotaient la pompe.
public struct PilotPeriod: Hashable {
    public let start: Date
    public let end: Date
    /// « PDM », « Boucle ouverte », « Fermée · Gluciprote »…
    public let label: String

    public init(start: Date, end: Date, label: String) {
        self.start = start
        self.end = end
        self.label = label
    }
}

/// Un bolus, ou un segment de basale à débit constant.
public struct InsulinDelivery: Identifiable, Hashable {
    public enum Kind: Hashable {
        case bolus
        case basal
    }

    public let id = UUID()
    public let kind: Kind
    public let start: Date
    public let end: Date
    /// Unités délivrées (bolus, ou total du segment de basale).
    public let units: Double
    /// Débit en U/h (basale) ; 0 pendant une suspension.
    public let unitsPerHour: Double
    /// Unités comptées par la prévision, comme dans Loop : le bolus entier, et pour la basale l'écart au programme
    /// (négatif pendant une baisse ou une coupure, 0 pour la basale programmée). nil : inconnu.
    public let netUnits: Double?
    /// syncIdentifier de la dose dans Loop (celui que renvoie `logBolus`) ; nil si inconnu.
    public let syncIdentifier: String?
    /// Bolus envoyé par Loop de lui-même (boucle fermée, micro-bolus) : jamais un bolus de correction saisi.
    public let automatic: Bool

    public init(kind: Kind, start: Date, end: Date, units: Double, unitsPerHour: Double, netUnits: Double? = nil,
                syncIdentifier: String? = nil, automatic: Bool = false) {
        self.kind = kind
        self.start = start
        self.end = end
        self.units = units
        self.unitsPerHour = unitsPerHour
        self.netUnits = netUnits
        self.syncIdentifier = syncIdentifier
        self.automatic = automatic
    }
}

/// Glucides enregistrés dans Loop (hors repas de Gluciprote).
public struct LoopCarbEntry: Hashable {
    public var id: UUID
    public var date: Date
    public var grams: Double

    public init(id: UUID, date: Date, grams: Double) {
        self.id = id
        self.date = date
        self.grams = grams
    }
}

private struct LoopBridgeKey: EnvironmentKey {
    static let defaultValue: GlucoprotLoopBridge? = nil
}

extension EnvironmentValues {
    var loopBridge: GlucoprotLoopBridge? {
        get { self[LoopBridgeKey.self] }
        set { self[LoopBridgeKey.self] = newValue }
    }
}

/// Point d'entrée de Glucoprot dans l'app Loop : un écran par onglet, tous sur les mêmes données.
/// Les onglets appartiennent à Loop (`GlucoprotTabBarController`) : il recopie l'onglet affiché
/// dans `selectedTab` et suit `onTabRequest` quand un écran demande à changer d'onglet.
@MainActor
public final class Glucoprot {
    public enum Screen: CaseIterable {
        case meal, prepare, day, trends, foods, advice, analysis, settings, trio

        var tab: AppNavigation.Tab {
            switch self {
            case .meal: .meal
            case .prepare: .prepare
            case .day: .day
            case .trends: .trends
            case .foods: .foods
            case .advice: .advice
            case .analysis: .analysis
            case .settings: .settings
            case .trio: .trio
            }
        }
    }

    /// Toute première ouverture dans Loop : aucun fichier Gluciprote avant la création du `Store` (déclaré avant lui,
    /// donc évalué avant). Le suivi du diabète part alors coupé ; il s'active dans la Configuration.
    private let firstOpening = !FileManager.default.fileExists(atPath: Store.fileURL.path)
    let store = Store()
    let libre = LibreService.shared
    let navigation = AppNavigation()
    /// Alertes de prévision (bandeau et notifications), vérifiées toutes les 5 min tant que Loop tourne.
    let monitor = AlertMonitor()
    /// Réglages thérapeutiques recopiés entre Gluciprote et Loop, dans les deux sens.
    let therapySync = LoopTherapySync()
    /// Écriture dans Santé (Configuration › Santé).
    lazy var health = HealthSync(store: store)
    let bridge: GlucoprotLoopBridge

    /// Instance de l'app, pour ouvrir les réglages Glucoprot depuis ceux de Loop.
    public private(set) static weak var shared: Glucoprot?

    /// Appelé quand un écran demande un autre onglet (Conseils vers Repas, Repas vers Journée).
    /// nil : l'onglet Loop.
    public var onTabRequest: ((Screen?) -> Void)?

    /// ☰ touché sur un écran Gluciprote : Loop présente le menu (`menuView`) par-dessus sa barre.
    public var onMenuRequest: (() -> Void)?

    /// Suivi du diabète activé ou coupé (Configuration) : Loop affiche ou masque son onglet (`showsLoop`).
    public var onShowsLoopChange: (() -> Void)?

    /// Suivi du diabète tel qu'enregistré, lu avant que l'app soit créée (lancement de Loop). Aucun fichier (toute
    /// première ouverture) : coupé, l'app s'ouvre comme Gluciprote seule. Fichier illisible : la valeur par défaut.
    public static var savedTracksDiabetes: Bool {
        struct Saved: Decodable { let settings: Settings }
        guard FileManager.default.fileExists(atPath: Store.fileURL.path) else { return false }
        guard let data = try? Data(contentsOf: Store.fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return Settings().tracksGlucose }
        return saved.settings.tracksGlucose
    }

    /// Suivi du diabète en ce moment (Configuration). Coupé : l'îlot de Loop part sans glycémie.
    public var tracksDiabetes: Bool { store.settings.tracksGlucose }

    /// Configuration de Loop abandonnée à l'activation du suivi : le suivi est recoupé.
    public func turnOffDiabetesTracking() {
        store.settings.tracksGlucose = false
    }

    /// Onglet Loop et écrans d'insuline affichés : suivi du diabète activé, ou vraie pompe pilotée par Loop
    /// (jamais masquée tant qu'elle délivre). Faux : l'app devient Gluciprote seule.
    public var showsLoop: Bool { store.settings.tracksGlucose || bridge.pilotsRealPump }

    private var timer: Timer?
    private var importingMeals = false
    private var correctingMeals = false
    private var activeObserver: NSObjectProtocol?
    /// Dernier état de l'îlot annoncé à Loop (`observeIsland`).
    var islandSignature: IslandLoop.Signature?

    public init(bridge: GlucoprotLoopBridge) {
        self.bridge = bridge
        if firstOpening { store.settings.tracksGlucose = false }
        Glucoprot.shared = self
        MyAirService.shared.store = store
        observeTabRequests()
        // Retour au premier plan : une seule relecture pour tous les onglets.
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.update(rescheduleBasal: true)
                // Alerte du bolus partie Loop fermé : grand message à l'ouverture.
                self?.showPreBolusPromptIfDue()
            }
        }
        // Loop reste actif en arrière-plan (pompe, capteur) : la prévision y est vérifiée aussi.
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(rescheduleBasal: false) }
        }
        update(rescheduleBasal: true)
        bridge.onTherapyChange = { [weak self] in
            guard let self else { return }
            self.therapySync.scheduleSync(store: self.store, bridge: self.bridge)
        }
        observeSettings()
        observeDiabetesTracking()
        observeHealthRecords()
        // « Mes îlots » : l'îlot de Loop suit l'îlot choisi ici ou dans Gluciprote seule.
        observeIsland()
    }

    /// Un repas, une basale au stylo ou une pesée enregistré, modifié ou supprimé part aussitôt dans Santé.
    private func observeHealthRecords() {
        withObservationTracking {
            _ = store.meals
            _ = store.penBasals
            _ = store.weights
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Suivi relancé avant l'écriture : un enregistrement pendant celle-ci n'est pas manqué.
                self.observeHealthRecords()
                await self.health.run(store: self.store, loop: self.bridge)
            }
        }
    }

    /// Suivi du diabète changé (ici ou dans Gluciprote seule) : Loop met sa barre à jour.
    private func observeDiabetesTracking() {
        withObservationTracking {
            _ = store.settings.tracksGlucose
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeDiabetesTracking()
                self.onShowsLoopChange?()
            }
        }
    }

    /// Un réglage du traitement modifié dans Gluciprote (ici ou dans Gluciprote seule) est aussitôt relu dans Loop :
    /// Loop reste la seule source, rien ne part vers Loop.
    private func observeSettings() {
        withObservationTracking {
            _ = LoopTherapy(settings: store.settings)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.therapySync.scheduleSync(store: self.store, bridge: self.bridge)
                self.observeSettings()
            }
        }
    }

    deinit {
        timer?.invalidate()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    /// Onglet affiché, recopié par Loop. nil : l'onglet Loop.
    public var selectedTab: Screen? {
        get { Screen.allCases.first { $0.tab == navigation.tab } }
        set { navigation.tab = newValue?.tab ?? .loop }
    }

    /// Réglages Glucoprot (présentés en feuille, avec un bouton Fermer).
    public func settingsView() -> AnyView {
        AnyView(ScreenRoot(app: self, tab: nil, content: AnyView(SettingsView()), menuAction: nil))
    }

    public func view(_ screen: Screen) -> AnyView {
        let content: AnyView
        switch screen {
        case .meal: content = AnyView(MealView())
        case .prepare: content = AnyView(PrepareView())
        case .day: content = AnyView(DayView())
        case .trends: content = AnyView(TrendsView())
        case .foods: content = AnyView(FoodsView())
        case .advice: content = AnyView(RecommendationView())
        case .analysis: content = AnyView(AnalysisView())
        case .settings: content = AnyView(SettingsView())
        case .trio: content = AnyView(TrioForecastView())
        }
        return AnyView(ScreenRoot(app: self, tab: screen.tab, content: content,
                                  menuAction: .open { [weak self] in self?.onMenuRequest?() }))
    }

    /// Menu ☰ de Loop (thèmes, écrans Gluciprote et écrans de Loop), présenté en plein écran sur fond transparent.
    public func menuView(onSelect: @escaping (MenuScreen) -> Void, onClose: @escaping () -> Void) -> AnyView {
        AnyView(SideMenu(sections: AppNavigation.menuSections(inLoop: true, showsLoop: showsLoop), onSelect: onSelect, onClose: onClose,
                         alerts: bridge)
            .fontDesign(.rounded)
            .tint(Theme.accent))
    }

    /// Écran Gluciprote ouvert depuis le menu, avec une flèche de retour (`onBack`) ; nil pour Log et Fantôme,
    /// que Loop affiche lui-même.
    public func menuScreenView(_ screen: MenuScreen, onBack: @escaping () -> Void) -> AnyView? {
        guard let tab = screen.tab else { return nil }
        return AnyView(ScreenRoot(app: self, tab: tab, content: AnyView(MenuScreenView(screen: screen)),
                                  menuAction: .back(onBack), menuScreen: screen))
    }

    /// Relit les glycémies (capteur de Loop, puis LibreLinkUp s'il est configuré) et vérifie la prévision.
    private func update(rescheduleBasal: Bool) {
        // Signe de vie : tant qu'il est récent, Gluciprote seule laisse l'écriture dans Santé à Loop.
        HealthSync.recordInLoopHeartbeat()
        // Gluciprote a pu modifier les données partagées pendant notre absence.
        store.reloadIfChanged()
        ClaudeHistory.shared.reloadIfChanged()
        // Seul Gluciprote dans Loop notifie : il reprend les repas supprimés, les rappels alcool et pesée de l'app seule
        // (aussi au lancement, où la lecture des repas ne déclenche rien).
        UnmatchedInsulin.schedule(LoopMealLog.deletedMealsByID, meals: store.meals,
                                  insulinDuration: store.settings.longestInsulinActiveDuration)
        AlcoholReminder.reschedule(meals: store.meals)
        WeightReminder.reschedule(entries: store.weights)
        MonthlyReview.reschedule(enabled: store.settings.monthlyReview)
        Task {
            if rescheduleBasal {
                // Rappels des basales programmées pour les deux semaines à venir.
                await BasalReminders.schedule(store.settings.basalPrograms)
                // Rappels des rendez-vous et des prises de sang (une semaine avant, la veille) : reposés au
                // lancement, pour qu'une mise à jour de l'app les programme sans attendre une saisie.
                await CareAgendaStore.scheduleReminders(CareAgendaStore.load())
            }
            await therapySync.sync(store: store, bridge: bridge)
            await importMeals()
            await correctMeals()
            await refresh()
            // Montre ancienne : glycémie et insuline active de Loop, toutes les 5 min tant que Loop tourne.
            await WatchCalendar.shared.refresh(store: store, loop: bridge)
            await monitor.check(store: store, libre: libre, syncSensor: false)
            // Loop v4, tant que l'utilisateur fait ses bolus : alerte « c'est l'heure du bolus » avant les repas habituels.
            await checkPreBolus()
            // Filet de sécurité : alerte à l'heure du repas, délivrée par l'iPhone même si Loop dort.
            await schedulePreBolusFallbacks()
            // Journal des prévisions : résultats des nouvelles mesures ; au retour au premier plan, jours sportifs
            // d'après Santé (même réglage « Lire l'activité » que Journée).
            store.completeForecasts()
            if rescheduleBasal { await store.tagSportDays(HealthActivity()) }
            // Mesures de la montre dans Santé (cœur, sommeil, oxygène…), relues au retour au premier plan.
            if rescheduleBasal { await HealthVitals.shared.refresh(settings: store.settings) }
            // Rattrapage : ce qui n'a pas pu partir dans Santé, les nouvelles glycémies et doses de la pompe.
            await health.run(store: store, loop: bridge)
        }
    }

    /// Repas des 8 dernières heures saisis dans Gluciprote seule : Loop ne les connaît pas, son insuline
    /// active et ses glucides actifs seraient faux. Chaque repas n'est repris qu'une fois ; une
    /// modification faite ensuite dans Journée part par `correctMeals`.
    private func importMeals() async {
        // Une seule reprise à la fois : deux en parallèle ajouteraient deux fois la même insuline.
        guard !importingMeals else { return }
        importingMeals = true
        defer { importingMeals = false }
        let since = Date.now.addingTimeInterval(-8 * 3600)
        for meal in store.meals where meal.date > since && meal.date <= .now && !LoopMealLog.contains(meal.id) {
            guard meal.carbs > 0 || meal.bolus > 0 else { continue }
            // Noté avant l'envoi, retiré seulement si Loop refuse : jamais deux envois du même repas.
            LoopMealLog.insert(meal.id)
            let result = await bridge.logMealIfMissing(date: meal.date, carbs: meal.carbs, bolus: meal.bolus, foodType: meal.moment?.emoji ?? "🍽")
            if !result.saved {
                LoopMealLog.remove(meal.id)
            } else if result.carbEntryID != nil || result.manualDoseID != nil {
                // Entrée retrouvée : pas créée par Gluciprote, gardée pour Santé mais jamais corrigée.
                LoopMealLog.link(meal: meal.id, LoopMealLink(
                    carbSyncIDs: result.carbEntryID.map { [$0.uuidString] } ?? [], sentCarbs: meal.carbs, sentDate: meal.date,
                    manualDoseSyncID: result.manualDoseID, sentDoseUnits: result.manualDoseID == nil ? nil : meal.bolus,
                    sentDoseDate: result.manualDoseID == nil ? nil : meal.date, carbsReadOnly: result.carbEntryFound))
            }
        }
        LoopMealLog.keep(store.meals.filter { $0.date > since }.map(\.id))
    }

    /// Repas corrigés ou supprimés dans Gluciprote après leur envoi : la correction part dans Loop.
    private func correctMeals() async {
        // Une seule à la fois : deux passages en parallèle feraient deux fois la même opération.
        guard !correctingMeals else { return }
        correctingMeals = true
        defer { correctingMeals = false }
        await LoopMealSync.run(meals: store.meals, deletedMeals: LoopMealLog.deletedMeals,
                               notInjected: LoopMealLog.notInjectedMeals, loop: bridge,
                               maxDose: LoopMealSync.maxDose(loop: bridge.therapy().maxBolus))
    }

    func refresh() async {
        let since = Calendar.current.date(byAdding: .day, value: -2, to: .now) ?? .now
        let samples = await bridge.glucoseSamples(since: since)
        store.mergeSensorReadings(samples.map { GlucoseReading(date: $0.date, mgdl: $0.mgdl, source: .loop) })
        // Doses des dernières 24 h vues par Loop, selon le mode (pilotage : tout ; PDM : bolus déclarés) : toutes les
        // prévisions et alertes de Gluciprote les comptent.
        let dayAgo = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
        store.loopBoluses = CorrectionBoluses.countedLoopDoses(await bridge.insulinDeliveries(start: dayAgo, end: .now),
                                                               pilotsRealPump: bridge.pilotsRealPump)
        await libre.sync(into: store)
        await MyAirService.shared.sync(into: store)
    }

    /// Suit `navigation.tab`, que les écrans changent pour passer d'un onglet à l'autre.
    private func observeTabRequests() {
        withObservationTracking {
            // Le compteur, pas l'onglet : redemander l'onglet affiché doit aussi fermer l'écran du menu.
            _ = navigation.tabRequests
        } onChange: { [weak self] in
            // onChange part avant la modification : l'onglet est lu au tour suivant.
            Task { @MainActor in
                guard let self else { return }
                self.onTabRequest?(self.selectedTab)
                self.observeTabRequests()
            }
        }
    }
}

private struct ScreenRoot: View {
    let app: Glucoprot
    /// Onglet de cet écran ; nil pour les réglages ouverts depuis Loop.
    let tab: AppNavigation.Tab?
    let content: AnyView
    /// ☰ (écran de la barre), flèche de retour (écran du menu) ou rien (feuille).
    let menuAction: MenuAction?
    /// Écran ouvert depuis le menu ☰, présenté par-dessus la barre : c'est lui qui ouvre le détail des alertes
    /// tant qu'il est affiché (l'onglet du dessous ne peut plus rien présenter).
    var menuScreen: MenuScreen? = nil

    var body: some View {
        content
            .environment(app.store)
            .environment(app.libre)
            .environment(app.navigation)
            .environment(app.monitor)
            .environment(\.loopBridge, app.bridge)
            .environment(app.therapySync)
            .environment(app.health)
            .environment(\.menuAction, menuAction)
            .safeAreaInset(edge: .top, spacing: 0) {
                if tab != nil {
                    LoopTherapyBanner(sync: app.therapySync)
                        .environment(app.store)
                        .environment(app.therapySync)
                }
            }
            .fontDesign(.rounded)
            .tint(Theme.accent)
            .overlay(alignment: .top) {
                if tab != nil {
                    AlertBanner()
                        .environment(app.monitor)
                        .animation(.spring, value: app.monitor.active)
                }
            }
            .sensoryFeedback(.warning, trigger: app.monitor.alertCount) { _, _ in showsAlerts }
            .onAppear { if let menuScreen { app.navigation.menuScreen = menuScreen } }
            .onDisappear { if menuScreen != nil, app.navigation.menuScreen == menuScreen { app.navigation.menuScreen = nil } }
            // Chaque onglet a son écran : seul celui affiché ouvre le détail de l'alerte.
            .sheet(item: presentedAlert) { alert in
                AlertDetailView(alert: alert)
                    .environment(app.store)
                    .environment(app.navigation)
                    .environment(app.libre)
                    .environment(app.monitor)
                    .environment(\.loopBridge, app.bridge)
                    .fontDesign(.rounded)
                    .tint(Theme.accent)
            }
    }

    /// Écran du menu affiché : lui seul ; sinon l'onglet affiché.
    private var showsAlerts: Bool {
        if menuScreen != nil { return app.navigation.menuScreen == menuScreen }
        return tab != nil && tab == app.navigation.tab && app.navigation.menuScreen == nil
    }

    private var presentedAlert: Binding<ForecastAlert?> {
        Binding(
            get: { showsAlerts ? app.monitor.presented : nil },
            set: { app.monitor.presented = $0 }
        )
    }
}

/// Repas déjà dans Loop, enregistrés depuis Loop ou repris de Gluciprote seule.
enum LoopMealLog {
    private static let key = "glucoprot.meals.inLoop"

    private static var ids: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: key) }
    }

    static func contains(_ id: UUID) -> Bool { ids.contains(id.uuidString) }
    /// Le repas est entièrement dans Loop : pas de bolus à noter, ou dose notée. Sinon il n'est pas marqué,
    /// et `importMeals` renvoie la dose (`logMealIfMissing` ne renote pas une dose déjà là).
    static func isLogged(bolus: Double, manualDose: String?) -> Bool { bolus <= 0 || manualDose != nil }
    static func insert(_ id: UUID) { ids.insert(id.uuidString) }
    static func remove(_ id: UUID) { ids.remove(id.uuidString) }
    /// Seuls les repas récents servent : la liste ne grossit pas.
    static func keep(_ recent: [UUID]) { ids = ids.intersection(recent.map(\.uuidString)) }

    // MARK: Lien repas → entrées de glucides de Loop

    /// Entrées de glucides (et dose au stylo) de Loop créées pour chaque repas : elles ne partent jamais dans
    /// Santé à part, et une correction du repas y est reportée (`LoopMealSync`). Partagé par les deux apps (App Group).
    struct Links: Codable, Equatable {
        /// Plus long que les 7 jours de glucides gardés par Loop.
        static let retention: TimeInterval = 8 * 86_400

        var byMeal: [UUID: LoopMealLink] = [:]

        init(byMeal: [UUID: LoopMealLink] = [:]) {
            self.byMeal = byMeal
        }

        private enum CodingKeys: String, CodingKey { case byMeal }

        /// Lu entrée par entrée : une entrée illisible est sautée, les autres liens restent.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Dictionnaire à clés UUID : tableau clé, valeur, clé, valeur…
            guard var pairs = try? container.nestedUnkeyedContainer(forKey: .byMeal) else { return }
            while !pairs.isAtEnd {
                let key = try pairs.decode(Lenient<UUID>.self).value
                guard !pairs.isAtEnd else { break }
                let link = try pairs.decode(Lenient<LoopMealLink>.self).value
                if let key, let link { byMeal[key] = link }
            }
        }

        /// Toujours décodé (l'élément est consommé), nil si illisible.
        private struct Lenient<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        }

        var carbEntries: Set<UUID> { Set(byMeal.values.flatMap(\.carbSyncIDs).compactMap(UUID.init(uuidString:))) }

        /// Un repas supprimé garde son lien : sa suppression part dans Loop, et ses glucides, s'ils y restent,
        /// ne partent pas dans Santé.
        mutating func prune(now: Date) {
            byMeal = byMeal.filter { now.timeIntervalSince($0.value.sentDate) <= Self.retention }
        }
    }

    private static let linksKey = "glucoprot.meals.loopCarbLinks"
    private static let suiteName = AppGroup.identifier

    static var links: Links {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: linksKey),
                  let links = try? JSONDecoder().decode(Links.self, from: data) else { return Links() }
            return links
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: linksKey)
        }
    }

    static func link(meal: UUID, _ link: LoopMealLink, now: Date = .now) {
        var current = links
        current.byMeal[meal] = link
        current.prune(now: now)
        links = current
    }

    // MARK: Repas supprimés dans Gluciprote

    /// Repas supprimés par la personne (Journée, éditeur), avec la date de suppression : seuls ceux-là
    /// sont supprimés de Loop. Un repas seulement absent du journal ne l'est jamais.
    private static let deletedKey = "glucoprot.meals.deletedForLoop"

    /// Aussi lus par l'alerte « Insuline sans repas » (`UnmatchedInsulin`).
    static var deletedMealsByID: [UUID: DeletedMeal] {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: deletedKey),
                  let deleted = try? JSONDecoder().decode([UUID: DeletedMeal].self, from: data) else { return [:] }
            return deleted
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: deletedKey)
        }
    }

    static var deletedMeals: Set<UUID> { Set(deletedMealsByID.keys) }

    /// Repas supprimés dont le bolus n'a pas été injecté : leur dose notée à la main est retirée de Loop.
    static var notInjectedMeals: Set<UUID> { Set(deletedMealsByID.filter { $0.value.notInjected == true }.keys) }

    /// Gardés aussi longtemps que les liens (8 jours). Programme l'alerte « Insuline sans repas »
    /// des repas avec bolus ; `remaining` : le journal après suppression. `injected` à faux : la personne
    /// a dit que le bolus n'a pas été injecté ; il n'est plus compté (insuline active, alerte, Loop).
    static func markDeleted(_ meals: [Meal], remaining: [Meal], insulinDuration: TimeInterval, injected: Bool = true,
                            now: Date = .now) {
        var current = deletedMealsByID.filter { now.timeIntervalSince($0.value.deletedAt) <= Links.retention }
        var added: [UUID: DeletedMeal] = [:]
        for meal in meals {
            added[meal.id] = DeletedMeal(deletedAt: now, mealDate: meal.date, bolus: injected ? meal.bolus : 0, carbs: meal.carbs,
                                         notInjected: injected || meal.bolus <= 0 ? nil : true)
        }
        current.merge(added) { _, new in new }
        deletedMealsByID = current
        UnmatchedInsulin.schedule(added, meals: remaining, insulinDuration: insulinDuration, now: now)
    }
}

// Réponses par défaut (ponts sans repas automatique) : proposition ordinaire.
public extension GlucoprotLoopBridge {
    func proposeMealBolus(units: Double, reason: String, mealTime: Date?) {
        proposeMealBolus(units: units, reason: reason)
    }

    var automaticMealDosing: Bool { false }

    func startAutomaticMeal(units: Double, carbs: Double, moment: String, mealTime: Date, reason: String) {
        proposeMealBolus(units: units, reason: reason, mealTime: mealTime)
    }

    var recentAutomaticMealUnits: Double? { nil }

    func presentAutoMealRemainder() {}

    func suspendBasalForExcess(units: Double) async -> String { "Pas de pompe pilotée par Loop : rien n'a été coupé." }

    var alertsMuteStatus: String? { nil }
    var alertsMuteChoices: [(id: String, label: String)] { [] }
    func muteAlerts(choice: String) {}
    func unmuteAlerts() {}
}
