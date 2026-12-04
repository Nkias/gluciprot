import Foundation

// Loop v4 : mode de boucle (« Boucle ouverte », « Semi-fermée », « Fermée »), bandeau de l'écran principal et
// coupure de basale. Logique pure et fichiers de l'App Group : rien ici ne commande la pompe.
//
// Règles de cette étape (cahier des charges, § 2 bis) :
// - le mode ne déclenche JAMAIS d'envoi automatique : semi-fermée et fermée sont des SIMULATIONS (le fantôme joue
//   avec les règles du mode, rien n'est injecté) tant que l'envoi automatique est interdit ou que la pompe est
//   simulée ; la boucle fermée native de Loop n'est jamais touchée ;
// - les doses simulées du fantôme ne sont jamais enregistrées comme insuline délivrée ;
// - seule la coupure de basale DÉCLARÉE par André (ou commandée à une vraie pompe) est enregistrée : couper
//   n'injecte rien.

// MARK: - Bolus automatiques

/// Bolus automatiques (décision de Caroline du 26/11/2026) : AUCUN, dans aucun mode, avec aucun algorithme. Seuls
/// partent les bolus validés par l'utilisateur. Loop règle toujours la basale (basales temporaires) ; une correction
/// qu'un algorithme aurait envoyée seule est proposée à valider. Variable seulement pour les tests.
public enum AutomaticBolus {
    public static var allowed = false
}

/// Hausses automatiques de la basale. 26/11/2026 : interdites jour et nuit (v83) ; 28/11/2026 (v84, décision de
/// Caroline) : de nouveau permises le jour. La nuit (0 h – 6 h), jamais de hausse automatique
/// (`NightAutomaticDosing`) ; baisses et coupures toujours permises. Une basale temporaire posée par l'utilisateur
/// n'est jamais touchée.
/// 30/11/2026 (Caroline) : la hausse va jusqu'à 2 fois la basale programmée (et jamais au-dessus de la basale maximale
/// de Loop), et aucune hausse quand l'insuline active dépasse 8 U.
public enum AutomaticBasal {
    public static var raisesAllowed = true
    public static let maximumFactor = 2.0
    public static let insulinOnBoardLimit = 8.0

    /// Débit permis pour une hausse demandée (`rate` > `scheduled`). nil : aucune hausse permise (garder ou revenir au
    /// programme).
    public static func cappedRaise(rate: Double, scheduled: Double, insulinOnBoard: Double?) -> Double? {
        guard raisesAllowed, rate.isFinite, scheduled.isFinite, scheduled > 0, rate > scheduled else { return nil }
        guard let insulinOnBoard, insulinOnBoard.isFinite, insulinOnBoard <= insulinOnBoardLimit else { return nil }
        return min(rate, scheduled * maximumFactor)
    }
}

// MARK: - Mode de boucle

public enum LoopMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case open = "ouverte"
    case semiClosed = "semi-fermee"
    case closed = "fermee"

    public var id: String { rawValue }

    /// Mode par défaut (premier lancement, valeur absente ou illisible).
    public static let `default` = LoopMode.open

    public var title: String {
        switch self {
        case .open: return "Boucle ouverte"
        case .semiClosed: return "Semi-fermée"
        case .closed: return "Fermée"
        }
    }

    /// Ce que fait le mode, en une ligne (réglages).
    public var summary: String {
        if !AutomaticBolus.allowed && self != .open {
            return self == .closed
                ? "Loop ajuste la basale toutes les 5 min (jusqu'à 2 fois la programmée, de 6 h à minuit). Corrections : envoi automatique à 210 ou plus (après un repas 5 U au plus, sinon 40 % et 2 U au plus), proposition de 190 à 209, suggestion en dessous. Repas habituels dosés par Loop en plusieurs fois. De 0 h à 6 h : coupure de basale et suggestions seulement."
                : "Loop ajuste la basale toutes les 5 min (jamais de hausse de 0 h à 6 h). Aucun bolus automatique : corrections et doses de repas te sont proposées, tu valides."
        }
        switch self {
        case .open:
            return "Tu décides de tout. Le fantôme simule la boucle fermée à côté, pour comparer."
        case .semiClosed:
            return "Corrections automatiques jusqu'à 5 U par épisode, doses de repas proposées à valider."
        case .closed:
            return "Repas repérés et dosés par l'algorithme, corrections automatiques."
        }
    }

    /// Ce que fait le mode, en deux lignes au plus : affiché dans le cadre du bandeau de l'écran principal.
    public var details: [String] {
        switch self {
        case .open:
            return ["Tu saisis tout toi-même : bolus et basale se gèrent depuis le PDM."]
        case .semiClosed:
            return ["Loop fait seul les petites corrections et te propose les doses de repas : c'est toi qui valides.",
                    "Tout se gère depuis le téléphone, dans Loop."]
        case .closed where !AutomaticBolus.allowed:
            return ["Basale ajustée ; correction automatique à 210 ou plus, proposition de 190 à 209.",
                    "Tout se gère depuis le téléphone, dans Loop."]
        case .closed:
            return ["Loop fait lui-même les bolus, repas compris ; au-delà de "
                        + "\(LoopActions.number(CorrectionPolicy.validationLimit)) U sur 3 h, c'est toi qui valides.",
                    "Tout se gère depuis le téléphone, dans Loop."]
        }
    }

    /// Ce que fait le mode quand Loop pilote vraiment la pompe avec son algorithme d'origine.
    public var realSummary: String {
        switch self {
        case .open:
            return "Tu décides de tout : Loop n'envoie que ce que tu valides."
        case .semiClosed:
            return "Loop ajuste la basale (basales temporaires, jamais de hausse de 0 h à 6 h). Les bolus de correction te sont proposés : tu valides ou tu refuses. Tu fais tes bolus de repas."
        case .closed:
            return AutomaticBolus.allowed
                ? "Loop ajuste la basale et fait des bolus de correction automatiques. Tu fais toujours tes bolus de repas."
                : "Loop ajuste la basale toutes les 5 min (jusqu'à 2 fois la programmée, de 6 h à minuit). Corrections : envoi automatique à 210 ou plus (après un repas 5 U au plus, sinon 40 % et 2 U au plus), proposition de 190 à 209, suggestion en dessous. Repas habituels dosés par Loop en plusieurs fois. De 0 h à 6 h : coupure de basale et suggestions seulement. Tu fais tes bolus de repas."
        }
    }

    /// Bandeau de l'écran principal quand Loop pilote vraiment la pompe (algorithme d'origine).
    public var realDetails: [String] {
        switch self {
        case .open: return details
        case .semiClosed:
            return ["La basale est ajustée toutes les 5 min.",
                    "Bolus de repas : c'est toi qui les fais, dans Loop."]
        case .closed:
            return [AutomaticBolus.allowed ? "Basale ajustée toutes les 5 min, corrections par petits bolus automatiques."
                                           : "Basale ajustée. Correction automatique à 210 ou plus, proposition de 190 à 209.",
                    "Bolus de repas : c'est toi qui les fais, dans Loop."]
        }
    }

    /// Stratégie de Loop qui réalise le mode quand Loop pilote la pompe : basales temporaires seules en
    /// semi-fermée, bolus automatiques en fermée.
    public var usesAutomaticBolus: Bool { self == .closed && AutomaticBolus.allowed }

    /// Couleur du mode (bandeau, réglages, onglet Fantôme).
    public var tint: LoopModeTint {
        switch self {
        case .open: return .blue
        case .semiClosed: return .orange
        case .closed: return .purple
        }
    }
}

