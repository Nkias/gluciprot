import SwiftUI
#if os(iOS)
import LocalAuthentication
#endif

// Onglet Log : chaque bolus et chaque basale, réels (envoyés par Loop ou déclarés) ou proposés et simulés par la
// boucle, jour par jour. Export CSV ; suppression seulement de ce qu'un export couvre.
// Un bolus de moins de 20 h qui n'est pas entré dans le corps par la pompe de Loop (stylo, PDM, simulateur) se retire
// de Loop par balayage, après Face ID. Un bolus délivré par la vraie pompe ne l'est jamais.

/// Issue du retrait d'un bolus déclaré dans Loop.
public enum DeclaredBolusRemoval: Equatable, Sendable {
    case removed
    /// Plus dans Loop (déjà effacé ailleurs).
    case notFound
    /// Bolus délivré par la vraie pompe (envoyé par Loop ou fait sur la pompe) : jamais retiré.
    case notManual
    case failed
}

@MainActor
public final class InsulinLogViewModel: ObservableObject {
    @Published public private(set) var rows: [InsulinLogRow] = []
    /// Totaux injectés par jour (01/12/2026) : début du jour → ligne d'en-tête.
    @Published public private(set) var dayTotals: [Date: String] = [:]
    /// Basale programmée à une heure donnée, branchée par Loop (nil : totaux de basale non calculés).
    nonisolated(unsafe) public static var scheduledBasalRate: ((Date) -> Double?)?
    @Published public private(set) var exportedThrough: Date?
    private let log: InsulinLog
    private let actions: LoopActionLog

    /// « Injecté : bolus 23,9 U (dont Loop 10 U), basale 9,2 U » pour chaque jour ; la basale sur 14 jours au plus.
    static func totals(entries: [InsulinLogEntry], now: Date) -> [Date: String] {
        let calendar = Calendar.current
        let days = Set(entries.map { calendar.startOfDay(for: $0.date) })
        var result: [Date: String] = [:]
        let n: (Double) -> String = { LoopActions.number($0) }
        for day in days {
            let end = day.addingTimeInterval(24 * 3600)
            let ofDay = entries.filter { ($0.end ?? $0.date) > day && $0.date < end }
            var basal: Double?
            if let rate = scheduledBasalRate, now.timeIntervalSince(day) < 14 * 24 * 3600 {
                basal = DayReportBuilder.build(dayStart: day, now: min(now, end), timeZone: .current, entries: ofDay,
                                               scheduledRate: rate, glucose: []).basalDelivered
            }
            let report = DayReportBuilder.build(dayStart: day, now: min(now, end), timeZone: .current,
                                                entries: ofDay.filter { $0.kind == .bolus }, scheduledRate: { _ in nil },
                                                glucose: [])
            let bolus = report.userBolusUnits + report.appBolusUnits
            var text = "Injecté : bolus \(n(bolus)) U"
            if report.appBolusUnits > 0 { text += " (dont Loop \(n(report.appBolusUnits)) U)" }
            if let basal { text += ", basale \(n(basal)) U" }
            result[day] = text
        }
        return result
    }

    nonisolated public init(log: InsulinLog = .shared, actions: LoopActionLog = .shared) {
        self.log = log
        self.actions = actions
    }

    /// Retire de Loop un bolus déclaré, par son identifiant de journal ; branché par Loop au lancement. Nil : la
    /// suppression n'est pas proposée.
    nonisolated(unsafe) public static var removeDeclaredBolus: ((String) async -> DeclaredBolusRemoval)?

    var canRemoveBolus: Bool { Self.removeDeclaredBolus != nil }

    /// Face ID (ou code de l'iPhone), puis retrait dans Loop. Renvoie le message à afficher.
    func removeBolus(_ row: InsulinLogRow) async -> String {
        guard let id = row.deletableBolusID(now: Date()), let remove = Self.removeDeclaredBolus else {
            return "Ce bolus ne peut plus être supprimé."
        }
        guard await Self.authenticate(reason: "Supprimer le \(row.summary.lowercased()) de \(row.date.formatted(date: .omitted, time: .shortened)) : Loop ne comptera plus cette insuline") else {
            return "Rien n'est supprimé : identification annulée."
        }
        let result = await remove(id)
        reload()
        switch result {
        case .removed: return "Bolus supprimé : Loop ne compte plus cette insuline."
        case .notFound: return "Ce bolus n'est déjà plus dans Loop."
        case .notManual: return "Ce bolus a été fait par la pompe : il ne peut pas être supprimé."
        case .failed: return "Suppression impossible, rien n'a changé. Réessaie dans un instant."
        }
    }

