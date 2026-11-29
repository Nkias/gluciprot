import Foundation
import Observation

/// Onglet affiché, menu ☰ et écran ouvert depuis le menu (interface v5).
@Observable
final class AppNavigation {
    enum Tab: Hashable {
        case meal, prepare, day, trends, foods, advice, analysis, settings, trio
        /// Archive des repas et rendez-vous (menu ☰), jamais dans la barre.
        case mealHistory, careAgenda
        /// Onglet de Loop, seulement quand Glucoprot est intégré à Loop.
        case loop
    }

    /// Onglet de la barre affiché. Repas est l'accueil. Changer d'onglet ferme le menu et l'écran du menu.
    var tab = Tab.meal {
        didSet {
            isMenuOpen = false
            menuScreen = nil
            tabRequests += 1
        }
    }
    /// Chaque demande d'onglet, même celui déjà affiché : Loop suit ce compteur pour fermer l'écran du menu.
    /// (`@Observable` ne prévient pas quand on réaffecte la même valeur à `tab`.)
    private(set) var tabRequests = 0
    /// Premier repas du moment touché dans l'écran Repas : Journée défile jusqu'à lui, puis remet nil.
    var focusedMeal: Meal.ID?

    /// Plat validé dans l'onglet Conseils ou repas préparé (onglet Préparer), repris par l'écran Repas
    /// pour la glycémie et le bolus.
    var pendingMeal: PendingMeal?

    /// Menu ☰ ouvert (panneau glissé depuis la gauche).
    var isMenuOpen = false
    /// Écran ouvert depuis le menu, en plein écran avec une flèche de retour ; nil : l'onglet de la barre.
    var menuScreen: MenuScreen?

    func sendToMeal(_ meal: PendingMeal) {
        pendingMeal = meal
        tab = .meal
    }

    /// Bascule sur Journée, sur la section des repas de ce moment.
    func showInDay(_ meal: Meal) {
        focusedMeal = meal.id
        tab = .day
    }

    /// Ouvre un écran du menu et referme le panneau.
    func open(_ screen: MenuScreen) {
        isMenuOpen = false
        menuScreen = screen
    }

    /// Flèche de retour d'un écran du menu : on revient à l'onglet d'où l'on venait.
    func closeMenuScreen() {
        menuScreen = nil
    }

    // MARK: Barre et menu

    /// Les cinq boutons fixes en bas. 5 au plus : au-delà, iOS ajoute son propre onglet « Plus ».
    /// Dans Loop (demande du 15/11/2026) : Prévision prend la place d'Aliments, qui passe dans le menu ☰ (MANGER).
    /// Suivi du diabète coupé (`showsLoop` faux) : pas de Prévision, Aliments reste dans la barre.
    static func barTabs(inLoop: Bool, showsLoop: Bool = true) -> [Tab] {
        guard inLoop else { return [.meal, .prepare, .day, .foods, .trends] }
        return [.meal, .loop, .prepare, .day, showsLoop ? .trio : .foods]
    }

    /// Écrans du menu ☰, rangés par thème. Suivi est dans la barre de Gluciprote seule, dans le menu de Loop ;
    /// Log et Fantôme n'existent que dans Loop.
    /// `showsLoop` faux (dans Loop, suivi du diabète coupé) : ni Prévision, ni Log, ni Fantôme.
    /// `careAgenda` : module « Rendez-vous et prises de sang » connecté ; c'est son seul point de branchement.
    static func menuSections(inLoop: Bool, showsLoop: Bool = true,
                             careAgenda: Bool = AppModule.careAgenda.isConnected) -> [MenuSection] {
        // Dans Loop avec le suivi du diabète : Prévision est dans la barre, Aliments dans le menu, au-dessus de Conseils.
        // RDVs juste sous Suivi (demande du 18/11/2026) ; en tête dans Gluciprote seule, où Suivi est dans la barre.
        let agenda: [MenuScreen] = careAgenda ? [.careAgenda] : []
        let follow: [MenuScreen] = !inLoop ? agenda + [.analysis, .trio] : [.trends] + agenda + [.analysis]
        var sections = [
            MenuSection(title: "SUIVRE", items: follow),
            // Sans la section INSULINE, l'archive des repas reste accessible ici.
            MenuSection(title: "MANGER", items: inLoop && showsLoop ? [.foods, .advice] : [.advice, .mealHistory]),
        ]
        // Historique des repas rangé sous INSULINE (demande du 18/11/2026) : glycémie, glucides et bolus s'y lisent ensemble.
        if inLoop && showsLoop { sections.append(MenuSection(title: "INSULINE", items: [.insulinLog, .ghost, .mealHistory])) }
        sections.append(MenuSection(title: "RÉGLAGES", items: [.settings]))
        return sections
    }
}