/// Couleur d'un mode, convertie en couleur d'interface par l'app.
public enum LoopModeTint: String, Sendable {
    case blue, orange, purple
}

public enum LoopModePolicy {
    /// Le mode envoie-t-il vraiment de l'insuline automatiquement ? Jamais en boucle ouverte, jamais avec une pompe
    /// simulée, jamais sans l'accord de Loop (`LoopDataManager.v4AutomaticDeliveryAllowed` : pompe pilotée par Loop
    /// et algorithme d'origine choisi). Depuis le 13/11/2026, semi-fermée et fermée pilotent la vraie pompe avec
    /// l'algorithme d'origine de Loop ; le fantôme (algorithme sur mesure) reste une simulation.
    public static func deliversAutomatically(_ mode: LoopMode, pumpSimulated: Bool,
                                             automaticDeliveryAllowed: Bool) -> Bool {
        mode != .open && !pumpSimulated && automaticDeliveryAllowed
    }

    /// L'utilisateur fait-il lui-même ses bolus de repas ? Toujours, tant que l'algorithme sur mesure ne pilote pas
    /// la pompe : l'algorithme d'origine de Loop ne repère pas les repas (il corrige seulement), l'alerte « c'est
    /// l'heure du bolus » et son filet de sécurité doivent donc partir dans tous les modes.
    public static func userGivesMealBoluses(_ mode: LoopMode, pumpSimulated: Bool, automaticDeliveryAllowed: Bool,
                                            algorithm: AutomaticAlgorithm = .loopOriginal) -> Bool {
        // Avec tous les algorithmes, les repas restent saisis par l'utilisateur (décision du 13/11/2026) :
        // l'alerte « c'est l'heure du bolus » et son filet de sécurité partent donc toujours.
        true
    }

    /// Semi-fermée ou fermée qui ne fait que simuler (cas de toute cette étape).
    public static func isSimulation(_ mode: LoopMode, pumpSimulated: Bool, automaticDeliveryAllowed: Bool) -> Bool {
        mode != .open && !deliversAutomatically(mode, pumpSimulated: pumpSimulated,
                                                automaticDeliveryAllowed: automaticDeliveryAllowed)
    }

    /// Feuille de confirmation du changement de mode.
    public static func confirmation(to mode: LoopMode, pumpSimulated: Bool,
                                    automaticDeliveryAllowed: Bool) -> (title: String, message: String, button: String) {
        switch mode {
        case .open:
            return ("Passer en boucle ouverte ?",
                    "Tu décides de tout. Le fantôme continue de simuler la boucle fermée dans son onglet.",
                    "Passer en boucle ouverte")
        case .semiClosed, .closed:
            if deliversAutomatically(mode, pumpSimulated: pumpSimulated, automaticDeliveryAllowed: automaticDeliveryAllowed) {
                return ("Passer en \(mode.title.lowercased()) ?",
                        "Loop enverra lui-même de l'insuline à la pompe, toutes les 5 minutes, avec l'algorithme choisi. "
                            + (AutomaticBolus.allowed
                                ? "Garde-fous : 25 U de bolus sur 3 h, garde anti-hypo, bolus maximal, arrêt si la glycémie a plus de 15 min. "
                                : "Aucun bolus automatique : seuls partent les bolus que tu valides. Garde-fous : débit maximal, garde anti-hypo, arrêt si la glycémie a plus de 15 min. ")
                            + "Confirmation par Face ID.",
                        "Passer en \(mode.title.lowercased())")
            }
            var message = ""
            if isSimulation(mode, pumpSimulated: pumpSimulated, automaticDeliveryAllowed: automaticDeliveryAllowed) {
                message = "Simulation : aucune insuline ne sera envoyée. "
            }
            message += mode.summary + " Ses décisions s'affichent dans l'onglet Fantôme."
            if pumpSimulated { message += " Pompe simulée : le PDM pilote la vraie pompe." }
            return ("Passer en \(mode.title.lowercased()) ?", message, "Passer en \(mode.title.lowercased())")
        }
    }
}

