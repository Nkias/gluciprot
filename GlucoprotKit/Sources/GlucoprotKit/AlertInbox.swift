import SwiftUI

/// Message d'alerte gardé à l'écran jusqu'à ce qu'on le ferme. Chaque alerte envoyée en notification (actions de la
/// boucle de Loop, prévision d'hypo ou d'hyper) s'affiche aussi en haut de l'écran Repas, dans Gluciprote seule
/// comme dans Loop : une notification vue sur la montre se retrouve à l'ouverture de l'app.
public struct InboxMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case hypo, hyper, loopAction, other
    }

    public var id: String
    public var date: Date
    public var kind: Kind
    public var title: String
    public var body: String
    /// Alerte qui sonne : affichée en couleur.
    public var urgent: Bool
    /// Même origine (une alerte de prévision, ou une action courante de Loop, par type) : le nouveau message remplace
    /// l'ancien.
    public var group: String?

    public init(id: String = UUID().uuidString, date: Date = .now, kind: Kind, title: String, body: String,
                urgent: Bool, group: String? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.title = title
        self.body = body
        self.urgent = urgent
        self.group = group
    }
}

/// Messages rangés dans l'App Group : l'alerte part souvent de Loop, et Gluciprote seule doit la montrer aussi.
/// Les messages et les fermetures sont sous deux clés distinctes : l'envoi (boucle, alertes) n'écrit que la liste
/// des messages, la fermeture (écran) que celle des fermetures. Les deux apps ne réécrivent donc jamais la même liste
/// pour deux raisons différentes (le verrou ne protège qu'une app).
public enum AlertInbox {
    static let listKey = "glucoprot.inbox.messages"
    static let dismissedKey = "glucoprot.inbox.dismissed"
    /// Messages gardés, fermés ou non. Au-delà, les fermés partent d'abord, puis les plus anciens.
    static let limit = 60
    /// Alertes de prévision : les deux apps calculent les mêmes ; un message du même groupe arrivé depuis moins
    /// longtemps est un doublon de l'autre app, ignoré.
    public static let duplicateWindow: TimeInterval = 10 * 60
    /// Au-delà, un message est ancien : grisé, la situation a pu changer depuis.
    static let staleAge: TimeInterval = 60 * 60
    /// Écran à redessiner : nouveau message ou fermeture, dans cette app.
    public static let changed = Notification.Name("glucoprot.inbox.changed")

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppGroup.identifier) }
    private static let lock = NSLock()

    static func load(_ defaults: UserDefaults?) -> [InboxMessage] {
        decoded(defaults) ?? []
    }

    /// Nil si la liste enregistrée est illisible (version plus récente de l'app) : rien n'est alors réécrit.
    private static func decoded(_ defaults: UserDefaults?) -> [InboxMessage]? {
        guard let data = defaults?.data(forKey: listKey) else { return [] }
        return try? JSONDecoder().decode([InboxMessage].self, from: data)
    }

    static func dismissedIDs(_ defaults: UserDefaults?) -> Set<String> {
        Set(defaults?.stringArray(forKey: dismissedKey) ?? [])
    }

    /// Nouveau message. Il remplace le message du même groupe ; avec `duplicateWindow`, un message du même groupe
    /// arrivé depuis moins longtemps le rend inutile (doublon de l'autre app).
    public static func post(_ message: InboxMessage, duplicateWindow: TimeInterval? = nil) {
        post(message, duplicateWindow: duplicateWindow, defaults: defaults)
    }

    static func post(_ message: InboxMessage, duplicateWindow: TimeInterval? = nil, defaults: UserDefaults?) {
        let written: Bool = lock.withLock {
            guard var all = decoded(defaults) else { return false }
            if let group = message.group {
                if let duplicateWindow,
                   all.contains(where: { $0.group == group && abs(message.date.timeIntervalSince($0.date)) < duplicateWindow }) {
                    return false
                }
                all.removeAll { $0.group == group }
            }
            all.removeAll { $0.id == message.id }
            all.append(message)
            all.sort { $0.date < $1.date }
            // Trop de messages : les fermés partent d'abord, puis les plus anciens.
            if all.count > limit {
                let dismissed = dismissedIDs(defaults)
                var excess = all.count - limit
                all.removeAll { message in
                    guard excess > 0, dismissed.contains(message.id) else { return false }
                    excess -= 1
                    return true
                }
                all.removeFirst(min(excess, all.count))
            }
            guard let data = try? JSONEncoder().encode(all) else { return false }
            defaults?.set(data, forKey: listKey)
            return true
        }
        if written { notifyChanged() }
    }

    /// Les écrans se redessinent sur le fil principal (la boucle de Loop écrit depuis sa propre file).
    private static func notifyChanged() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }

    /// Messages pas encore fermés, du plus récent au plus ancien.
    public static var unread: [InboxMessage] { unread(defaults: defaults) }

    static func unread(defaults: UserDefaults?) -> [InboxMessage] {
        let dismissed = dismissedIDs(defaults)
        return load(defaults).filter { !dismissed.contains($0.id) }.sorted { $0.date > $1.date }
    }

    public static func dismiss(_ ids: [String]) {
        dismiss(ids, defaults: defaults)
    }

    static func dismiss(_ ids: [String], defaults: UserDefaults?) {
        lock.withLock {
            // Fermetures de messages qui n'existent plus : oubliées.
            let known = Set(load(defaults).map(\.id))
            let dismissed = dismissedIDs(defaults).union(ids).filter(known.contains)
            defaults?.set(dismissed.sorted(), forKey: dismissedKey)
        }
        notifyChanged()
    }
}