    private static func authenticate(reason: String) async -> Bool {
        #if os(iOS)
        let context = LAContext()
        // Face ID, avec le code de l'iPhone en secours (Face ID indisponible ou refusé plusieurs fois).
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
                continuation.resume(returning: ok)
            }
        }
        #else
        return false
        #endif
    }

    public func reload() {
        let entries = log.entries
        rows = InsulinLogRow.make(entries: entries, actions: actions.all)
        dayTotals = Self.totals(entries: entries, now: Date())
        exportedThrough = log.exportedThrough
    }

    /// Fichier CSV de tout le journal, écrit dans le dossier temporaire ; nil si l'écriture échoue.
    func exportFile(now: Date = Date()) -> (url: URL, through: Date)? {
        reload()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(InsulinLogCSV.fileName(now: now))
        do {
            try InsulinLogCSV.make(rows: rows).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        return (url, rows.last.map { max($0.date, now) } ?? now)
    }

    func exported(through: Date) {
        log.markExported(through: through)
        reload()
    }

    func purge(before cutoff: Date) -> String {
        defer { reload() }
        do {
            let count = try log.purge(before: cutoff)
            return count == 0 ? "Rien à supprimer avant cette date." : "\(count) ligne\(count > 1 ? "s" : "") supprimée\(count > 1 ? "s" : "")."
        } catch {
            return "Suppression refusée : exporte d'abord le journal."
        }
    }
}

