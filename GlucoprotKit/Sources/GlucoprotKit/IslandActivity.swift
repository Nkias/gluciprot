import Foundation

/// Niveau de glycémie affiché par l'îlot dynamique (détermine la couleur).
/// Fichier en Foundation seul : il sera aussi compilé dans l'extension widget.
enum IslandLevel: String, Codable {
    case low        // hypoglycémie
    case inRange    // dans la cible
    case aboveRange // au-dessus de la cible
    case high       // hyperglycémie
    case stale      // mesure trop ancienne
}

/// Forme de l'îlot : discrète en temps normal, détaillée lors d'un événement.
/// `calories` : îlot sans glycémie (« Mes îlots » : brûlé | mangé, protéines | mangé…), les deux briques en grand.
/// Le nom vient de l'îlot des calories, le premier îlot sans glycémie ; il est gardé pour les activités en cours.
enum IslandForm: String, Codable {
    case normal, event, calories
}

/// Ce qui a bougé depuis la mise à jour précédente de l'îlot des calories (sert à l'animation).
enum IslandCaloriesChange: String, Codable {
    case burned, eaten, both

    var burnedMoved: Bool { self != .eaten }
    var eatenMoved: Bool { self != .burned }
}

/// Donnée affichée à côté de la glycémie : pouls récent, sinon calories actives.
enum IslandSide: Codable, Hashable {
    case heart(Int)
    case kcal(Int)
}

// MARK: - Briques de « Mes îlots »

/// Donnée affichée d'un côté de l'îlot replié. L'ordre est celui des choix dans les réglages.
enum IslandBrick: String, Codable, CaseIterable, Hashable {
    case glucose, pulse, burned, eaten, insulin, nextMeal, protein
    /// À tour de rôle (`IslandRotation`) : pouls, mangé, brûlé, insuline active, protéines, prochain repas.
    case rotation

    /// Intitulé court, au-dessus du chiffre dans les vues dépliées.
    var title: String {
        switch self {
        case .glucose: "Glycémie"
        case .pulse: "Pouls"
        case .burned: "Brûlé"
        case .eaten: "Mangé"
        case .insulin: "Insuline active"
        case .nextMeal: "Prochain repas"
        case .protein: "Protéines"
        case .rotation: "En alternance"
        }
    }

    /// Libellé des choix « À gauche » et « À droite ».
    var label: String {
        switch self {
        case .glucose: "Glycémie"
        case .pulse: "Pouls ou variation"
        case .burned: "Calories brûlées"
        case .eaten: "Calories mangées"
        case .insulin: "Insuline active"
        case .nextMeal: "Prochain repas"
        case .protein: "Protéines"
        case .rotation: "En alternance"
        }
    }

    /// Sans suivi du diabète, ni glycémie ni insuline (le pouls reste, sans repli sur la variation).
    func isAvailable(tracksGlucose: Bool) -> Bool {
        tracksGlucose || (self != .glucose && self != .insulin)
    }
}

/// Icône posée devant un chiffre de l'îlot : un symbole SF ou un émoji, la même dans l'app et dans l'extension.
enum IslandIcon: String, Codable, Hashable {
    case blood, heart, trendUp, trendDown, trendFlat, flame, bowl, syringe, plate, meat

    /// Symbole SF, nil pour un émoji.
    var symbol: String? {
        switch self {
        case .heart: "waveform.path.ecg"
        case .trendUp: "chart.line.uptrend.xyaxis"
        case .trendDown: "chart.line.downtrend.xyaxis"
        case .trendFlat: "chart.line.flattrend.xyaxis"
        case .flame: "flame.fill"
        default: nil
        }
    }

    /// Émoji, nil pour un symbole SF (aucun symbole SF n'existe pour un bol, une seringue en émoji, etc.).
    var emoji: String? {
        switch self {
        case .blood: "🩸"
        case .bowl: "🍜"
        case .syringe: "💉"
        case .plate: "🍽️"
        case .meat: "🥩"
        default: nil
        }
    }

    /// Animation jouée par l'icône quand sa valeur change.
    var motion: IslandMotionKind {
        switch self {
        case .blood: .glucose
        case .heart: .pulse
        case .trendUp, .trendDown, .trendFlat: .variation
        case .flame: .burned
        case .bowl: .eaten
        case .syringe: .insulin
        case .plate: .meal
        case .meat: .protein
        }
    }

    /// Courbe de la variation selon son signe : « +8 » monte, « −2 » descend, « 0 » (ou vide) reste à plat.
    static func trend(for deltaText: String) -> IslandIcon {
        if deltaText.hasPrefix("+") { return .trendUp }
        if deltaText.hasPrefix("−") || deltaText.hasPrefix("-") { return .trendDown }
        return .trendFlat
    }
}

/// Couleur du chiffre d'une brique.
enum IslandTint: String, Codable, Hashable {
    /// Couleur de la plage de glycémie (grise si la mesure est périmée).
    case glucose
    /// Blanc (gris si périmé).
    case plain
    /// Bleu du prochain repas.
    case meal
}

