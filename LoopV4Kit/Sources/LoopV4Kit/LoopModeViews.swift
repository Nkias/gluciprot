import SwiftUI
import LocalAuthentication

// Écrans du mode de boucle (§ 2 bis) : bandeau de l'écran principal de Loop (le nom du mode s'y touche pour en
// changer) et choix du mode dans les réglages.
// Affichage et choix seulement : rien ici n'envoie d'insuline. Le choix du mode, du pilote et de l'algorithme est
// repris par LoopModeCenter, qui règle la boucle fermée de Loop (Face ID avant tout choix qui fait envoyer).

/// Mode affiché et choisi, tenu à jour quand il change ailleurs.
public final class LoopModeModel: ObservableObject {
    @Published public private(set) var mode: LoopMode
    private let store: LoopModeStore
    private var observer: NSObjectProtocol?

    public init(store: LoopModeStore = LoopModeStore()) {
        self.store = store
        self.mode = store.mode
        observer = NotificationCenter.default.addObserver(forName: LoopModeStore.didChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            guard let self else { return }
            self.mode = self.store.mode
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func choose(_ mode: LoopMode) {
        store.set(mode)
        self.mode = store.mode
    }
}

extension LoopModeTint {
    public var color: Color {
        switch self {
        case .blue: return .blue
        case .orange: return .orange
        case .purple: return .purple
        }
    }
}

// MARK: - Bandeau de l'écran principal

public struct LoopModeBannerView: View {
    private let banner: LoopModeBanner
    private let busy: Bool
    private let onModeTapped: () -> Void
    private let onCutButton: () -> Void
    private let onCancelDeclaration: () -> Void
    /// « Faire un bolus », sous « Couper la basale » : renvoie vers l'écran Bolus de Loop (nil : pas de bouton).
    private let onBolus: (() -> Void)?
    /// Ligne « Piloté par … » (ou pompe sur le PDM) touchée : renvoie vers le seul écran où cela se change.
    private let onPilotTapped: (() -> Void)?
    /// Basale en cours et dernier bolus, d'un coup d'œil (nil : pas affiché).
    private let insulinStatus: InsulinStatus?

    public init(banner: LoopModeBanner, busy: Bool = false, insulinStatus: InsulinStatus? = nil,
                onModeTapped: @escaping () -> Void = {},
                onCutButton: @escaping () -> Void, onCancelDeclaration: @escaping () -> Void = {},
                onBolus: (() -> Void)? = nil, onPilotTapped: (() -> Void)? = nil) {
        self.onBolus = onBolus
        self.onPilotTapped = onPilotTapped
        self.banner = banner
        self.insulinStatus = insulinStatus
        self.busy = busy
        self.onModeTapped = onModeTapped
        self.onCutButton = onCutButton
        self.onCancelDeclaration = onCancelDeclaration
    }

    public var body: some View {
        let color = banner.tint.color
        VStack(spacing: 6) {
            // Coupure de basale : au-dessus du cadre du mode, pleine largeur.
            HStack(spacing: 8) {
                Button(action: onCutButton) {
                    Label(banner.cutButton, systemImage: banner.cutActive ? "play.circle" : "pause.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(banner.cutActive ? .green : .red)
                // Déclaration faite par erreur, dans les 10 min : retirée.
                if let cancel = banner.cancelButton {
                    Button(cancel, action: onCancelDeclaration)
                        .font(.caption)
                        .buttonStyle(.borderless)
                }
            }
            .disabled(busy)
            if let onBolus {
                Button(action: onBolus) {
                    Label("Faire un bolus", systemImage: "syringe")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }
            if let insulinStatus {
                // Toujours sur deux lignes : dans la cellule de Loop (UIHostingConfiguration), un ViewThatFits
                // mesurait une hauteur énorme et n'affichait que les icônes.
                VStack(alignment: .leading, spacing: 2) { statusLabels(insulinStatus) }
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 3) {
                // Le nom du mode se touche pour en changer (choix puis confirmation).
                Button(action: onModeTapped) {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 10, height: 10)
                        Text(banner.title).font(.subheadline.weight(.bold)).foregroundStyle(color)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(color)
                        if let badge = banner.badge {
                            Text(badge.uppercased())
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(color)
                                .background(color.opacity(0.18), in: Capsule())
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityHint("Touche pour changer de mode de boucle")
                ForEach(banner.lines, id: \.self) { line in
                    if let onPilotTapped, LoopModeBanner.isPilotLine(line) {
                        // Qui pilote la pompe : se touche pour en changer (redirection vers Mode de boucle).
                        Button(action: onPilotTapped) {
                            HStack(spacing: 4) {
                                Text(line).font(.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(color)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Touche pour changer qui pilote la pompe")
                    } else {
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(line.hasPrefix("Basale coupée") ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(banner.accessibilityText)
            .padding(10)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.5), lineWidth: 1))
        }
    }

    @ViewBuilder
    private func statusLabels(_ status: InsulinStatus) -> some View {
        Label(status.basal, systemImage: "waveform.path")
            .foregroundStyle(status.basal.hasPrefix("Basale coupée") ? Color.red : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
        Label(status.lastBolus, systemImage: "syringe")
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Durée de la coupure

/// Choix de la durée de coupure : de 15 min en 15 min jusqu'à 4 h, ou jusqu'à reprise.
public struct BasalCutDurationPicker: View {
    private let title: String
    private let message: String
    private let onChoose: (BasalCutDuration) -> Void
    private let onCancel: () -> Void
    @State private var minutes = 30
    @State private var untilResume = false

    public init(title: String, message: String, onChoose: @escaping (BasalCutDuration) -> Void,
                onCancel: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.onChoose = onChoose
        self.onCancel = onCancel
    }

    private var duration: BasalCutDuration { untilResume ? .untilResume : .minutes(minutes) }

    public var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Stepper(value: $minutes, in: BasalCutDuration.stepMinutes...BasalCutDuration.maximumMinutes,
                    step: BasalCutDuration.stepMinutes) {
                Text(BasalCutDuration.minutes(minutes).label)
                    .font(.title2.weight(.semibold).monospacedDigit())
            }
            .disabled(untilResume)
            .opacity(untilResume ? 0.4 : 1)
            Toggle("Jusqu'à reprise", isOn: $untilResume)
            HStack(spacing: 12) {
                Button(action: onCancel) {
                    Text("Annuler").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { onChoose(duration) } label: {
                    Text("Couper " + (untilResume ? "jusqu'à reprise" : duration.label)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
    }
}

// MARK: - Choix du mode (réglages de Loop)

/// Ligne des réglages : « Mode de boucle » et le mode en vigueur, dans sa couleur.
public struct LoopModeSettingsRow: View {
    @ObservedObject private var model: LoopModeModel

    public init(model: LoopModeModel) {
        self.model = model
    }

    public var body: some View {
        HStack {
            Text("Mode de boucle")
            Spacer()
            Text(model.mode.title).foregroundStyle(model.mode.tint.color)
        }
    }
}

public struct LoopModeSettingsView: View {
    @ObservedObject private var model: LoopModeModel
    /// Relu à chaque affichage : il change avec le choix du pilote de la pompe.
    private let isPumpSimulated: () -> Bool
    /// Relu à chaque affichage : dépend du pilote et de l'algorithme choisis.
    private let isAutomaticDeliveryAllowed: () -> Bool
    @State private var pending: LoopMode?
    @State private var pilot = PumpPilotStore().pilot
    @State private var pendingPilot: PumpPilot?
    @State private var algorithm = AutomaticAlgorithmStore().algorithm
    @State private var authenticationError: String?

    public init(model: LoopModeModel, pumpSimulated: @escaping () -> Bool,
                automaticDeliveryAllowed: @escaping () -> Bool) {
        self.model = model
        self.isPumpSimulated = pumpSimulated
        self.isAutomaticDeliveryAllowed = automaticDeliveryAllowed
    }

    private var pumpSimulated: Bool {
        _ = pilot
        return isPumpSimulated()
    }

    private var automaticDeliveryAllowed: Bool {
        _ = pilot
        _ = algorithm
        return isAutomaticDeliveryAllowed()
    }

    /// Face ID (ou code de l'iPhone) avant tout choix qui fait envoyer de l'insuline automatiquement.
    private func authenticate(_ reason: String, then action: @escaping () -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authenticationError = "Face ID ou code de l'iPhone indisponible : choix refusé."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                if ok { action() } else { authenticationError = "Identification refusée : rien n'a changé." }
            }
        }
    }

    /// Coupure de basale commandée à la pompe par Loop, pas encore reprise : le passage au PDM attend la reprise.
    private var pumpCutInProgress: Bool { BasalCutStore().current?.kind.commandsPump == true }

    public var body: some View {
        List {
            Section {
                Picker("Pompe pilotée par", selection: Binding(get: { pilot }, set: { if $0 != pilot { pendingPilot = $0 } })) {
                    ForEach(PumpPilot.allCases) { Text($0.title).tag($0) }
                }
                .confirmationDialog(pendingPilot == .loop ? "La pompe est-elle appairée à Loop ?" : "Le PDM pilote la pompe ?",
                                    isPresented: Binding(get: { pendingPilot != nil }, set: { if !$0 { pendingPilot = nil } }),
                                    titleVisibility: .visible) {
                    if let pendingPilot, !(pendingPilot == .pdm && pumpCutInProgress) {
                        Button(pendingPilot == .loop ? "Oui, Loop pilote la pompe" : "Oui, le PDM pilote") {
                            let apply = {
                                PumpPilotStore().set(pendingPilot)
                                pilot = pendingPilot
                            }
                            self.pendingPilot = nil
                            // Loop en semi-fermée ou fermée : le choix fait partir l'envoi automatique.
                            // Jugé sur le mode CHOISI : pendant une panne de capteur, le mode en vigueur est « ouverte » mais le
                            // mode choisi revient dès que le capteur est rétabli.
                            let chosen = LoopModeStore().chosenMode
                            if pendingPilot == .loop && chosen != .open {
                                authenticate("Loop va piloter la pompe en \(chosen.title.lowercased())", then: apply)
                            } else {
                                apply()
                            }
                        }
                    }
                    Button("Annuler", role: .cancel) { pendingPilot = nil }
                } message: {
                    Text(pendingPilot == .loop
                         ? (model.mode == .open
                            ? "Loop enverra à la pompe les bolus que tu valides. Ne choisis Loop que si la pompe est appairée à Loop et plus au PDM."
                            : "Loop enverra à la pompe les bolus que tu valides et, en \(model.mode.title.lowercased()), de l'insuline automatiquement (\(algorithm.title.lowercased())). Ne choisis Loop que si la pompe est appairée à Loop et plus au PDM. Confirmation par Face ID.")
                         : pumpCutInProgress
                         ? "Une coupure de basale envoyée par Loop à la pompe est en cours : reprends d'abord la basale depuis Loop, sinon Loop compterait la pompe arrêtée sans fin."
                         : "Loop n'enverra plus rien à la pompe. Les bolus saisis dans Loop seront notés comme faits au PDM.")
                }
            } header: {
                Text("Pompe")
            } footer: {
                Text(pilot.summary)
            }

            // Toujours visible, même pompe sur le PDM : l'algorithme se choisit avant l'appairage, pour qu'il pilote
            // dès que Loop prend la main.
            do {
                Section {
                    ForEach(AutomaticAlgorithm.allCases) { candidate in
                        Button {
                            guard candidate.isAvailable, candidate != algorithm else { return }
                            let apply = {
                                AutomaticAlgorithmStore().set(candidate)
                                algorithm = AutomaticAlgorithmStore().algorithm
                            }
                            // Semi-fermée ou fermée : le nouvel algorithme pilote aussitôt la pompe.
                            if LoopModeStore().chosenMode != .open && pilot == .loop {
                                authenticate("Changer l'algorithme qui pilote la pompe", then: apply)
                            } else {
                                apply()
                            }
                        } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(candidate.title)
                                            .foregroundStyle(candidate.isAvailable ? .primary : .secondary)
                                        if !candidate.isAvailable {
                                            Text("BIENTÔT").font(.caption2.weight(.heavy)).foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(candidate.summary).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if candidate == algorithm {
                                    Image(systemName: "checkmark").accessibilityLabel("Algorithme en vigueur")
                                }
                            }
                        }
                        .disabled(!candidate.isAvailable)
                    }
                } header: {
                    Text("Algorithme en semi-fermée et fermée")
                } footer: {
                    if pilot != .loop {
                        Text("La pompe est sur le PDM : l'algorithme choisi pilotera dès que Loop prendra la main (appairage du patch).")
                    }
                }
            }

            Section {
                ForEach(LoopMode.allCases) { mode in
                    Button {
                        if mode != model.mode { pending = mode }
                    } label: {
                        HStack(alignment: .top) {
                            Circle().fill(mode.tint.color).frame(width: 12, height: 12).padding(.top, 4)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(mode.title).foregroundStyle(.primary)
                                    if LoopModePolicy.isSimulation(mode, pumpSimulated: pumpSimulated,
                                                                   automaticDeliveryAllowed: automaticDeliveryAllowed) {
                                        Text("SIMULATION").font(.caption2.weight(.heavy)).foregroundStyle(mode.tint.color)
                                    }
                                }
                                Text(mode.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if mode == model.mode {
                                Image(systemName: "checkmark").foregroundStyle(mode.tint.color)
                                    .accessibilityLabel("Mode en vigueur")
                            }
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !pumpSimulated && automaticDeliveryAllowed {
                        Text("Semi-fermée et Fermée : Loop envoie lui-même l'insuline à la pompe (\(algorithm.title.lowercased())). Le fantôme continue de simuler à côté, dans son onglet.")
                    } else {
                        Text("Semi-fermée et Fermée sont des simulations : l'algorithme joue dans l'onglet Fantôme, aucune insuline n'est envoyée par Loop.")
                    }
                    if pumpSimulated {
                        Text("Pompe simulée : le PDM pilote la vraie pompe.")
                    }
                }
            }
        }
        .navigationTitle("Mode de boucle")
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(get: { pending != nil },
                                                                             set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            if let pending, let confirmation {
                Button(confirmation.button) {
                    self.pending = nil
                    if LoopModePolicy.deliversAutomatically(pending, pumpSimulated: pumpSimulated,
                                                            automaticDeliveryAllowed: automaticDeliveryAllowed) {
                        authenticate("Loop va envoyer de l'insuline automatiquement") { model.choose(pending) }
                    } else {
                        model.choose(pending)
                    }
                }
            }
            Button("Annuler", role: .cancel) { pending = nil }
        } message: {
            Text(confirmation?.message ?? "")
        }
        .alert(authenticationError ?? "", isPresented: Binding(get: { authenticationError != nil },
                                                                 set: { if !$0 { authenticationError = nil } })) {
            Button("OK", role: .cancel) { authenticationError = nil }
        }
    }

    private var confirmation: (title: String, message: String, button: String)? {
        pending.map { LoopModePolicy.confirmation(to: $0, pumpSimulated: pumpSimulated,
                                                  automaticDeliveryAllowed: automaticDeliveryAllowed) }
    }
}