/// Mode choisi, gardé dans les réglages partagés de l'App Group (`loopv4.loopMode`).
/// Écrit seulement par le choix du mode (bandeau de l'écran principal ou réglages) ; ne touche à aucun autre réglage (ni la boucle fermée de Loop).
public final class LoopModeStore: @unchecked Sendable {
    public static let key = "loopv4.loopMode"
    public static let changedAtKey = "loopv4.loopMode.changedAt"
    /// Envoyée (centre de notifications par défaut) après un changement de mode.
    public static let didChange = Notification.Name("LoopV4LoopModeDidChange")

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    /// Mode en vigueur : boucle ouverte tant que le capteur est déclaré défaillant (`SensorFaultStore`), sinon le
    /// mode choisi. Tout ce qui décide d'envoyer de l'insuline lit ce mode-ci.
    public var mode: LoopMode {
        SensorFaultStore(defaults: defaults).isActive(now: Date()) ? .open : chosenMode
    }

    /// Mode choisi par l'utilisateur : boucle ouverte si rien n'est enregistré ou si la valeur est inconnue.
    /// C'est lui qui revient quand le capteur est déclaré rétabli.
    public var chosenMode: LoopMode {
        defaults.string(forKey: Self.key).flatMap(LoopMode.init(rawValue:)) ?? .default
    }

    public var changedAt: Date? {
        defaults.object(forKey: Self.changedAtKey) as? Date
    }

