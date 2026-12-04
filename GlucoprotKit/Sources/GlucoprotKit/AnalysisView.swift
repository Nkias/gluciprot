import SwiftUI
import UIKit

/// Onglet Analyse : choisir une constante et une période, puis demander à Claude ou exporter pour une autre IA.
struct AnalysisView: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor
    @State private var topic = AnalysisTopic.all
    @State private var period = AnalysisPeriod.week
    @State private var day = Date.now
    /// Bilan poussé à l'ouverture (bilan mensuel).
    @State private var openedReview: ReviewPeriod?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let present = HealthVitals.shared.present(settings: store.settings)
        let topics = AnalysisTopic.available(store.settings, vitals: present)
        NavigationStack {
            List {
                if !monitor.active.isEmpty {
                    Section {
                        ForEach(monitor.active) { alert in
                            if alert.isHealth {
                                NavigationLink {
                                    HealthReviewView(period: .month)
                                } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(alert.title).font(.headline)
                                            Text(alert.message).font(.caption).foregroundStyle(Theme.muted)
                                        }
                                    } icon: {
                                        Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.danger)
                                    }
                                }
                            } else {
                                NavigationLink {
                                    AnalysisActionsView { AnalysisBuilder.make(alert: alert, store: store) }
                                } label: {
                                    Label {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(alert.title).font(.headline)
                                            Text(alert.message).font(.caption).foregroundStyle(Theme.muted)
                                        }
                                    } icon: {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(alert.isLow ? Theme.danger : Theme.warning)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Alertes en cours")
                    } footer: {
                        if monitor.active.contains(where: { !$0.isHealth }) {
                            Text("À analyser en premier : les 6 dernières heures, tes repas et tes bolus.")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        HealthReviewView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Bilan de santé").font(.headline)
                                Text("Ce qui s'améliore et ce qui se dégrade, sur 1 mois à 1 an").font(.caption).foregroundStyle(Theme.muted)
                            }
                        } icon: {
                            Image(systemName: "stethoscope").foregroundStyle(Theme.accent)
                        }
                    }
                }

                Section {
                    ForEach(topics) { option in
                        Button {
                            topic = option
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: option.symbol)
                                    .font(.title3)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label).font(.headline)
                                    Text(option.detail).font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Image(systemName: topic == option ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(topic == option ? Theme.accent : Theme.muted.opacity(0.5))
                            }
                        }
                        .tint(.primary)
                    }
                    Picker("Période", selection: $period) {
                        ForEach(AnalysisPeriod.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    if period == .day {
                        DatePicker("Jour", selection: $day, in: ...Date.now, displayedComponents: .date)
                    }
                    NavigationLink {
                        AnalysisActionsView { [topic, period, day] in AnalysisBuilder.make(topic: topic, period: period, day: day, store: store, vitals: HealthVitals.shared.cache, present: present) }
                    } label: {
                        Label("Préparer l'analyse", systemImage: "arrow.right.circle.fill")
                            .font(.headline)
                    }
                } header: {
                    Text("Demander à une IA")
                } footer: {
                    Text("Choisis le sujet et la période, puis prépare l'analyse : tu pourras la demander à l'IA avec ta clé, ou l'exporter vers n'importe quelle IA (ChatGPT, Claude, Le Chat…).")
                }

                Section {
                    NavigationLink {
                        ForecastReliabilityView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Fiabilité des prévisions").font(.headline)
                                Text("Ce que l'app prévoyait, comparé à ce qui s'est passé").font(.caption).foregroundStyle(Theme.muted)
                            }
                        } icon: {
                            Image(systemName: "scope").foregroundStyle(Theme.accent)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        MedicalReportView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Rapport pour l'équipe médicale").font(.headline)
                                Text("Un fichier à donner à une IA, ou rédigé par l'IA").font(.caption).foregroundStyle(Theme.muted)
                            }
                        } icon: {
                            Image(systemName: "doc.text.fill").foregroundStyle(Theme.accent)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        ClaudeHistoryView()
                    } label: {
                        Label("Historique des réponses de l'IA", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
            .themedList()
            .navigationTitle("Analyse")
            .menuButton()
            .navigationDestination(item: $openedReview) { HealthReviewView(period: $0) }
            .onAppear {
                if !topics.contains(topic) { topic = .all }
                openMonthlyReviewIfDue()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { openMonthlyReviewIfDue() }
            }
            .onChange(of: topics) { _, available in
                if !available.contains(topic) { topic = .all }
            }
        }
    }
}

