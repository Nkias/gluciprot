import SwiftUI

/// Menu ☰ de l'interface v5 : panneau glissé depuis la gauche, écrans rangés par thème.
/// Gluciprote seule l'affiche au-dessus de sa barre ; Loop le présente en plein écran (`Glucoprot.menuView`).
struct SideMenu: View {
    let sections: [MenuSection]
    let onSelect: (MenuScreen) -> Void
    let onClose: () -> Void
    /// Loop : bouton « Alertes » en tête de RÉGLAGES (demande du 04/12/2026). nil dans Gluciprote seule.
    var alerts: GlucoprotLoopBridge? = nil
    /// Le panneau entre en glissant à l'apparition et ressort avant `onClose`.
    @State private var shown = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.black.opacity(shown ? 0.3 : 0)
                    .ignoresSafeArea()
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Fermer le menu")
                    .accessibilityAddTraits(.isButton)
                if shown {
                    panel
                        .frame(width: min(proxy.size.width * 0.8, 340))
                        .transition(.move(edge: .leading))
                }
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.25)) { shown = true }
        }
    }

    private var panel: some View {
        NavigationStack {
            List {
                ForEach(sections) { section in
                    Section(section.title) {
                        if section.title == "RÉGLAGES", let alerts, !alerts.alertsMuteChoices.isEmpty {
                            AlertsMuteSettingsSection(loop: alerts)
                        }
                        ForEach(section.items) { screen in
                            Button {
                                select(screen)
                            } label: {
                                HStack {
                                    SettingsRow(title: screen.title, symbol: screen.symbol, color: color(screen),
                                                soft: soft(screen), value: "")
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.bold())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.primary)
                            .accessibilityHint(screen.detail)
                        }
                    }
                }
            }
            .themedList()
            .navigationTitle("Menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: close) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Fermer le menu")
                }
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .shadow(color: .black.opacity(0.15), radius: 12, x: 4)
    }

    private func color(_ screen: MenuScreen) -> Color {
        switch screen {
        case .advice, .foods: Theme.good
        case .analysis: Theme.protein
        case .settings, .ghost: Theme.neutral
        case .trends, .trio, .insulinLog, .mealHistory, .careAgenda: Theme.accent
        }
    }

    private func soft(_ screen: MenuScreen) -> Color {
        switch screen {
        case .advice, .foods: Theme.goodSoft
        case .analysis: Theme.proteinSoft
        case .settings, .ghost: Theme.neutralSoft
        case .trends, .trio, .insulinLog, .mealHistory, .careAgenda: Theme.accentSoft
        }
    }

    private func close() {
        withAnimation(.easeIn(duration: 0.2)) { shown = false } completion: { onClose() }
    }

    private func select(_ screen: MenuScreen) {
        withAnimation(.easeIn(duration: 0.2)) { shown = false } completion: { onSelect(screen) }
    }
}

/// Bouton en haut à gauche des écrans : ☰ sur les cinq écrans de la barre, flèche de retour sur un écran
/// ouvert depuis le menu. Fourni par l'app (Gluciprote seule) ou par le connecteur de Loop.
enum MenuAction {
    case open(() -> Void)
    case back(() -> Void)
}

private struct MenuActionKey: EnvironmentKey {
    static let defaultValue: MenuAction? = nil
}

extension EnvironmentValues {
    /// nil : écran présenté en feuille (pas de bouton).
    var menuAction: MenuAction? {
        get { self[MenuActionKey.self] }
        set { self[MenuActionKey.self] = newValue }
    }
}

private struct MenuButton: ViewModifier {
    @Environment(\.menuAction) private var action

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let button {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: button.perform) {
                            Image(systemName: button.symbol)
                        }
                        .accessibilityLabel(button.label)
                    }
                }
            }
    }

    private var button: (symbol: String, label: String, perform: () -> Void)? {
        switch action {
        case .open(let open): ("line.3.horizontal", "Menu", open)
        case .back(let back): ("chevron.left", "Retour", back)
        case nil: nil
        }
    }
}

extension View {
    /// ☰ ou flèche de retour en haut à gauche, selon `menuAction`.
    func menuButton() -> some View { modifier(MenuButton()) }
}

/// Écran Gluciprote ouvert depuis le menu ☰ (chaque écran a sa propre barre de titre, donc une seule flèche).
/// Ici et pas dans GlucoprotApp.swift : Loop s'en sert aussi, et ce fichier n'est pas recopié dans Loop.
struct MenuScreenView: View {
    let screen: MenuScreen

    var body: some View {
        switch screen {
        case .trends: TrendsView()
        case .analysis: AnalysisView()
        case .trio: TrioForecastView()
        case .foods: FoodsView()
        case .advice: RecommendationView()
        case .settings: SettingsView()
        case .mealHistory: MealHistoryView()
        case .careAgenda: CareAgendaView()
        // Écrans de Loop : jamais proposés dans le menu de Gluciprote seule.
        case .insulinLog, .ghost: EmptyView()
        }
    }
}
