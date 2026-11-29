import SwiftUI
import UserNotifications

/// Modules complémentaires (demande du 16/11/2026) : des blocs autonomes, chacun dans son fichier avec ses écrans,
/// ses données et ses rappels, branchés sur l'app par un seul point. Chacun se connecte ou se déconnecte dans
/// Configuration › Modules, sans toucher au reste. Déconnecté : il disparaît des écrans et ses rappels sont
/// retirés ; ses données sont gardées et reviennent à la reconnexion.
///
/// Ajouter un module : un cas ici (titre, détail, symbole), son fichier, et un seul `if AppModule.x.isConnected`
/// à l'endroit où il se branche.
enum AppModule: String, CaseIterable, Identifiable {
    /// Rendez-vous des soignants et prises de sang (`CareAgenda.swift`), branché dans le menu ☰, sous Suivi (`AppNavigation.menuSections`).
    case careAgenda
    /// Vaisselle de la maison (`Tableware.swift`), branchée dans Configuration et dans l'analyse des photos.
    case tableware
    /// Vue superposée (`OverlayReview.swift`) : jour en bandes, profil sur 24 h, problèmes à arbitrer ; dans Suivi.
    case overlayReview
    /// Export et présentation du Suivi (`TrendsExportViews.swift`) : bouton d'export sur chaque courbe, écran Présentation.
    case trendsExport

    var id: String { rawValue }

    var title: String {
        switch self {
        case .careAgenda: "Rendez-vous et prises de sang"
        case .tableware: "Vaisselle de la maison"
        case .overlayReview: "Vue superposée"
        case .trendsExport: "Export et présentation du Suivi"
        }
    }

    var detail: String {
        switch self {
        case .careAgenda: "Dans le menu ☰, « RDVs », juste sous Suivi : rendez-vous des soignants, rappels de prises de sang."
        case .tableware: "Tes assiettes et bols mesurés servent de repère de taille à l'analyse des photos de repas."
        case .overlayReview: "Dans l'onglet Suivi : la journée en bandes alignées, les jours superposés sur 24 h, les problèmes repérés à arbitrer."
        case .trendsExport: "Dans l'onglet Suivi : un bouton d'export sur chaque courbe, et la présentation d'ensemble avec ses recoupements."
        }
    }

    var symbol: String {
        switch self {
        case .careAgenda: "calendar.badge.clock"
        case .tableware: "circle.circle"
        case .overlayReview: "square.3.layers.3d"
        case .trendsExport: "square.and.arrow.up.on.square"
        }
    }

    /// Clé du réglage (aussi utilisée par `@AppStorage` dans les écrans où le module se branche).
    var key: String { "module.\(rawValue).connected" }

    /// Connecté par défaut.
    var isConnected: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    func setConnected(_ connected: Bool) {
        UserDefaults.standard.set(connected, forKey: key)
        switch self {
        case .careAgenda:
            // Déconnecté : ses rappels partent ; reconnecté : ils sont reposés d'après les données gardées.
            Task {
                if connected {
                    await CareAgendaStore.scheduleReminders(CareAgendaStore.load())
                } else {
                    await CareAgendaStore.removeReminders()
                }
            }
        case .tableware, .overlayReview, .trendsExport:
            break
        }
    }
}

/// Configuration › Modules : un bouton par module pour le connecter ou le déconnecter.
struct ModulesSettingsView: View {
    /// Force le rafraîchissement après un changement.
    @State private var revision = 0

    var body: some View {
        List {
            Section {
                ForEach(AppModule.allCases) { module in
                    let connected = module.isConnected
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Image(systemName: module.symbol).frame(width: 28).foregroundStyle(connected ? Theme.accent : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(module.title).font(.headline)
                                Text(connected ? "Connecté" : "Déconnecté")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(connected ? Theme.good : Color.secondary)
                            }
                        }
                        Text(module.detail).font(.caption).foregroundStyle(.secondary)
                        Button(connected ? "Déconnecter" : "Connecter") {
                            module.setConnected(!connected)
                            revision += 1
                        }
                        .buttonStyle(SoftButtonStyle(filled: !connected))
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("Un module déconnecté disparaît des écrans et n'envoie plus de rappel. Ses données sont gardées : elles reviennent quand tu le reconnectes.")
            }
        }
        .id(revision)
        .themedList()
        .navigationTitle("Modules")
        .navigationBarTitleDisplayMode(.inline)
    }
}