extension AnalysisView {
    /// Bilan mensuel : du 1er du mois à 10 h pendant 7 jours, le Bilan 1 mois s'ouvre une fois (Gluciprote seule et Loop).
    fileprivate func openMonthlyReviewIfDue() {
        let defaults = UserDefaults.standard
        guard MonthlyReview.shouldOpen(now: .now, lastOpened: defaults.string(forKey: MonthlyReview.openedKey),
                                       enabled: store.settings.monthlyReview) else { return }
        defaults.set(MonthlyReview.monthKey(.now), forKey: MonthlyReview.openedKey)
        openedReview = .month
    }
}

/// Une analyse prête : ce qu'elle contient, demande à Claude, export pour une autre IA.
struct AnalysisActionsView: View {
    /// Préparée à l'ouverture de l'écran : sur un mois, le calcul parcourt des milliers de mesures.
    let build: () -> AnalysisRequest
    @State private var request: AnalysisRequest?
    @Environment(\.loopBridge) private var loop

    var body: some View {
        if let request {
            AnalysisActions(request: request)
        } else {
            ProgressView("Préparation des données…")
                .task {
                    // Doses réelles de la pompe d'abord : l'analyse les voit (01/12/2026).
                    await PumpDoseCache.shared.load(from: loop)
                    request = build()
                }
        }
    }
}

private struct AnalysisActions: View {
    @Environment(Store.self) private var store
    let request: AnalysisRequest
    @State private var answer: String?
    @State private var error: String?
    @State private var asking = false
    @State private var copied = false
    @State private var fileURL: URL?

    var body: some View {
        let hasKey = AIConfig.current(store.settings) != nil
        List {
            Section {
                ForEach(request.contents, id: \.self) { line in
                    Label(line, systemImage: "checkmark")
                        .font(.subheadline)
                }
            } header: {
                Text("Ce qui est inclus")
            } footer: {
                Text("Ton nom n'est pas inclus. Ces données de santé partent chez l'IA que tu choisis : n'envoie le fichier qu'à un service de confiance.")
            }

            Section {
                Button {
                    Task { await ask() }
                } label: {
                    if asking {
                        HStack { ProgressView(); Text("L'IA analyse… (jusqu'à 1 min)") }
                    } else {
                        Label(answer == nil ? "Demander à l'IA" : "Redemander à l'IA", systemImage: "sparkles")
                    }
                }
                .buttonStyle(SoftButtonStyle(filled: true))
                .disabled(asking || !hasKey)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Avec ta clé d'API")
            } footer: {
                Text(hasKey
                     ? "La réponse s'affiche ici et reste dans l'historique."
                     : "Ajoute ta clé d'API (Claude ou OpenAI) dans Configuration › Intelligence artificielle, ou utilise l'export ci-dessous.")
            }

            if let answer {
                Section("Réponse de l'IA") {
                    ForEach(Array(answer.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                        Text(markdown(paragraph))
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section {
                if let fileURL {
                    ShareLink(item: fileURL) {
                        Label("Partager le fichier", systemImage: "square.and.arrow.up")
                    }
                }
                Button {
                    UIPasteboard.general.string = request.exportText
                    copied = true
                } label: {
                    Label(copied ? "Copié : colle-le dans le chat" : "Copier pour un chat", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text("Pour une autre IA (ou sans clé d'API)")
            } footer: {
                Text("Le fichier contient la demande et tes données. Partage-le vers l'app ChatGPT ou Claude, ou copie-le puis colle-le dans une nouvelle conversation. Tu peux ensuite poser tes questions à la suite : l'IA garde tes données en tête.")
            }

            Section {
                DisclosureGroup("Voir le texte exporté") {
                    Text(request.exportText)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .themedList()
        .navigationTitle(request.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if fileURL == nil { fileURL = request.exportFile() }
        }
    }

    private func ask() async {
        guard let config = AIConfig.current(store.settings, tier: .sonnet) else { return }
        asking = true
        error = nil
        switch await AnalysisAI.ask(request, config: config) {
        case .success(let text):
            answer = text
            ClaudeHistory.shared.add(.analysis(text, request: request, provider: config.provider))
        case .failure(let failure):
            error = failure.text
        }
        asking = false
    }
}