/// Brique prête à afficher : valeur déjà formatée, icône et couleur.
struct IslandTile: Codable, Hashable {
    var brick: IslandBrick
    var icon: IslandIcon
    /// « 130 → », « 72 », « −2 », « 1 840 », « 2,1 U », « Dîner 19:45 », « 42/65 g » ; « — » sans donnée.
    var text: String
    /// Version raccourcie pour la forme minimale (« 130→ », « 19:45 »), nil : `text`.
    var short: String? = nil
    var tint: IslandTint
    /// Brique « En alternance » : place dans le tour (« 2/6 »), nil sinon. Sert aux points sous la brique
    /// et à l'animation de chaque relais.
    var cycle: String? = nil
}

#if canImport(ActivityKit)
import ActivityKit
import AppIntents

/// Attributs de l'activité en direct : tout est dans l'état, rien de fixe.
struct IslandAttributes: ActivityAttributes {
    /// Contenu affiché, gardé petit (limite d'ActivityKit : 4 Ko).
    struct ContentState: Codable, Hashable {
        var form: IslandForm
        /// Valeur dans l'unité de l'utilisateur (« 152 », « 11,4 »), « — » sans mesure.
        var glucoseText: String
        var unitText: String
        /// ↑ ↗ → ↘ ↓, ou vide si la pente est inconnue.
        var arrow: String
        /// Variation sur ~15 min avec signe (« +8 », « −0,4 »), ou vide.
        var deltaText: String
        var level: IslandLevel
        var measuredAt: Date?
        var side: IslandSide?
        /// « 2,1 U », nil sans insuline active.
        var insulinText: String?
        /// Libellé du prochain repas (« Dîner ») et son heure, affichée en heure fixe (« Dîner 19:45 »).
        var nextMealName: String?
        var nextMealAt: Date?
        /// Glycémies du capteur en mg/dL, ordre chronologique, une par tranche de 5 min (forme événement seulement).
        var curve: [Double]
        /// Durée couverte par `curve` : 180 en forme événement, 0 sinon.
        var curveMinutes: Int
        /// Bornes de la cible en mg/dL, pour la bande de la courbe.
        var rangeLow: Double
        var rangeHigh: Double
        /// Forme calories seulement (nil sinon). En forme calories, les champs de glycémie sont neutres
        /// et `measuredAt` donne l'heure de la mise à jour.
        /// Calories brûlées depuis minuit (nil sans Santé ni profil complet) et mangées.
        var burnedKcal: Int? = nil
        var eatenKcal: Int? = nil
        /// Écart mangé − brûlé (« −320 kcal ») et son poids équivalent (« ≈ −0,04 kg »).
        var balanceText: String? = nil
        var kgText: String? = nil
        var changed: IslandCaloriesChange? = nil
        /// Icônes dont la valeur a changé depuis la mise à jour précédente, une lettre chacune
        /// (`IslandMotionKind`, « gp » : glycémie et pouls) ; nil si rien n'a bougé. Sert seulement à l'animation.
        var moved: String? = nil
        /// « Mes îlots » : briques de l'îlot affiché (seulement les deux, pour rester petit).
        /// nil dans une activité lancée par une version précédente : voir `leftTile` et `rightTile`.
        var left: IslandTile? = nil
        var right: IslandTile? = nil
        /// Reste de l'objectif de protéines (« Encore 23 g », « Objectif atteint »), îlot avec les protéines.
        var proteinText: String? = nil
        /// Un autre îlot est disponible : le bouton « Suivant » est affiché.
        var canSwitch: Bool? = nil

        /// Brique de gauche, reconstruite pour une activité d'une version précédente.
        var leftTile: IslandTile {
            if let left { return left }
            if form == .calories { return IslandTile(brick: .burned, icon: .flame, text: Self.kcal(burnedKcal), tint: .plain) }
            return IslandTile(brick: .glucose, icon: .blood, text: arrow.isEmpty ? glucoseText : "\(glucoseText) \(arrow)",
                              short: glucoseText + arrow, tint: .glucose)
        }

        /// Brique de droite, reconstruite pour une activité d'une version précédente.
        var rightTile: IslandTile {
            if let right { return right }
            if form == .calories { return IslandTile(brick: .eaten, icon: .bowl, text: Self.kcal(eatenKcal), tint: .plain) }
            if case .heart(let bpm) = side { return IslandTile(brick: .pulse, icon: .heart, text: "\(bpm)", tint: .plain) }
            return IslandTile(brick: .pulse, icon: IslandIcon.trend(for: deltaText),
                              text: deltaText.isEmpty ? "—" : deltaText, tint: .plain)
        }

        /// L'îlot affiché contient la glycémie.
        var showsGlucose: Bool { leftTile.brick == .glucose || rightTile.brick == .glucose }

