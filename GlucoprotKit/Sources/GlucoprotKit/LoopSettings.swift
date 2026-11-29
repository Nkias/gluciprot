import SwiftUI

/// Configuration › Loop : affiché seulement dans Loop. Tous les réglages thérapeutiques de Loop,
/// puis la pompe ou, sans pompe, la sécurité de la prévision.
struct LoopSection: View {
    @Environment(\.loopBridge) private var loop
    @State private var predictionWithoutPump = false
    @State private var pilotSummary = ""

    var body: some View {
        if let loop {
            Section {
                Button {
                    loop.presentPumpPilotSettings()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Qui pilote la pompe").foregroundStyle(.primary)
                            Text(pilotSummary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
            } header: {
                Text("Algorithme")
            } footer: {
                Text("Ouvre le réglage de Loop : pompe pilotée par le PDM ou par Loop, algorithme qui pilote, et mode de boucle.")
            }
            .onAppear { pilotSummary = loop.pumpPilotSummary }
            LoopTherapySection()
            if loop.isPumpConfigured {
                Section {
                    LabeledContent("Pompe", value: "Connectée")
                    LabeledContent("Boucle", value: loop.isClosedLoopEnabled ? "Fermée" : "Ouverte")
                } header: {
                    Text("Pompe")
                } footer: {
                    Text("La basale ci-dessus est envoyée à la pompe à chaque modification. Une basale temporaire s'envoie depuis Journée, en boucle ouverte.")
                }
            } else {
                Section {
                    LabeledContent("Pompe", value: loop.pumpStatus)
                    Toggle(isOn: $predictionWithoutPump) {
                        Label("Prévision sans pompe", systemImage: "exclamationmark.triangle")
                    }
                    .tint(.orange)
                    .onChange(of: predictionWithoutPump) { _, enabled in
                        loop.predictionWithoutPump = enabled
                    }
                } header: {
                    Text("Sécurité de la prévision")
                } footer: {
                    Text("Désactivé, Loop refuse de prévoir sans données de pompe : c'est sa sécurité. Activé, Loop prévoit avec tes glycémies, tes glucides, les bolus enregistrés ici et la basale de ses Réglages thérapeutiques, supposée délivrée. Si ta basale réelle est différente (oubli, autre dose), la prévision est fausse sans autre avertissement que le bandeau de l'écran Loop. Rien n'est envoyé : il n'y a pas de pompe. Saisis ci-dessus la basale que tu fais vraiment (stylo ou pompe non connectée).")
                }
                .onAppear { predictionWithoutPump = loop.predictionWithoutPump }
            }
        }
    }
}

/// Journée, aujourd'hui, avec pompe : basale temporaire envoyée à la pompe par Loop.
struct PumpTempBasalSection: View {
    @Environment(\.loopBridge) private var loop
    @State private var rate: Double?
    @State private var minutes = 60
    @State private var sending = false
    @State private var confirming = false
    @State private var message: (text: String, isError: Bool)?

    var body: some View {
        if let loop, loop.isPumpConfigured {
            Section {
                if loop.isClosedLoopEnabled {
                    Label("Boucle fermée : Loop règle lui-même la basale. Passe en boucle ouverte (Loop › Réglages) pour en fixer une à la main.", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("Débit")
                        Spacer()
                        TextField("0", value: $rate, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text("U/h").foregroundStyle(.secondary)
                    }
                    Picker("Durée", selection: $minutes) {
                        ForEach(Array(stride(from: 30, through: 720, by: 30)), id: \.self) { value in
                            Text(value % 60 == 0 ? "\(value / 60) h" : "\(value / 60) h 30").tag(value)
                        }
                    }
                    Button {
                        confirming = true
                    } label: {
                        Label("Envoyer à la pompe", systemImage: "paperplane.fill")
                    }
                    .disabled(rate == nil || sending)
                    Button("Arrêter la basale temporaire", role: .destructive) {
                        send(unitsPerHour: 0, duration: 0, done: "Basale temporaire arrêtée : retour au programme.")
                    }
                    .disabled(sending)
                }
                if let message {
                    Text(message.text)
                        .font(.footnote)
                        .foregroundStyle(message.isError ? Theme.danger : Theme.good)
                }
            } header: {
                Text("Basale temporaire sur la pompe")
            } footer: {
                Text("Envoyée par Loop à la pompe dès confirmation, à partir de maintenant. Le programme de basale se règle dans Configuration › Loop.")
            }
            .confirmationDialog("Envoyer cette basale à la pompe ?", isPresented: $confirming, titleVisibility: .visible) {
                if let rate {
                    Button("\(rate.fr(2)) U/h pendant \(minutes / 60) h\(minutes % 60 == 0 ? "" : " 30")") {
                        send(unitsPerHour: rate, duration: TimeInterval(minutes * 60), done: "Envoyée : \(rate.fr(2)) U/h jusqu'à \(Date.now.addingTimeInterval(TimeInterval(minutes * 60)).formatted(date: .omitted, time: .shortened)).")
                    }
                }
            }
        }
    }

    private func send(unitsPerHour: Double, duration: TimeInterval, done: String) {
        guard let loop else { return }
        sending = true
        message = nil
        Task {
            let error = await loop.setTempBasal(unitsPerHour: unitsPerHour, duration: duration)
            message = error.map { ($0, true) } ?? (done, false)
            sending = false
        }
    }
}
