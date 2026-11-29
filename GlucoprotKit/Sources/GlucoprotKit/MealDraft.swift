import Foundation

/// Repas préparé à l'avance dans l'onglet Préparer (à 10 h pour midi, par exemple). Rien n'est envoyé
/// ni compté tant qu'il n'est pas validé : il n'entre ni dans les repas, ni dans Loop, ni dans Santé.
/// Il peut être prévu pour le lendemain (préparé la veille). Non validé, il s'efface à 3 h du matin
/// après son jour prévu (les dîners tardifs restent utilisables).
struct MealDraft: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String?
    var moment: MealMoment
    var entries: [MealTemplate.Entry]
    var createdAt: Date
    /// Début du jour prévu ; nil (brouillons d'avant le 02/11/2026) : le jour de la création.
    var day: Date?

    /// Premier 3 h 00 strictement après la création.
    static func expiry(of createdAt: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: createdAt, matching: DateComponents(hour: 3, minute: 0, second: 0),
                          matchingPolicy: .nextTime) ?? createdAt.addingTimeInterval(86_400)
    }

    /// Jour prévu (début du jour).
    func plannedDay(calendar: Calendar = .current) -> Date {
        day.map { calendar.startOfDay(for: $0) } ?? Self.today(now: createdAt, calendar: calendar)
    }

    /// 3 h du matin après le jour prévu (pour un brouillon d'aujourd'hui, comme avant : le premier 3 h qui suit
    /// sa création s'il a été créé après minuit et avant 3 h).
    func expiry(calendar: Calendar = .current) -> Date {
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: plannedDay(calendar: calendar)) ?? createdAt
        let afterDay = Self.expiry(of: endOfDay.addingTimeInterval(-1), calendar: calendar)
        return max(afterDay, Self.expiry(of: createdAt, calendar: calendar))
    }

    func isExpired(now: Date, calendar: Calendar = .current) -> Bool {
        now >= expiry(calendar: calendar)
    }

    /// Jour « aujourd'hui » des brouillons : jusqu'à 3 h du matin, c'est encore la veille.
    static func today(now: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .hour, value: -3, to: now) ?? now)
    }

    /// Prévu pour le jour de `date` (jusqu'à 3 h du matin, c'est encore la veille : dîner tardif).
    func isFor(_ date: Date, calendar: Calendar = .current) -> Bool {
        calendar.isDate(plannedDay(calendar: calendar), inSameDayAs: Self.today(now: date, calendar: calendar))
    }

    /// Nom affiché : celui donné, sinon le moment.
    var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? moment.label }
}

/// Modèle de repas à trois cases (féculent, viande, légume) : chaque case propose plusieurs aliments,
/// chacun avec sa quantité habituelle. On choisit ceux du jour, et le modèle devient un brouillon.
struct MealModel: Identifiable, Codable, Hashable {
    struct Slot: Codable, Hashable {
        enum Kind: String, Codable, CaseIterable, Identifiable {
            case starch, meat, vegetable

            var id: String { rawValue }

            var title: String {
                switch self {
                case .starch: "Féculent"
                case .meat: "Viande"
                case .vegetable: "Légume"
                }
            }

            /// « un féculent », « une viande », « un légume ».
            var withArticle: String {
                switch self {
                case .starch: "un féculent"
                case .meat: "une viande"
                case .vegetable: "un légume"
                }
            }

            var emoji: String {
                switch self {
                case .starch: "🍚"
                case .meat: "🥩"
                case .vegetable: "🥦"
                }
            }
        }

        var kind: Kind
        var options: [MealTemplate.Entry]
        /// Aliment proposé d'office ; nil : case vide par défaut.
        var defaultIndex: Int?
    }

    var id = UUID()
    var name: String
    var moment: MealMoment?
    var slots: [Slot]
    /// Ajoutés à chaque fois (pain, sauce, dessert).
    var extras: [MealTemplate.Entry]

    static func empty(name: String) -> MealModel {
        MealModel(name: name, moment: nil, slots: Slot.Kind.allCases.map { Slot(kind: $0, options: [], defaultIndex: nil) }, extras: [])
    }

    /// Choix par défaut de chaque case.
    var defaultChoice: [Slot.Kind: Int?] {
        Dictionary(slots.map { ($0.kind, $0.defaultIndex) }, uniquingKeysWith: { first, _ in first })
    }

    /// Aliment choisi pour une case au moment de préparer : ajouté à ses aliments possibles (ou sa quantité
    /// mise à jour s'il y est déjà), pour être proposé la fois suivante. Rend sa position dans la case.
    mutating func add(_ entry: MealTemplate.Entry, to kind: Slot.Kind) -> Int? {
        guard let slot = slots.firstIndex(where: { $0.kind == kind }) else { return nil }
        if let option = slots[slot].options.firstIndex(where: { $0.foodID == entry.foodID }) {
            slots[slot].options[option] = entry
            return option
        }
        slots[slot].options.append(entry)
        // Premier aliment de la case : proposé d'office.
        if slots[slot].defaultIndex == nil && slots[slot].options.count == 1 {
            slots[slot].defaultIndex = 0
        }
        return slots[slot].options.count - 1
    }