        /// Brique présente dans l'îlot affiché.
        func has(_ brick: IslandBrick) -> Bool { leftTile.brick == brick || rightTile.brick == brick }

        /// L'icône `kind` s'anime à cette mise à jour : sa valeur a changé, ou la mémoire des calories le dit
        /// (activité d'une version précédente, îlot relancé).
        func moves(_ kind: IslandMotionKind) -> Bool {
            if kind.isIn(moved) { return true }
            switch kind {
            case .burned: return changed?.burnedMoved ?? false
            case .eaten: return changed?.eatenMoved ?? false
            default: return false
            }
        }

        /// Identité de l'icône `kind` dans la vue (`IslandMotionIcon`) : sa valeur et la place de l'alternance.
        /// Elle ne change que si l'icône doit pouvoir s'animer ; une mise à jour sans rien de nouveau la garde.
        func motionKey(_ kind: IslandMotionKind) -> String {
            [motionValue(kind) ?? "", left?.cycle ?? "", right?.cycle ?? ""].joined(separator: "|")
        }

        /// Ce que montre l'icône `kind` à côté d'elle, nil si l'îlot ne la montre pas.
        func motionValue(_ kind: IslandMotionKind) -> String? {
            let tiles = [leftTile, rightTile]
            let tileText = tiles.first { $0.icon.motion == kind }?.text
            switch kind {
            case .glucose:
                return form == .calories ? tileText : glucoseText + arrow
            case .pulse:
                if case .heart(let bpm) = side { return "\(bpm)" }
                return tileText
            case .variation:
                if form != .calories, !deltaText.isEmpty { return deltaText }
                return tileText
            case .burned:
                if let burnedKcal { return "\(burnedKcal)" }
                if case .kcal(let kcal) = side { return "\(kcal)" }
                return tileText
            case .eaten:
                return eatenKcal.map { "\($0)" } ?? tileText
            case .insulin:
                return insulinText ?? tileText
            case .meal:
                if let nextMealName, let nextMealAt { return "\(nextMealName) \(nextMealAt.timeIntervalSinceReferenceDate)" }
                return tileText
            case .protein:
                return [tileText, proteinText].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
            }
        }

        /// « 1 840 », « — » sans chiffre.
        static func kcal(_ value: Int?) -> String {
            value.map { $0.formatted(.number.locale(Locale(identifier: "fr_FR"))) } ?? "—"
        }
    }
}

/// Ce qui a bougé d'une mise à jour de l'îlot à la suivante (fonction pure, testée).
enum IslandMotion {
    /// Lettres des icônes dont la valeur a changé ; nil sans mise à jour précédente.
    /// Une valeur qui apparaît ou disparaît (montre remise, autre îlot) ne compte pas : l'icône arrive ou s'en va.
    /// Une mise à jour où rien de ce que montrent les icônes n'a changé garde les lettres de la précédente : iOS
    /// fusionne des mises à jour rapprochées (boucle, pompe, glycémie) et ne montre que la dernière, qui doit donc
    /// encore porter l'animation. L'identité des icônes (`motionKey`) n'a pas changé : rien ne se rejoue.
    static func moved(from previous: IslandAttributes.ContentState?, to current: IslandAttributes.ContentState) -> String? {
        guard let previous else { return nil }
        if IslandMotionKind.allCases.allSatisfy({ previous.motionKey($0) == current.motionKey($0) }) {
            return previous.moved
        }
        var kinds = IslandMotionKind.allCases.filter { kind in
            guard let before = previous.motionValue(kind), let after = current.motionValue(kind) else { return false }
            return before != after
        }
        // Relais de l'alternance : la goutte et la nouvelle icône s'animent ensemble, même sans nouvelle valeur.
        for (before, after) in [(previous.left, current.left), (previous.right, current.right)] {
            guard let old = before?.cycle, let new = after?.cycle, old != new, let after else { continue }
            kinds += [.glucose, after.icon.motion]
        }
        return IslandMotionKind.letters(kinds)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Bouton « Suivant » de l'îlot : passe à l'îlot suivant de « Mes îlots ».
/// Compilé aussi dans l'extension (qui ne fait que l'afficher) ; iOS l'exécute dans l'app, où
/// `IslandIntentHandler.next` est posé au lancement. Ailleurs (extension, Loop), le gestionnaire est nil : rien ne se passe.
@available(iOS 17.0, *)
struct NextIslandIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Îlot suivant"
    static var description = IntentDescription("Affiche l'îlot suivant de « Mes îlots ».")
    /// Ni dans Raccourcis ni dans Spotlight : ce bouton n'a de sens que dans l'îlot.
    static var isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        await IslandIntentHandler.next?()
        return .result()
    }
}

/// Point d'entrée du bouton « Suivant », posé par l'app seule (`GlucoprotApp`).
enum IslandIntentHandler {
    @MainActor static var next: (@MainActor () async -> Void)?
}
#endif