    public func set(_ mode: LoopMode, now: Date = Date()) {
        defaults.set(mode.rawValue, forKey: Self.key)
        defaults.set(now, forKey: Self.changedAtKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

// MARK: - Qui pilote la pompe

/// Qui pilote la vraie pompe, choisi par l'utilisateur. Remplace la détection automatique (pompe configurée dans
/// Loop et données reçues depuis moins de 15 min) : le 07/11, un pilote Medtrum resté dans Loop recevait des
/// données d'une pompe appairée à l'app Medtrum, et Loop se croyait par moments aux commandes.
/// - `pdm` : le PDM (ou l'app Medtrum) pilote. Pompe simulée dans tous les modes ; Loop n'envoie rien à la pompe et
///   ignore les données de son pilote ; un bolus saisi dans Loop est noté comme dose faite au PDM.
/// - `loop` : la pompe est appairée à Loop ; la détection automatique reprend.
public enum PumpPilot: String, Codable, CaseIterable, Sendable, Identifiable {
    case pdm
    case loop

    public var id: String { rawValue }

    /// Valeur absente ou illisible : le PDM pilote (le sens sûr, rien n'est envoyé).
    public static let `default` = PumpPilot.pdm

    public var title: String {
        switch self {
        case .pdm: return "PDM ou app Medtrum"
        case .loop: return "Loop"
        }
    }

    public var summary: String {
        switch self {
        case .pdm:
            return "Pompe simulée dans tous les modes. Loop n'envoie rien à la pompe ; un bolus saisi dans Loop est noté comme fait au PDM."
        case .loop:
            return "La pompe est appairée à Loop : Loop envoie les bolus que tu valides."
        }
    }
}

/// Choix gardé dans les réglages partagés de l'App Group (`loopv4.pumpPilot`), lu à chaque usage : jamais en cache.
public final class PumpPilotStore: @unchecked Sendable {
    public static let key = "loopv4.pumpPilot"
    public static let changedAtKey = "loopv4.pumpPilot.changedAt"
    /// Envoyée (centre de notifications par défaut) après un changement.
    public static let didChange = Notification.Name("LoopV4PumpPilotDidChange")

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    public var pilot: PumpPilot {
        defaults.string(forKey: Self.key).flatMap(PumpPilot.init(rawValue:)) ?? .default
    }

    public var pilotedByPDM: Bool { pilot == .pdm }

    /// Dernier changement de pilote, nil si jamais choisi (PDM par défaut depuis toujours).
    public var changedAt: Date? {
        defaults.object(forKey: Self.changedAtKey) as? Date
    }

    public func set(_ pilot: PumpPilot, now: Date = Date()) {
        defaults.set(pilot.rawValue, forKey: Self.key)
        defaults.set(now, forKey: Self.changedAtKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Pompe pilotée par le PDM : un événement du pilote de pompe de Loop n'est gardé que s'il date d'avant le
    /// passage au PDM (bolus envoyé par Loop juste avant, confirmé après), ou si c'est une reprise (elle clôt une
    /// suspension : Loop compte alors plus d'insuline, jamais moins). Tout le reste décrit mal la vraie pompe.
    public static func keepsDriverEvent(date: Date, isResume: Bool, pilotedByPDM: Bool, changedAt: Date?) -> Bool {
        guard pilotedByPDM else { return true }
        if isResume { return true }
        guard let changedAt else { return false }
        return date < changedAt
    }
}

// MARK: - Algorithme qui pilote la pompe en semi-fermée et fermée

/// Algorithme qui envoie l'insuline quand Loop pilote la pompe en semi-fermée ou fermée (demande du 13/11/2026).
public enum AutomaticAlgorithm: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Boucle fermée d'origine de Loop, avec ses garde-fous.
    case loopOriginal = "loop-origine"
    /// Le fantôme (algorithme sur mesure de la v4).
    // Valeur enregistrée : gardée telle quelle (ancien nom « sur mesure »), sinon le choix déjà fait serait perdu.
    case custom = "sur-mesure"
    /// oref1 (OpenAPS), l'algorithme de Trio, avec sa détection des repas non annoncés.
    case trio = "trio"

    public var id: String { rawValue }

    public static let `default` = AutomaticAlgorithm.loopOriginal

    public var title: String {
        switch self {
        case .loopOriginal: return "Algorithme d'origine de Loop"
        case .custom: return "Algorithme Gluciprote (fantôme)"
        case .trio: return "Algorithme de Trio (oref1)"
        }
    }

    /// Un algorithme n'est choisissable que lorsque son envoi à la pompe est codé et vérifié. Les trois le sont
    /// (15/11/2026) : Loop d'origine ; sur mesure (moteur en mode `.live`, envoi par le chemin de Loop) ; Trio
    /// (`OrefDosing` et `OrefInputs`, vérifiés contre oref0 sur 800 décisions et 400 historiques complets).
    /// Tous passent par les mêmes garde-fous.
    public var isAvailable: Bool { true }

    public var summary: String {
        if !AutomaticBolus.allowed {
            switch self {
            case .loopOriginal:
                return "La boucle éprouvée de Loop : elle ajuste la basale (basales temporaires). Ses corrections te sont proposées (en fermée, automatiques à 210 ou plus). Garde-fous : seuil de sécurité, débit maximal."
            case .custom:
                return "Ton algorithme : Loop ne fait que baisser ou couper la basale ; ses corrections te sont proposées, aucun bolus automatique."
            case .trio:
                return "L'algorithme de Trio (oref1) : il règle la basale à la hausse comme à la baisse. Aucun microbolus automatique : ses corrections te sont proposées. Garde-fous : débit maximal, garde anti-hypo."
            }
        }
        switch self {
        case .loopOriginal:
            return "La boucle fermée éprouvée de Loop : basales temporaires en semi-fermée, bolus de correction automatiques en fermée. Garde-fous : seuil de sécurité, débit et bolus maximaux."
        case .custom:
            return "Ton algorithme : Loop ne fait que baisser ou couper la basale, les bolus viennent de l'algorithme (corrections automatiques, doses au-delà de ses limites à valider). Mêmes garde-fous que les autres : 25 U sur 3 h, garde anti-hypo, bolus maximal."
        case .trio:
            return "L'algorithme de Trio (oref1) : il règle la basale à la hausse comme à la baisse et, en boucle fermée, envoie des microbolus ; il repère aussi les repas non annoncés. En semi-fermée, basale seule. Mêmes garde-fous que les autres : 25 U sur 3 h, garde anti-hypo, glycémie de moins de 5 min pour un bolus, bolus et débit maximaux."
        }
    }
}

/// Choix gardé dans l'App Group (`loopv4.automaticAlgorithm`), lu à chaque usage.
public final class AutomaticAlgorithmStore: @unchecked Sendable {
    public static let key = "loopv4.automaticAlgorithm"
    public static let didChange = Notification.Name("LoopV4AutomaticAlgorithmDidChange")

    private let defaults: UserDefaults

    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) {
        self.defaults = defaults ?? .standard
    }

    /// Algorithme enregistré (d'origine si rien ou valeur inconnue).
    public var algorithm: AutomaticAlgorithm {
        defaults.string(forKey: Self.key).flatMap(AutomaticAlgorithm.init(rawValue:)) ?? .default
    }

    /// Seul un algorithme disponible s'enregistre.
    public func set(_ algorithm: AutomaticAlgorithm) {
        guard algorithm.isAvailable else { return }
        defaults.set(algorithm.rawValue, forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

// MARK: - Règles du fantôme selon le mode

/// Comment le fantôme joue le mode choisi. Les verrous, la nuit, les plafonds et la correction (§ 3 : automatique
/// jusqu'à 5 U par épisode, validation au-delà) sont les mêmes dans tous les modes.
public struct GhostRules: Equatable, Sendable {
    public enum MealDoses: String, Codable, Sendable {
        /// Pré-bolus et fractions donnés (fermée, et référence).
        case automatic
        /// Proposés à André (semi-fermée, § 4 ter) : sans réponse, rien n'est injecté. La simulation les note
        /// « proposés » et ne les compte pas comme donnés.
        case proposed
    }

    public var mode: LoopMode
    public var mealDoses: MealDoses
    /// Corrections automatiques au plus par épisode de 3 h, validation au-delà (§ 3).
    public var correctionAutomaticLimit: Double
    /// Boucle ouverte : le fantôme reste la simulation de référence (boucle fermée seule), comme avant les modes.
    public var isReference: Bool

    public static func rules(for mode: LoopMode) -> GhostRules {
        switch mode {
        case .open:
            return GhostRules(mode: .open, mealDoses: .automatic,
                              correctionAutomaticLimit: CorrectionPolicy.validationLimit, isReference: true)
        case .semiClosed:
            return GhostRules(mode: .semiClosed, mealDoses: .proposed,
                              correctionAutomaticLimit: CorrectionPolicy.validationLimit, isReference: false)
        case .closed:
            return GhostRules(mode: .closed, mealDoses: .automatic,
                              correctionAutomaticLimit: CorrectionPolicy.validationLimit, isReference: false)
        }
    }

    /// Libellé de l'onglet Fantôme.
    public var label: String {
        switch mode {
        case .open: return "Référence : boucle fermée simulée"
        case .semiClosed: return "Semi-fermée (simulation)"
        case .closed: return "Fermée (simulation)"
        }
    }

    /// Explication sous le libellé.
    public var explanation: String {
        switch mode {
        case .open:
            return "Le fantôme raisonne comme s'il était seul : il ignore tes bolus et tes saisies."
        case .semiClosed:
            return "Corrections automatiques jusqu'à 5 U par épisode ; doses de repas seulement proposées (non comptées)."
        case .closed:
            return "Repas repérés et dosés par l'algorithme, corrections automatiques."
        }
    }
}

// MARK: - Bandeau de l'écran principal

/// Ce que l'écran principal de Loop affiche en permanence sous le HUD.
public struct LoopModeBanner: Equatable, Sendable {
    /// « Annuler la déclaration » (coupure déclarée depuis moins de 10 min), nil sinon.
    public var cancelButton: String? = nil
    public var mode: LoopMode
    public var title: String
    /// « Simulation » quand semi-fermée ou fermée ne font que simuler.
    public var badge: String?
    public var lines: [String]
    public var tint: LoopModeTint
    /// Bouton du bandeau : « Couper la basale » ou « Reprendre la basale ».
    public var cutButton: String
    public var cutActive: Bool
    /// Vraie suspension de la pompe (changement de patch, alarme, ou suspension faite ailleurs que par le bouton) :
    /// Loop ne pilote plus rien. Le bouton devient « Reprendre la pompe » (04/12/2026).
    public var pumpSuspended: Bool = false

    public static let pumpSuspendedLine = "Pompe suspendue : Loop ne pilote plus rien"
    public static let resumePumpButton = "Reprendre la pompe"

    public static let pumpSimulatedLine = "Pompe connectée au PDM : Loop ne peut rien lui envoyer, tout est simulé"
    public static let simulationLine = "Aucune insuline envoyée par Loop : l'algorithme joue dans l'onglet Fantôme"

    public static func make(mode: LoopMode, pumpSimulated: Bool, automaticDeliveryAllowed: Bool,
                            cut: BasalCut?, now: Date, timeZone: TimeZone = .current,
                            pumpSuspended: Bool = false) -> LoopModeBanner {
        let simulation = LoopModePolicy.isSimulation(mode, pumpSimulated: pumpSimulated,
                                                     automaticDeliveryAllowed: automaticDeliveryAllowed)
        let delivers = LoopModePolicy.deliversAutomatically(mode, pumpSimulated: pumpSimulated,
                                                            automaticDeliveryAllowed: automaticDeliveryAllowed)
        var lines = delivers ? mode.realDetails : mode.details
        // Rappel de la simulation : la pompe sur le PDM la dit déjà (une seule ligne).
        if pumpSimulated {
            lines.append(pumpSimulatedLine)
        } else if simulation {
            lines.append(simulationLine)
        }
        let active = cut.map { $0.isActive(now: now) } == true
        if let cut, active { lines.append(cut.statusText(now: now, timeZone: timeZone)) }
        // Pompe vraiment suspendue sans coupure de Loop en cours : rien n'est piloté, c'est dit en premier.
        let suspendedAlone = pumpSuspended && !pumpSimulated && !(active && cut?.kind == .pumpCommand)
        if suspendedAlone { lines.insert(pumpSuspendedLine, at: 0) }
        let cutButton = suspendedAlone ? resumePumpButton
            : (active ? "Reprendre la basale" : (pumpSimulated ? "Couper la basale" : "Suspendre la basale"))
        return LoopModeBanner(cancelButton: cut.map { $0.canCancelDeclaration(now: now) } == true
                                ? "Annuler la déclaration" : nil,
                              mode: mode, title: mode.title, badge: simulation ? "Simulation" : nil, lines: lines,
                              tint: mode.tint, cutButton: cutButton,
                              cutActive: active || suspendedAlone, pumpSuspended: suspendedAlone)
    }

    public static let pilotPrefix = "Piloté par : "

    /// Ligne qui dit qui pilote la pompe (algorithme, ou PDM) : elle se touche pour en changer.
    public static func isPilotLine(_ line: String) -> Bool { line.hasPrefix(pilotPrefix) || line == pumpSimulatedLine }

    /// Texte lu par VoiceOver.
    public var accessibilityText: String {
        ([ "Mode de boucle : " + title ] + (badge.map { [$0] } ?? []) + lines).joined(separator: ". ")
    }
}

// MARK: - Coupure de basale

public struct BasalCutDuration: Hashable, Sendable, Identifiable {
    /// nil : jusqu'à reprise.
    public let minutes: Int?

    /// Pas du choix de la durée, et durée la plus longue proposée (au-delà : « jusqu'à reprise »).
    public static let stepMinutes = 15
    public static let maximumMinutes = 240

    /// Durée arrondie au pas de 15 min, entre 15 min et 4 h.
    public static func minutes(_ value: Int) -> BasalCutDuration {
        let steps = (value + stepMinutes / 2) / stepMinutes
        return BasalCutDuration(minutes: min(max(steps, 1) * stepMinutes, maximumMinutes))
    }

    private init(minutes: Int?) {
        self.minutes = minutes
    }

    public static let minutes15 = minutes(15)
    public static let minutes30 = minutes(30)
    public static let hour1 = minutes(60)
    public static let hours2 = minutes(120)
    public static let untilResume = BasalCutDuration(minutes: nil)

    /// Toutes les durées proposées : de 15 min en 15 min jusqu'à 4 h, puis « jusqu'à reprise ».
    public static var allCases: [BasalCutDuration] {
        stride(from: stepMinutes, through: maximumMinutes, by: stepMinutes).map { minutes($0) } + [untilResume]
    }

    public var id: Int { minutes ?? 0 }

    public var seconds: TimeInterval? { minutes.map { TimeInterval($0 * 60) } }

    public var label: String {
        guard let seconds else { return "Jusqu'à reprise" }
        return BasalCutPolicy.durationText(seconds)
    }
}

/// Comment la coupure est prise en compte.
public enum BasalCutKind: String, Codable, Sendable {
    /// Boucle ouverte, pompe simulée : André déclare avoir coupé sur le PDM ; Loop l'enregistre.
    case declaration
    /// Semi-fermée ou fermée, pompe simulée : ordre de couper, que Loop ne peut qu'enregistrer ; à faire aussi sur
    /// le PDM.
    case simulatedOrder
    /// Vraie pompe pilotée par Loop : Loop suspend la pompe (chemin normal de suspension de Loop). Plus créée
    /// depuis le 04/12/2026 (voir `zeroTempBasal`) ; gardée pour reprendre une coupure commencée avant.
    case pumpCommand
    /// Vraie pompe pilotée par Loop (04/12/2026, « Suspendre la basale ») : basale temporaire à 0, reposée par Loop à
    /// chaque boucle jusqu'à la fin. La pompe n'est jamais suspendue : Loop continue de boucler (pas d'alerte « Échec
    /// de Loop »), verrous, prévisions et alertes restent actifs, et la basale programmée reprend seule à la fin.
    case zeroTempBasal

    /// Loop commande la vraie pompe (et ne fait pas que noter une déclaration).
    public var commandsPump: Bool { self == .pumpCommand || self == .zeroTempBasal }
}

/// Une coupure de basale, de son début à sa reprise.
public struct BasalCut: Codable, Equatable, Sendable, Identifiable {
    public enum EndReason: String, Codable, Sendable {
        /// Fin de la durée choisie.
        case planned
        /// « Reprendre la basale » touché.
        case resumed
        /// Coupure DÉCLARÉE « jusqu'à reprise » close d'office au bout de 4 h (dans le doute, la basale est comptée
        /// comme reprise).
        case limit
        /// « Annuler la déclaration » (erreur, dans les 10 min) : la suspension notée est retirée.
        case cancelled
    }

    public var id: UUID
    public var start: Date
    /// nil : jusqu'à reprise.
    public var plannedEnd: Date?
    public var mode: LoopMode
    public var kind: BasalCutKind
    public var pumpSimulated: Bool
    public var end: Date?
    public var endReason: EndReason?
    /// Identifiant de la suspension écrite dans Loop (pompe simulée).
    public var recordIdentifier: String?

    public init(id: UUID = UUID(), start: Date, duration: BasalCutDuration, mode: LoopMode, kind: BasalCutKind,
                pumpSimulated: Bool, recordIdentifier: String? = nil) {
        self.id = id
        self.start = start
        self.plannedEnd = duration.seconds.map { start.addingTimeInterval($0) }
        self.mode = mode
        self.kind = kind
        self.pumpSimulated = pumpSimulated
        self.recordIdentifier = recordIdentifier
    }

    /// Déclarée (pompe simulée) : Loop ne voit pas le PDM, la coupure n'est jamais comptée plus de 4 h.
    public var isDeclared: Bool { !kind.commandsPump }

    /// Fin au plus tard : la fin choisie, ou, pour une coupure déclarée « jusqu'à reprise », début + 4 h.
    public var latestEnd: Date? {
        plannedEnd ?? (isDeclared ? start.addingTimeInterval(BasalCutPolicy.declaredMaxDuration) : nil)
    }

    /// Coupure déclarée « jusqu'à reprise » close d'office à 4 h (pas une durée choisie).
    public var endsAtDeclaredLimit: Bool { plannedEnd == nil && isDeclared }

    /// En cours : pas reprise, et durée choisie (ou limite de 4 h d'une déclaration) pas écoulée.
    public func isActive(now: Date) -> Bool {
        end == nil && (latestEnd.map { now < $0 } ?? true)
    }

    /// Temps restant d'une durée choisie (nil : jusqu'à reprise, ou finie).
    public func remaining(now: Date) -> TimeInterval? {
        guard isActive(now: now), let plannedEnd else { return nil }
        return max(0, plannedEnd.timeIntervalSince(now))
    }

    /// Fin choisie (ou limite de 4 h) passée sans reprise notée : la reprise est à enregistrer à cette heure-là,
    /// y compris au relancement après que l'app a été tuée.
    public func needsAutomaticResume(now: Date) -> Bool {
        end == nil && latestEnd.map { now >= $0 } == true
    }

    /// « Annuler la déclaration » : coupure déclarée en cours depuis moins de 10 min.
    public func canCancelDeclaration(now: Date) -> Bool {
        isDeclared && isActive(now: now) && now.timeIntervalSince(start) < BasalCutPolicy.cancelWindow
    }

    /// « Basale coupée · encore 23 min (jusqu'à 14:35) » ou « Basale coupée depuis 13:10, jusqu'à reprise ».
    public func statusText(now: Date, timeZone: TimeZone = .current) -> String {
        if kind == .zeroTempBasal {
            if let remaining = remaining(now: now), let plannedEnd {
                return "Basale suspendue (à 0) · encore \(BasalCutPolicy.durationText(remaining)) (jusqu'à \(BasalCutPolicy.clock(plannedEnd, timeZone)))"
            }
            return "Basale suspendue (à 0) depuis \(BasalCutPolicy.clock(start, timeZone)), jusqu'à reprise"
        }
        if let remaining = remaining(now: now), let plannedEnd {
            return "Basale coupée · encore \(BasalCutPolicy.durationText(remaining)) (jusqu'à \(BasalCutPolicy.clock(plannedEnd, timeZone)))"
        }
        if endsAtDeclaredLimit, let latestEnd {
            return "Basale coupée depuis \(BasalCutPolicy.clock(start, timeZone)), jusqu'à reprise (comptée jusqu'à \(BasalCutPolicy.clock(latestEnd, timeZone)) au plus)"
        }
        return "Basale coupée depuis \(BasalCutPolicy.clock(start, timeZone)), jusqu'à reprise"
    }
}

public enum BasalCutPolicy {
    /// Couper n'injecte rien : toujours permis, dans tous les modes, même sans envoi automatique.
    public static let deliversInsulin = false

    public static func isAllowed(mode: LoopMode, automaticDeliveryAllowed: Bool) -> Bool { true }

    public static func kind(mode: LoopMode, pumpSimulated: Bool) -> BasalCutKind {
        guard pumpSimulated else { return .zeroTempBasal }
        return mode == .open ? .declaration : .simulatedOrder
    }

    /// Coupure déclarée « jusqu'à reprise » : close d'office au bout de 4 h (décision prudente du 2 novembre,
    /// modifiable par Caroline) : au-delà, Loop compterait sans preuve une basale coupée, donc moins d'insuline.
    public static let declaredMaxDuration: TimeInterval = 4 * 3600
    /// « Annuler la déclaration » possible pendant 10 min (déclaration faite par erreur).
    public static let cancelWindow: TimeInterval = 10 * 60

    /// « Jusqu'à reprise » : rappels de reprise. Vraie pompe : 1, 2, 3, 4 et 6 h. Déclarée : 1, 2 et 3 h, puis la
    /// fin d'office à 4 h.
    public static let untilResumeReminders: [TimeInterval] = [3600, 2 * 3600, 3 * 3600, 4 * 3600, 6 * 3600]

    public static func reminderOffsets(_ kind: BasalCutKind) -> [TimeInterval] {
        kind.commandsPump ? untilResumeReminders : untilResumeReminders.filter { $0 < declaredMaxDuration }
    }

    /// Notification de la fin d'office d'une coupure déclarée « jusqu'à reprise ».
    public static let declaredLimitNotification = (
        title: "Coupure déclarée terminée",
        body: "Coupure déclarée terminée après 4 h : la basale est comptée comme reprise. Si elle est encore coupée sur le PDM, redéclare-la.")

    /// Titre de la feuille de choix de la durée.
    public static func sheetTitle(_ kind: BasalCutKind) -> String {
        switch kind {
        case .declaration: return "J'ai coupé la basale sur le PDM"
        case .zeroTempBasal: return "Suspendre la basale"
        case .simulatedOrder, .pumpCommand: return "Couper la basale"
        }
    }

    public static func sheetMessage(_ kind: BasalCutKind) -> String {
        switch kind {
        case .declaration:
            return "Pour combien de temps ? Loop note la coupure (insuline active et prévision corrigées). Rien n'est envoyé à la pompe."
        case .simulatedOrder:
            return "Pour combien de temps ? Pompe simulée : Loop ne fait que noter la coupure, fais-le aussi sur le PDM."
        case .pumpCommand:
            return "Pour combien de temps ? Loop suspend la pompe, puis reprend la basale à la fin."
        case .zeroTempBasal:
            return "Pour combien de temps ? Loop met la basale à 0 et la maintient à 0 jusqu'à la fin, sans arrêter la pompe : Loop continue de boucler. La basale programmée reprend toute seule à la fin."
        }
    }

    /// Message affiché juste après la coupure.
    public static func startNotice(_ kind: BasalCutKind, duration: BasalCutDuration) -> String {
        let length = duration == .untilResume ? "jusqu'à reprise" : "pour " + duration.label
        switch kind {
        case .declaration:
            return "Coupure notée \(length). Rien n'est envoyé à la pompe."
        case .simulatedOrder:
            return "Pompe simulée : fais-le aussi sur le PDM. Coupure notée \(length)."
        case .pumpCommand:
            return "Basale coupée \(length)."
        case .zeroTempBasal:
            return "Basale à 0 \(length). La pompe tourne et Loop continue de boucler."
        }
    }

    /// Notification de fin de la durée choisie.
    public static func endNotification(_ kind: BasalCutKind) -> (title: String, body: String) {
        switch kind {
        case .declaration, .simulatedOrder:
            return ("Fin de la coupure", "Fin de la coupure : reprends la basale sur le PDM")
        case .pumpCommand:
            return ("Fin de la coupure", "Fin de la coupure : Loop reprend la basale de la pompe")
        case .zeroTempBasal:
            return ("Fin de la suspension", "Fin de la suspension : la basale programmée a repris")
        }
    }

    /// Rappel pendant une coupure « jusqu'à reprise ».
    public static func reminder(_ kind: BasalCutKind, since start: Date, timeZone: TimeZone = .current) -> (title: String, body: String) {
        let where_ = kind.commandsPump ? "" : " Reprends-la sur le PDM, puis"
        let word = kind == .zeroTempBasal ? "suspendue" : "coupée"
        return ("Basale toujours \(word)",
                "Basale \(word) depuis \(clock(start, timeZone)).\(where_) touche « Reprendre la basale » dans Loop.")
    }

    /// Pompe simulée : la suspension est écrite OUVERTE (fin = début), jamais avec une fin future. Une entrée
    /// basale à fin future bloquerait la synchro des événements de la pompe de Loop jusqu'à cette fin (un bolus
    /// passé par Loop sortirait de l'insuline active). Elle est close à la fin choisie par la reprise (minuterie,
    /// ou rattrapage au relancement à l'heure exacte prévue, jamais plus tard).
    public static func openRecordEnd(_ cut: BasalCut) -> Date { cut.start }

    /// Préfixe des suspensions déclarées écrites dans les doses de Loop.
    public static let recordPrefix = "loopv4-coupure-"

    /// Suspension déclarée encore ouverte dans les doses de Loop (fin = début) : faut-il la clore, et à quelle
    /// heure ? Orpheline (pas celle de la coupure en cours du fichier, ou fichier absent ou illisible, donc aucune
    /// coupure en cours connue) : close à min(début + 4 h, maintenant). Celle de la coupure en cours : nil (la
    /// reprise normale s'en charge). Pas une suspension v4 : nil.
    public static func orphanClosingEnd(recordIdentifier: String, recordStart: Date, current: BasalCut?,
                                        now: Date) -> Date? {
        guard recordIdentifier.hasPrefix(recordPrefix) else { return nil }
        if let current, current.end == nil, current.recordIdentifier == recordIdentifier { return nil }
        return max(recordStart, min(recordStart.addingTimeInterval(declaredMaxDuration), now))
    }

    /// Fin enregistrée d'une coupure reprise à `now` : jamais après la fin prévue (Loop endormi à l'heure prévue :
    /// la coupure n'est pas allongée, dans le sens de plus d'insuline comptée), jamais avant le début.
    public static func recordedEnd(_ cut: BasalCut, resumedAt now: Date) -> Date {
        max(cut.start, min(now, cut.latestEnd ?? now))
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = max(1, SafeNumbers.int((seconds / 60).rounded(.up)) ?? 1)
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m < 10 ? "0" : "")\(m)"
    }

    static func clock(_ date: Date, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

/// `<App Group>/Library/Application Support/LoopV4/basal-cuts.json` : coupures, 60 jours et 500 au plus.
/// Une seule coupure en cours à la fois. Fichier illisible : mis de côté, aucune coupure connue.
public final class BasalCutStore: @unchecked Sendable {
    static let retentionDays = 60.0
    static let maxCuts = 500

    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("basal-cuts.json")
    }

    public let fileURL: URL
    private let lock = NSLock()
    public private(set) var lastSaveError: Error?

    public init(fileURL: URL = BasalCutStore.defaultURL) {
        self.fileURL = fileURL
    }

    public var cuts: [BasalCut] { lock.withLock { read() } }

    /// Coupure pas encore reprise (même si sa durée est écoulée : sa reprise reste à noter).
    public var current: BasalCut? { cuts.last { $0.end == nil } }

    /// Ajoute une coupure ; refusée si une autre n'est pas reprise.
    @discardableResult
    public func start(_ cut: BasalCut) -> Bool {
        lock.withLock {
            var all = read()
            guard !all.contains(where: { $0.end == nil }) else { return false }
            all.append(cut)
            return write(all, now: cut.start)
        }
    }

    /// Note la reprise (fin enregistrée bornée par `BasalCutPolicy.recordedEnd`). Renvoie la coupure finie.
    @discardableResult
    public func finish(id: UUID, at now: Date, reason: BasalCut.EndReason) -> BasalCut? {
        lock.withLock {
            var all = read()
            guard let i = all.firstIndex(where: { $0.id == id && $0.end == nil }) else { return nil }
            all[i].end = BasalCutPolicy.recordedEnd(all[i], resumedAt: now)
            all[i].endReason = reason
            return write(all, now: now) ? all[i] : nil
        }
    }

    /// Change l'identifiant de l'enregistrement dans Loop (suspension réécrite à la reprise).
    public func setRecordIdentifier(_ identifier: String?, for id: UUID) {
        lock.withLock {
            var all = read()
            guard let i = all.firstIndex(where: { $0.id == id }) else { return }
            all[i].recordIdentifier = identifier
            _ = write(all, now: all[i].end ?? all[i].start)
        }
    }

    private func read() -> [BasalCut] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([BasalCut].self, from: data)) ?? []
    }

    private func write(_ cuts: [BasalCut], now: Date) -> Bool {
        var kept = cuts.filter { $0.end == nil || $0.start >= now.addingTimeInterval(-Self.retentionDays * 86_400) }
        if kept.count > Self.maxCuts { kept.removeFirst(kept.count - Self.maxCuts) }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: fileURL), (try? JSONDecoder().decode([BasalCut].self, from: data)) == nil {
                // Jamais écraser un fichier qu'on n'a pas su lire.
                let aside = fileURL.deletingPathExtension().appendingPathExtension("illisible-\(UUID().uuidString).json")
                try? data.write(to: aside, options: .withoutOverwriting)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(kept).write(to: fileURL, options: .atomic)
            lastSaveError = nil
            return true
        } catch {
            lastSaveError = error
            return false
        }
    }
}