@MainActor
public struct InsulinLogView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case injected = "Injecté", all = "Tout", bolus = "Bolus", basal = "Basale"
        var id: String { rawValue }
    }

    @StateObject private var model: InsulinLogViewModel
    @State private var filter = Filter.injected
    @State private var export: ExportItem?
    @State private var purgeDate = Date()
    @State private var confirmPurge = false
    @State private var message: String?
    private let ownNavigation: Bool

    struct ExportItem: Identifiable {
        let url: URL
        let through: Date
        var id: URL { url }
    }

    public init(model: InsulinLogViewModel = InsulinLogViewModel(), ownNavigation: Bool = true) {
        _model = StateObject(wrappedValue: model)
        self.ownNavigation = ownNavigation
    }

    public var body: some View {
        if ownNavigation {
            NavigationStack { content }
        } else {
            content
        }
    }

    private var filteredRows: [InsulinLogRow] {
        switch filter {
        case .injected: return model.rows.filter { [.injected, .applied, .declared, .uncertain].contains($0.delivery) }
        case .all: return model.rows
        case .bolus: return model.rows.filter { $0.category == .bolus }
        case .basal: return model.rows.filter { $0.category == .basal }
        }
    }

    /// Jours du plus récent au plus ancien, lignes du jour de la plus récente à la plus ancienne.
    private var days: [(day: Date, rows: [InsulinLogRow])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredRows) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.date > $1.date }) }
    }

    private var content: some View {
        List {
            Section {
                Picker("Afficher", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("✅ Injecté : délivré par la pompe. 🖊 Déclaré : fait au PDM ou au stylo et noté dans Loop. ❌ Pas envoyé : rien n'est parti. « Injecté » ne montre que l'insuline réellement donnée ; « Tout » montre aussi les décisions de la boucle. Un bolus déclaré ou simulé se supprime en le balayant vers la gauche, pendant 20 h ; jamais un bolus délivré par la pompe.")
            }
            if let report = DayReportStore.shared.latest {
                DayReportSection(report: report)
            }
            if days.isEmpty {
                Section { Text("Rien de noté pour l'instant.").foregroundStyle(.secondary) }
            }
            ForEach(days, id: \.day) { day in
                Section {
                    ForEach(day.rows) { row in
                        InsulinLogRowView(row: row)
                            // Balayage vers la gauche : Face ID demandé aussitôt, il tient lieu de confirmation.
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                if model.canRemoveBolus, row.deletableBolusID(now: Date()) != nil {
                                    Button("Supprimer", systemImage: "trash", role: .destructive) {
                                        Task { message = await model.removeBolus(row) }
                                    }
                                }
                            }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(day.day.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                        if let total = model.dayTotals[day.day] {
                            Text(total).font(.caption.weight(.semibold)).foregroundStyle(.green).textCase(nil)
                        }
                    }
                }
            }
            archiveSection
        }
        .navigationTitle("Log")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let file = model.exportFile() {
                        export = ExportItem(url: file.url, through: file.through)
                    } else {
                        message = "Export impossible : le fichier n'a pas pu être écrit."
                    }
                } label: {
                    Label("Exporter", systemImage: "square.and.arrow.up")
                }
            }
        }
        .onAppear {
            model.reload()
            purgeDate = defaultPurgeDate
        }
        .refreshable { model.reload() }
        #if os(iOS)
        .sheet(item: $export) { item in
            ExportSheet(url: item.url) { completed in
                export = nil
                if completed {
                    model.exported(through: item.through)
                    purgeDate = defaultPurgeDate
                    message = "Journal exporté : tout ce qui précède peut maintenant être supprimé si besoin."
                }
            }
        }
        #endif
        .confirmationDialog("Supprimer définitivement ?", isPresented: $confirmPurge, titleVisibility: .visible) {
            Button("Supprimer avant le \(purgeDate.formatted(date: .abbreviated, time: .omitted))", role: .destructive) {
                message = model.purge(before: Calendar.current.startOfDay(for: purgeDate))
            }
        } message: {
            Text("Les lignes d'avant cette date sont dans le dernier export, mais ne seront plus dans Loop.")
        }
        .alert("Log", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    /// Un an en arrière par défaut, jamais au-delà du dernier export.
    private var defaultPurgeDate: Date {
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
        guard let exported = model.exportedThrough else { return yearAgo }
        return min(yearAgo, exported)
    }

    @ViewBuilder
    private var archiveSection: some View {
        Section {
            if let exported = model.exportedThrough {
                LabeledContent("Dernier export", value: exported.formatted(date: .abbreviated, time: .shortened))
                DatePicker("Supprimer avant le", selection: $purgeDate, in: ...exported, displayedComponents: .date)
                Button("Supprimer les lignes anciennes", role: .destructive) { confirmPurge = true }
            } else {
                Text("Aucun export pour l'instant : rien ne peut être supprimé.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Archivage")
        } footer: {
            Text("Le journal est gardé sans limite. Exporte-le (CSV pour Excel ou Numbers) avant toute suppression ; seul ce qu'un export contient peut être supprimé.")
        }
    }
}

struct InsulinLogRowView: View {
    let row: InsulinLogRow

    private var deliveryColor: Color {
        switch row.delivery {
        case .injected, .applied: return .green
        case .declared: return .primary
        case .uncertain: return .orange
        case .notSent: return .red
        case .none: return .secondary
        }
    }

    private var tint: Color {
        if row.simulated { return .gray }
        if row.isRealDose { return row.category == .bolus ? .orange : .blue }
        return .secondary
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(row.date.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.monospacedDigit())
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: row.category == .bolus ? "syringe" : "waveform.path")
                        .foregroundStyle(tint)
                    Text(row.summary)
                        .font(.subheadline.weight(row.isRealDose ? .semibold : .regular))
                }
                HStack(spacing: 6) {
                    Text(row.origin)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tint)
                    Spacer(minLength: 4)
                    if let label = row.delivery.label {
                        Text(label)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(deliveryColor)
                    }
                }
                if !row.detail.isEmpty {
                    Text(row.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

#if os(iOS)
/// Partage du CSV ; `onFinish(true)` seulement si l'export est allé au bout (enregistré, envoyé).
struct ExportSheet: UIViewControllerRepresentable {
    let url: URL
    let onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // « Copier » ne garde rien de durable : ce n'est pas un export.
        controller.completionWithItemsHandler = { activity, completed, _, _ in
            onFinish(completed && activity != .copyToPasteboard)
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
