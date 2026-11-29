import Foundation

/// Un îlot de « Mes îlots » : une brique à gauche, une à droite.
struct IslandLayout: Codable, Hashable, Identifiable {
    var id = UUID()
    var left: IslandBrick
    var right: IslandBrick

    init(id: UUID = UUID(), _ left: IslandBrick, _ right: IslandBrick) {
        self.id = id
        self.left = left
        self.right = right
    }

    /// Lecture tolérante : sans identifiant (sauvegarde écrite à la main), un nouveau est créé.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        left = try container.decode(IslandBrick.self, forKey: .left)
        right = try container.decode(IslandBrick.self, forKey: .right)
    }

    var bricks: [IslandBrick] { [left, right] }
    var showsGlucose: Bool { left == .glucose || right == .glucose }

    func contains(_ brick: IslandBrick) -> Bool { left == brick || right == brick }

    /// L'îlot peut montrer `brick`, directement ou à tour de rôle : ses données doivent être lues.
    func needs(_ brick: IslandBrick) -> Bool {
        contains(brick) || (contains(.rotation) && IslandRotation.order.contains(brick))
    }

    /// Nom de l'îlot (lecteur d'écran) : « Glycémie + rotation », « Glycémie, Pouls ou variation »…
    var name: String {
        if left == .glucose && right == .rotation { return "Glycémie + rotation" }
        return "\(left.label), \(right.label)"
    }

    /// Les deux briques existent sur cet iPhone.
    func isAvailable(tracksGlucose: Bool) -> Bool {
        left.isAvailable(tracksGlucose: tracksGlucose) && right.isAvailable(tracksGlucose: tracksGlucose)
    }
}

/// Brique « En alternance » : à droite de la glycémie, les autres infos à tour de rôle, 3 min 30 chacune.
/// Le créneau se calcule sur l'heure (depuis minuit) : l'îlot change de brique à la mise à jour suivante,
/// sans minuterie, et deux mises à jour du même créneau montrent la même brique.
enum IslandRotation {
    static let period: TimeInterval = 210
    /// Ordre du tour (le pouls se replie sur la variation sans montre récente).
    static let order: [IslandBrick] = [.pulse, .eaten, .burned, .insulin, .protein, .nextMeal]

    /// Briques du tour sur cet iPhone (sans suivi du diabète, pas d'insuline).
    static func bricks(tracksGlucose: Bool) -> [IslandBrick] {
        order.filter { $0.isAvailable(tracksGlucose: tracksGlucose) }
    }

    /// Brique affichée à `now`, sa place (à partir de 0) et la longueur du tour.
    static func current(at now: Date, tracksGlucose: Bool, calendar: Calendar = .current)
        -> (brick: IslandBrick, position: Int, count: Int) {
        let bricks = bricks(tracksGlucose: tracksGlucose)
        let position = slot(at: now, calendar: calendar) % bricks.count
        return (bricks[position], position, bricks.count)
    }

    /// Début du créneau suivant (la brique change à ce moment-là).
    static func nextChange(after now: Date, calendar: Calendar = .current) -> Date {
        let midnight = calendar.startOfDay(for: now)
        let next = midnight.addingTimeInterval(Double(slot(at: now, calendar: calendar) + 1) * period)
        // Le dernier créneau de la journée s'arrête à minuit, où le tour recommence.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: midnight) ?? next
        return min(next, tomorrow)
    }

    /// Numéro du créneau de 3 min 30 depuis minuit.
    private static func slot(at now: Date, calendar: Calendar) -> Int {
        max(Int(now.timeIntervalSince(calendar.startOfDay(for: now)) / period), 0)
    }
}

/// Choix de l'îlot affiché parmi « Mes îlots ».
enum IslandLayouts {
    /// Les 6 îlots de départ (maquette du 31/10). Le 1 reproduit l'îlot glycémie d'avant « Mes îlots »,
    /// le 2 l'îlot des calories.
    static var defaults: [IslandLayout] {
        [
            IslandLayout(.glucose, .pulse),
            IslandLayout(.burned, .eaten),
            IslandLayout(.glucose, .insulin),
            IslandLayout(.glucose, .nextMeal),
            IslandLayout(.protein, .eaten),
            IslandLayout(.pulse, .burned),
        ]
    }

    /// Positions des îlots proposés sur cet iPhone (les autres sont masqués de la liste).
    static func availableIndices(_ layouts: [IslandLayout], tracksGlucose: Bool) -> [Int] {
        layouts.indices.filter { layouts[$0].isAvailable(tracksGlucose: tracksGlucose) }
    }

