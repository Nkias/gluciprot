import SwiftUI

/// Réglages du traitement modifiés dans une des deux apps du même iPhone : l'autre relit aussitôt le fichier partagé
/// (dans Loop, `observeSettings` envoie alors la modification à Loop). Notification Darwin, sans contenu.
enum TherapySyncSignal {
    static let darwinName = "fr.webup.glucoprot.therapy.changed"

    /// Après l'enregistrement de réglages qui changent ce que Loop reçoit (`Store.settings`).
    static func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(darwinName as CFString), nil, nil, true)
    }

    /// Une seule fois par app. Les notifications de l'app elle-même arrivent aussi : la relecture ne fait rien
    /// si le fichier n'a pas changé.
    @MainActor static func observe(_ handler: @escaping @MainActor () -> Void) {
        Self.handler = handler
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { TherapySyncSignal.handler?() }
            }
        }, darwinName as CFString, nil, .deliverImmediately)
    }

    @MainActor private static var handler: (@MainActor () -> Void)?
}

/// Dernier passage de la synchronisation avec Loop, lisible par Gluciprote seule (UserDefaults de l'App Group).
struct TherapySyncStatus: Codable, Equatable {
    /// Dernier envoi réussi, ou réglages déjà identiques.
    var date: Date?
    /// Refus de Loop ou de la pompe, ou valeur hors limites : rien n'a été envoyé.
    var error: String?

    private static let key = "glucoprot.loopTherapy.status"

    static var current: TherapySyncStatus? {
        get {
            UserDefaults(suiteName: AppGroup.identifier)?.data(forKey: key)
                .flatMap { try? JSONDecoder().decode(TherapySyncStatus.self, from: $0) }
        }
        set {
            UserDefaults(suiteName: AppGroup.identifier)?.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
        }
    }
}

/// Loop est utilisé sur cet iPhone : Gluciprote tourne dans Loop, ou Loop a donné signe de vie depuis moins de 24 h.
/// Les réglages du traitement suivent alors ceux de Loop (basale en une seule liste, durée d'action du modèle).
enum LoopPresence {
    static func isUsed(inLoop: Bool, now: Date = .now) -> Bool {
        inLoop || HealthSync.inLoopHeartbeat.map { now.timeIntervalSince($0) < 86_400 } == true
    }
}

/// Sous des réglages du traitement lus dans Loop : ils s'affichent dans Gluciprote et ne se modifient que dans Loop.
struct LoopOwnedNote: View {
    @Environment(\.loopBridge) private var loop

    var body: some View {
        if let loop {
            Button {
                loop.presentTherapySettings()
            } label: {
                Label("Modifier dans les réglages de Loop", systemImage: "arrow.up.forward.app")
            }
        } else {
            Label("Réglé dans Loop : ouvre Loop › Réglages pour le modifier.", systemImage: "lock.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// En tête des réglages du traitement : « Identique dans Loop · 21 h 04 », le refus de Loop en rouge, ou
/// « En attente de Loop » dans Gluciprote seule tant qu'un changement n'est pas confirmé.
struct TherapySyncStatusRow: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    /// Relu à l'apparition et à chaque modification : Gluciprote seule n'observe pas les UserDefaults de Loop.
    @State private var status = TherapySyncStatus.current

    var body: some View {
        Group {
            if let error = status?.error {
                Label(error, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(Theme.danger)
            } else if let date = status?.date, !waiting(since: date) {
                Label("Identique dans Loop · \(date.formatted(date: .omitted, time: .shortened))",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accent)
            } else {
                Label("En attente de Loop : ouvre Loop si ça dure.", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(.orange)
            }
        }
        .font(.subheadline)
        .onAppear { status = TherapySyncStatus.current }
        .task(id: LoopTherapy(settings: store.settings)) {
            // Laisse à Loop le temps de recevoir et d'appliquer (synchronisation 2 s après la saisie).
            for _ in 0..<6 {
                status = TherapySyncStatus.current
                try? await Task.sleep(for: .seconds(1))
            }
            status = TherapySyncStatus.current
        }
    }

    /// Gluciprote seule : le fichier partagé a été modifié après le dernier passage de Loop.
    private func waiting(since date: Date) -> Bool {
        guard loop == nil, let fileDate = Store.fileDate else { return false }
        return fileDate.timeIntervalSince(date) > 5
    }
}
