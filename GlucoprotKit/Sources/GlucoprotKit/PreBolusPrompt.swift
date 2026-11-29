import SwiftUI
import UIKit

/// Grand message « c'est l'heure du bolus », à fermer soi-même, en plus de la notification : dans Loop par-dessus
/// tout l'écran, et dans Gluciprote seule à l'ouverture. Rangé dans l'App Group, car l'alerte part de Loop.
struct PreBolusPrompt: Codable, Equatable, Identifiable {
    /// `PreBolusLog.key` : jour et moment du repas.
    let key: String
    let moment: MealMoment
    let title: String
    let body: String
    /// À partir de quand l'afficher : départ de l'alerte calculée, ou heure du filet de sécurité.
    let date: Date
    /// Filet de sécurité programmé d'avance (remplacé à chaque passage), ou alerte calculée (gardée).
    var isFallback = false

    var id: String { key }

    /// Au-delà, le repas est passé : plus de message.
    static let lifetime: TimeInterval = 45 * 60

    private static let listKey = "glucoprot.prebolus.prompts"
    private static let dismissedKey = "glucoprot.prebolus.dismissed"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppGroup.identifier) }

    static var all: [PreBolusPrompt] {
        get { defaults?.data(forKey: listKey).flatMap { try? JSONDecoder().decode([PreBolusPrompt].self, from: $0) } ?? [] }
        set { defaults?.set(try? JSONEncoder().encode(newValue), forKey: listKey) }
    }

    /// Alerte calculée partie : son message remplace celui du filet de sécurité du même repas.
    static func save(_ prompt: PreBolusPrompt, now: Date = .now) {
        all = all.filter { $0.key != prompt.key && $0.date > now.addingTimeInterval(-86_400) } + [prompt]
    }

    /// Filets de sécurité reprogrammés : ceux à venir sont remplacés, ceux déjà passés gardés.
    static func replaceUpcoming(with prompts: [PreBolusPrompt], now: Date = .now) {
        all = all.filter { (!$0.isFallback || $0.date <= now) && $0.date > now.addingTimeInterval(-86_400) } + prompts
    }

    static func dismiss(_ key: String) {
        let dismissed = (defaults?.stringArray(forKey: dismissedKey) ?? []).filter { $0 != key }
        defaults?.set(Array((dismissed + [key]).suffix(30)), forKey: dismissedKey)
    }

    /// Message à montrer maintenant : arrivé depuis moins de 45 min, pas fermé, repas pas encore enregistré.
    static func due(now: Date = .now, meals: [Meal]) -> PreBolusPrompt? {
        let dismissed = Set(defaults?.stringArray(forKey: dismissedKey) ?? [])
        return all
            .filter { $0.date <= now && now < $0.date.addingTimeInterval(lifetime) && !dismissed.contains($0.key) }
            .filter { !PreBolusPlanner.isDone($0.moment, mealTime: $0.date, meals: meals, now: now) }
            .max { $0.date < $1.date }
    }
}

extension Glucoprot {
    /// Loop au premier plan, ou alerte du bolus arrivée Loop ouvert : grand message par-dessus l'écran affiché.
    @MainActor public func showPreBolusPromptIfDue() {
        store.reloadIfChanged()
        guard let prompt = PreBolusPrompt.due(meals: store.meals),
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow),
              var top = window.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        // Déjà affiché : pas de second message par-dessus.
        if (top as? UIAlertController)?.title == prompt.title { return }
        let alert = UIAlertController(title: prompt.title, message: prompt.body, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Saisir le repas", style: .default) { [weak self] _ in
            PreBolusPrompt.dismiss(prompt.key)
            self?.navigation.tab = .meal
        })
        alert.addAction(UIAlertAction(title: "J'ai compris", style: .cancel) { _ in PreBolusPrompt.dismiss(prompt.key) })
        top.present(alert, animated: true)
    }
}

/// Gluciprote seule : le même grand message à l'ouverture de l'app, et chaque minute tant qu'elle est ouverte.
struct PreBolusPromptModifier: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase
    @State private var prompt: PreBolusPrompt?

    func body(content: Content) -> some View {
        content
            .alert(prompt?.title ?? "", isPresented: Binding { prompt != nil } set: { if !$0 { prompt = nil } },
                   presenting: prompt) { prompt in
                Button("Saisir le repas") {
                    PreBolusPrompt.dismiss(prompt.key)
                    navigation.tab = .meal
                }
                Button("J'ai compris", role: .cancel) { PreBolusPrompt.dismiss(prompt.key) }
            } message: { prompt in
                Text(prompt.body)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { check() }
            }
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
                if scenePhase == .active { check() }
            }
    }

    private func check() {
        guard prompt == nil else { return }
        prompt = PreBolusPrompt.due(meals: store.meals)
    }
}