    /// Position de l'îlot affiché : celui du réglage s'il existe et est disponible, sinon le premier disponible
    /// (avec les îlots de départ : le 1 avec suivi du diabète, le 2 sans). Nil si aucun n'est disponible.
    static func currentIndex(_ layouts: [IslandLayout], index: Int?, tracksGlucose: Bool) -> Int? {
        let available = availableIndices(layouts, tracksGlucose: tracksGlucose)
        if let index, available.contains(index) { return index }
        return available.first
    }

    /// « Suivant » : îlot disponible après l'îlot affiché, en boucle. Nil si aucun n'est disponible.
    static func nextIndex(_ layouts: [IslandLayout], index: Int?, tracksGlucose: Bool) -> Int? {
        let available = availableIndices(layouts, tracksGlucose: tracksGlucose)
        guard let current = currentIndex(layouts, index: index, tracksGlucose: tracksGlucose),
              let position = available.firstIndex(of: current) else { return nil }
        return available[(position + 1) % available.count]
    }

    /// Îlot affiché, avec repli sur glycémie | pouls (ou brûlé | mangé sans suivi) si la liste n'en propose aucun.
    static func current(_ settings: Settings) -> IslandLayout {
        let layouts = settings.islandLayouts
        if let index = currentIndex(layouts, index: settings.islandLayoutIndex, tracksGlucose: settings.tracksGlucose) {
            return layouts[index]
        }
        return settings.tracksGlucose ? IslandLayout(.glucose, .pulse) : IslandLayout(.burned, .eaten)
    }

    /// Plus d'un îlot disponible : le bouton « Suivant » a un sens.
    static func canSwitch(_ settings: Settings) -> Bool {
        availableIndices(settings.islandLayouts, tracksGlucose: settings.tracksGlucose).count > 1
    }
}

extension Settings {
    /// Passe à l'îlot suivant de « Mes îlots » (bouton « Suivant »).
    mutating func showNextIsland() {
        if let next = IslandLayouts.nextIndex(islandLayouts, index: islandLayoutIndex, tracksGlucose: tracksGlucose) {
            islandLayoutIndex = next
        }
    }

    /// Îlots proposés sur cet iPhone, dans l'ordre de la liste des réglages.
    var visibleIslandLayouts: [IslandLayout] {
        IslandLayouts.availableIndices(islandLayouts, tracksGlucose: tracksGlucose).map { islandLayouts[$0] }
    }

    /// Réordonne la liste affichée (positions parmi les îlots proposés) ; les îlots masqués gardent leur place
    /// et l'îlot affiché reste le même.
    mutating func moveIslands(fromOffsets: IndexSet, toOffset: Int) {
        let shownID = IslandLayouts.current(self).id
        let slots = IslandLayouts.availableIndices(islandLayouts, tracksGlucose: tracksGlucose)
        var shown = visibleIslandLayouts
        let moving = fromOffsets.filter { $0 < shown.count }.map { shown[$0] }
        for offset in fromOffsets.sorted(by: >) where offset < shown.count { shown.remove(at: offset) }
        let target = min(toOffset - fromOffsets.filter { $0 < toOffset }.count, shown.count)
        shown.insert(contentsOf: moving, at: max(target, 0))
        for (slot, layout) in zip(slots, shown) { islandLayouts[slot] = layout }
        reselectIsland(shownID)
    }

    /// Supprime des îlots de la liste affichée ; il en reste toujours un au moins.
    mutating func deleteIslands(atOffsets offsets: IndexSet) {
        let shown = visibleIslandLayouts
        let ids = Set(offsets.filter { $0 < shown.count }.map { shown[$0].id })
        guard shown.count - ids.count >= 1 else { return }
        let shownID = IslandLayouts.current(self).id
        islandLayouts.removeAll { ids.contains($0.id) }
        // L'îlot affiché supprimé : retour au point de départ (le premier proposé).
        if ids.contains(shownID) { islandLayoutIndex = nil } else { reselectIsland(shownID) }
    }

    /// Ajoute un îlot en fin de liste et l'affiche.
    mutating func addIsland(_ layout: IslandLayout) {
        islandLayouts.append(layout)
        islandLayoutIndex = islandLayouts.count - 1
    }

    /// Affiche l'îlot de cet identifiant.
    mutating func showIsland(_ id: UUID) {
        reselectIsland(id)
    }

    private mutating func reselectIsland(_ id: UUID) {
        if let index = islandLayouts.firstIndex(where: { $0.id == id }) { islandLayoutIndex = index }
    }
}