/// Écran rangé dans le menu ☰.
public enum MenuScreen: String, Identifiable, CaseIterable, Sendable {
    case trends, analysis, trio, foods, advice, settings
    /// Repas de plus de 6 jours et export de l'historique.
    case mealHistory
    /// Module « Rendez-vous et prises de sang ».
    case careAgenda
    /// Écrans de Loop (journal de l'insuline, simulation), affichés par Loop lui-même.
    case insulinLog, ghost

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .trends: "Suivi"
        case .analysis: "Analyse"
        case .trio: "Prévision"
        case .foods: "Aliments"
        case .advice: "Conseils"
        case .settings: "Configuration"
        case .mealHistory: "Historique des repas"
        case .careAgenda: "RDVs"
        case .insulinLog: "Log"
        case .ghost: "Fantôme"
        }
    }

    /// Précision sous le titre, pour savoir ce qu'on va trouver.
    public var detail: String {
        switch self {
        case .trends: "Courbes"
        case .analysis: "Bilan des repas"
        case .trio: "Loop, Trio, comparaison"
        case .foods: "Ta base d'aliments"
        case .advice: "Plats et portions"
        case .settings: "Réglages"
        case .mealHistory: "Archives et export"
        case .careAgenda: "Rendez-vous et prises de sang"
        case .insulinLog: "Chaque bolus et chaque basale"
        case .ghost: "Simulation, rien n'est injecté"
        }
    }

    public var symbol: String {
        switch self {
        case .trends: "chart.xyaxis.line"
        case .analysis: "chart.bar.doc.horizontal"
        case .trio: "chart.line.uptrend.xyaxis"
        case .foods: "list.bullet"
        case .advice: "scalemass.fill"
        case .settings: "gearshape"
        case .mealHistory: "clock.arrow.circlepath"
        case .careAgenda: "calendar.badge.clock"
        case .insulinLog: "list.bullet.rectangle"
        case .ghost: "eye"
        }
    }

    /// Écran Gluciprote correspondant ; nil pour les écrans de Loop.
    var tab: AppNavigation.Tab? {
        switch self {
        case .trends: .trends
        case .analysis: .analysis
        case .trio: .trio
        case .foods: .foods
        case .advice: .advice
        case .settings: .settings
        case .mealHistory: .mealHistory
        case .careAgenda: .careAgenda
        case .insulinLog, .ghost: nil
        }
    }
}

/// Thème du menu ☰ : titre en petites majuscules, puis ses écrans.
public struct MenuSection: Identifiable, Equatable, Sendable {
    public let title: String
    public let items: [MenuScreen]
    public var id: String { title }
}

/// Repas préparé ailleurs (onglet Conseils, onglet Préparer), à finir dans l'écran Repas.
struct PendingMeal: Equatable {
    struct Line: Equatable {
        var food: Food
        var quantity: Double
        var mode: QuantityMode
    }

    var moment: MealMoment
    var lines: [Line]
    /// Brouillon de l'onglet Préparer : effacé quand le repas est enregistré, pas avant.
    var draftID: UUID?
}
