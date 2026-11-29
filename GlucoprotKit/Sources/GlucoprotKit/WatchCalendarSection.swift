import SwiftUI
import EventKit

/// Configuration › Apple Watch (ancienne) : la montre sans app (Series 2, watchOS 6) affiche l'événement du
/// calendrier « Gluciprote montre » dans la grande complication du cadran Modulaire.
struct WatchCalendarSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var preview: WatchCalendarText?
    @State private var denied = false
    @State private var source: String?

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Afficher mes infos sur la montre", isOn: $store.settings.watchCalendarEnabled)
                .onChange(of: store.settings.watchCalendarEnabled) { _, enabled in
                    Task { await toggled(enabled) }
                }
            if denied {
                Label("Gluciprote n'a pas accès au calendrier.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if !WatchCalendar.isWriterHere {
                Label("Loop est actif sur cet iPhone : c'est Loop qui écrit dans le calendrier. Ouvre une fois les onglets Gluciprote de Loop pour lui autoriser le calendrier.",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline)
            }
        } footer: {
            Text("Ta montre ne peut pas recevoir d'app : Gluciprote garde un seul événement, l'actuel, dans un calendrier à part, « Gluciprote montre ». Il est mis à jour à chaque nouvelle glycémie ou repas, et toutes les 5 min quand Loop tourne. Il n'a pas d'alarme et n'apparaît que dans ce calendrier. Couper l'interrupteur supprime l'événement et le calendrier.")
        }
        .task(id: store.settings.watchCalendarEnabled) { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }

        Section {
            WatchComplicationPreview(text: preview)
        } header: {
            Text("Aperçu")
        } footer: {
            Text(store.settings.tracksGlucose
                 ? "Heure de la mesure, glycémie et flèche, insuline active ; « ⚠️ » si la mesure a plus de 15 min. Dessous : le pouls de la montre (moins de 20 min), sinon le prochain repas. La montre coupe ce qui dépasse."
                 : "Calories brûlées et mangées aujourd'hui. Dessous : le pouls de la montre (moins de 20 min), sinon le prochain repas.")
        }

        Section("Sur la montre") {
            step(1, "Sur la montre, appuie fort sur le cadran, puis choisis le cadran « Modulaire ».")
            step(2, "Touche « Personnaliser », fais glisser jusqu'aux complications et mets « Calendrier » dans la grande zone centrale.")
            step(3, "Sur l'iPhone, app Watch › Calendrier › Calendriers : n'affiche que « Gluciprote montre ».")
        }

        if let source, store.settings.watchCalendarEnabled {
            Section {
                LabeledContent("Calendrier créé dans", value: source)
            } footer: {
                if source != WatchCalendarWriter.localDescription {
                    Text("Pas de calendrier sur l'iPhone seul : il est créé dans ton compte par défaut (« \(source) »), jamais partagé, mais l'événement est recopié sur tes autres appareils de ce compte.")
                }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Text("\(number)")
                .font(.subheadline.bold())
                .foregroundStyle(Theme.danger)
        }
    }

    private func toggled(_ enabled: Bool) async {
        // Gluciprote seule sur l'iPhone de Loop : Loop relit aussitôt le réglage partagé.
        if Store.isStandaloneApp { IslandSync.notifyOtherApp() }
        if enabled {
            // Pouls et calories (Santé), puis l'accès au calendrier et le premier événement.
            await health?.requestAuthorization()
            if WatchCalendar.isWriterHere {
                denied = !(await WatchCalendar.shared.enable(store: store, loop: loop))
            }
        } else {
            denied = false
            WatchCalendar.shared.disable()
        }
        await reload()
    }

    private func reload() async {
        preview = await WatchCalendar.shared.currentText(store: store, loop: loop)
        source = WatchCalendar.shared.writer.sourceDescription
        let status = EKEventStore.authorizationStatus(for: .event)
        denied = store.settings.watchCalendarEnabled && WatchCalendar.isWriterHere && status != .fullAccess && status != .notDetermined
    }
}

/// Dessin de la grande complication Calendrier du cadran Modulaire : heure, titre en gras, lieu.
private struct WatchComplicationPreview: View {
    let text: WatchCalendarText?

    var body: some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 2) {
                Text("Maintenant")
                    .font(.caption2.bold())
                    .foregroundStyle(.red)
                Text(text?.title ?? "…")
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Text(text?.location.isEmpty == false ? text!.location : " ")
                    .font(.footnote)
                    .foregroundStyle(.gray)
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(12)
            .frame(width: 170, alignment: .leading)
            .background(.black, in: RoundedRectangle(cornerRadius: 14))
            Spacer()
        }
        .listRowBackground(Color.clear)
    }
}