extension ForecastAlert {
    /// Message gardé à l'écran pour cette alerte de prévision.
    var inboxMessage: InboxMessage {
        let kind: InboxMessage.Kind
        switch self.kind {
        case .hypoNow, .hypo, .fastFall: kind = .hypo
        case .hyper, .fastRise, .aboveExpected, .pumpFailure: kind = .hyper
        case .restingHeartHigh, .lowNightOxygen, .heartEvent: kind = .other
        }
        return InboxMessage(kind: kind, title: title,
                            body: message + (causes.first.map { "\nCause possible : \($0)" } ?? ""),
                            urgent: isLow || self.kind == .pumpFailure, group: "forecast.\(self.kind.rawValue)")
    }
}

/// Haut de l'écran Repas : les messages d'alerte pas encore fermés. Chacun reste jusqu'à ce qu'on touche sa croix ;
/// « Tout fermer » quand il y en a plusieurs. Au-delà de trois, les plus anciens sont repliés. Après `staleAge`, un
/// message passe en gris avec son âge : il n'est plus d'actualité (une cause « bolus il y a 1 h » ne l'est plus).
/// Les messages sont chargés par l'écran (`alertInboxUpdates`) : une section vide n'apparaît jamais dans une liste,
/// elle ne pourrait donc pas se charger elle-même.
struct AlertInboxBanner: View {
    let messages: [InboxMessage]
    @State private var expanded = false
    /// Heure des âges affichés, avancée chaque minute (un message devient ancien sans nouvelle donnée).
    @State private var now = Date.now

    /// Messages montrés sans déplier.
    private static let folded = 3

    var body: some View {
        Group {
            if !messages.isEmpty {
                Section {
                    ForEach(expanded ? messages : Array(messages.prefix(Self.folded))) { message in
                        row(message)
                    }
                    if messages.count > Self.folded {
                        Button(expanded ? "Replier" : "Voir les \(messages.count - Self.folded) autres messages") {
                            expanded.toggle()
                        }
                        .font(.subheadline)
                    }
                } header: {
                    HStack {
                        Text(messages.count == 1 ? "Message" : "\(messages.count) messages")
                        Spacer()
                        if messages.count > 1 {
                            Button("Tout fermer") { AlertInbox.dismiss(messages.map(\.id)) }
                                .font(.subheadline)
                                .textCase(nil)
                        }
                    }
                }
            }
        }
        .onChange(of: messages.count) { _, count in
            if count <= Self.folded { expanded = false }
        }
        .task {
            while !Task.isCancelled {
                now = .now
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func row(_ message: InboxMessage) -> some View {
        let stale = now.timeIntervalSince(message.date) > AlertInbox.staleAge
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(message.kind))
                .font(.title3)
                .foregroundStyle(stale ? .gray : color(message))
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(message.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(stale ? .secondary : .primary)
                Text(message.body)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(Self.timeText(message.date, now: now) + (stale ? " · ancien, la situation a pu changer" : ""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                AlertInbox.dismiss([message.id])
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Fermer")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
        .listRowBackground(stale ? Color.gray.opacity(0.08) : color(message).opacity(message.urgent ? 0.22 : 0.10))
    }

    /// « 21:09 · il y a 25 min », « 17:02 · il y a 4 h », « 6 nov. 20:15 ».
    static func timeText(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        guard calendar.isDate(date, inSameDayAs: now) else {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        let age = minutes < 1 ? "à l'instant" : minutes < 60 ? "il y a \(minutes) min" : "il y a \(minutes / 60) h"
        return date.formatted(date: .omitted, time: .shortened) + " · " + age
    }

    private func icon(_ kind: InboxMessage.Kind) -> String {
        switch kind {
        case .hypo: return "arrow.down.circle.fill"
        case .hyper: return "arrow.up.circle.fill"
        case .loopAction: return "bolt.circle.fill"
        case .other: return "bell.circle.fill"
        }
    }

    private func color(_ message: InboxMessage) -> Color {
        switch message.kind {
        case .hypo: return .red
        case .hyper: return .orange
        case .loopAction: return message.urgent ? .orange : .blue
        case .other: return .gray
        }
    }
}

/// Tient `messages` à jour : à l'apparition de l'écran, au retour au premier plan, à chaque message ou fermeture
/// dans cette app, et chaque minute (l'autre app, Loop ou Gluciprote seule, a pu en écrire un).
private struct AlertInboxUpdates: ViewModifier {
    @Binding var messages: [InboxMessage]
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear(perform: reload)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AlertInbox.changed)) { _ in reload() }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    if scenePhase == .active { reload() }
                }
            }
    }

    private func reload() {
        let fresh = AlertInbox.unread
        if fresh != messages { messages = fresh }
    }
}

extension View {
    func alertInboxUpdates(_ messages: Binding<[InboxMessage]>) -> some View {
        modifier(AlertInboxUpdates(messages: messages))
    }
}