    /// L'aliment choisi de chaque case (nil ou absent : case vide), puis les extras.
    func entries(choosing choice: [Slot.Kind: Int?]) -> [MealTemplate.Entry] {
        let chosen = slots.compactMap { slot -> MealTemplate.Entry? in
            guard let index = choice[slot.kind] ?? nil, slot.options.indices.contains(index) else { return nil }
            return slot.options[index]
        }
        return chosen + extras
    }
}

/// Brouillons supprimés ou validés (et modèles supprimés), gardés dans l'App Group comme les pesées (`WeightDeletions`) :
/// la fusion avec le fichier de l'autre app ne les fait pas revenir (un repas validé ne doit pas réapparaître).
enum DraftDeletions {
    /// Un brouillon ne vit pas plus d'un jour : une semaine couvre largement une app restée en arrière-plan.
    static let retention: TimeInterval = 7 * 86_400

    private static let key = "glucoprot.drafts.deleted"
    private static let suiteName = Store.appGroup

    /// Identifiant → date de suppression.
    static var byID: [UUID: Date] {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: key),
                  let deleted = try? JSONDecoder().decode([UUID: Date].self, from: data) else { return [:] }
            return deleted
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: key)
        }
    }

    static var ids: Set<UUID> { Set(byID.keys) }

    static func markDeleted(_ ids: Set<UUID>, now: Date = .now) {
        byID = WeightDeletions.marking(ids, in: byID, now: now, retention: retention)
    }
}

extension Store {
    /// Lignes dont l'aliment existe encore (un aliment supprimé est sauté).
    func resolve(_ entries: [MealTemplate.Entry]) -> [(food: Food, entry: MealTemplate.Entry)] {
        entries.compactMap { entry in
            foods.first { $0.id == entry.foodID }.map { (food: $0, entry: entry) }
        }
    }

    /// Glucides d'une liste d'entrées, aliments supprimés ignorés.
    func carbs(of entries: [MealTemplate.Entry]) -> Double {
        resolve(entries).reduce(0) { $0 + $1.food.item(quantity: $1.entry.quantity, mode: $1.entry.mode).carbs }
    }

    @discardableResult
    func addDraft(moment: MealMoment, entries: [MealTemplate.Entry], name: String? = nil, now: Date = .now) -> MealDraft {
        let draft = MealDraft(name: name, moment: moment, entries: entries, createdAt: now, day: MealDraft.today(now: now))
        drafts.append(draft)
        return draft
    }

    /// Retenu dans `DraftDeletions` avant l'enregistrement, pour que la fusion ne le reprenne pas.
    func deleteDraft(_ id: UUID) {
        DraftDeletions.markDeleted([id])
        drafts.removeAll { $0.id == id }
    }

    /// Brouillons utilisables : ni expirés, ni validés ou supprimés (ici ou dans l'autre app, `DraftDeletions`).
    func liveDrafts(now: Date = .now) -> [MealDraft] {
        let deleted = DraftDeletions.ids
        return drafts.filter { !$0.isExpired(now: now) && !deleted.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Brouillons utilisables prévus pour aujourd'hui (bandeau de l'écran Repas, alerte avant le repas).
    func todayDrafts(now: Date = .now) -> [MealDraft] {
        liveDrafts(now: now).filter { $0.isFor(now) }
    }

    /// Vrai si ce brouillon peut encore être validé (un repas déjà enregistré ne doit pas l'être deux fois).
    func isLiveDraft(_ id: UUID) -> Bool {
        liveDrafts().contains { $0.id == id }
    }

    /// Réserve un brouillon pour l'enregistrer (écran Repas ou « J'ai injecté ») : false s'il n'est plus
    /// utilisable ou déjà en cours d'enregistrement par l'autre chemin. Jamais deux enregistrements du même repas.
    func claimDraft(_ id: UUID) -> Bool {
        guard isLiveDraft(id), !claimedDrafts.contains(id) else { return false }
        claimedDrafts.insert(id)
        return true
    }

    /// Enregistrement abandonné avant tout envoi à Loop : le brouillon redevient utilisable.
    func releaseDraft(_ id: UUID) {
        claimedDrafts.remove(id)
    }

    /// Retenu comme les brouillons, pour que la fusion ne le fasse pas revenir.
    func deleteMealModel(_ id: UUID) {
        DraftDeletions.markDeleted([id])
        mealModels.removeAll { $0.id == id }
    }

    func purgeExpiredDrafts(now: Date = .now) {
        let expired = drafts.filter { $0.isExpired(now: now) }
        guard !expired.isEmpty else { return }
        DraftDeletions.markDeleted(Set(expired.map(\.id)))
        drafts.removeAll { $0.isExpired(now: now) }
    }

    /// Brouillons pour le bandeau de l'écran Repas : non expirés, ceux du moment en premier, puis par heure de création.
    static func draftsForBanner(_ drafts: [MealDraft], moment: MealMoment, now: Date) -> [MealDraft] {
        let alive = drafts.filter { !$0.isExpired(now: now) && $0.isFor(now) }.sorted { $0.createdAt < $1.createdAt }
        return alive.filter { $0.moment == moment } + alive.filter { $0.moment != moment }
    }
}
