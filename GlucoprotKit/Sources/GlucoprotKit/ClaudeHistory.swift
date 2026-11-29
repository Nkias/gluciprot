import SwiftUI
import UIKit

/// Réponse de Claude gardée sur l'iPhone, pour la relire sans redemander (ni repayer) l'analyse.
struct ClaudeEntry: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case plate, food, coach, analysis

        var id: String { rawValue }

        var label: String {
            switch self {
            case .plate: "Assiettes"
            case .food: "Aliments"
            case .coach: "Explications"
            case .analysis: "Analyses"
            }
        }

        var symbol: String {
            switch self {
            case .plate: "camera.fill"
            case .food: "carrot.fill"
            case .coach: "sparkles"
            case .analysis: "chart.bar.doc.horizontal"
            }
        }
    }

    /// Bloc de la réponse : un titre et ses lignes.
    struct Part: Codable, Hashable {
        var title: String
        var lines: [String]
    }

    var id = UUID()
    var date = Date()
    var kind: Kind
    var title: String
    /// Modèle utilisé (Sonnet, Haiku…).
    var model: String
    /// Ce que la personne a ajouté à sa demande (ingrédients, alerte en cours).
    var request: String?
    var parts: [Part]
    /// Repas expliqué, pour réafficher l'explication en rouvrant son analyse.
    var mealID: UUID?
    var advice: CoachAdvice?
    var hasImage = false
}

/// Historique des réponses de l'IA, à part de `glucoprot.json` : les photos pèsent lourd
/// et n'ont pas leur place dans les sauvegardes.
@Observable
final class ClaudeHistory {
    static let shared = ClaudeHistory()

    private(set) var entries: [ClaudeEntry] = []

    /// Côté le plus long des photos gardées : assez pour les reconnaître et les réanalyser.
    private static let imageSide: CGFloat = 1280

    /// Date du fichier à notre dernière lecture ou écriture : plus récente, l'autre app l'a modifié.
    @ObservationIgnored private var lastSync: Date?

    private static var localFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("claude-history", isDirectory: true)
    }
    /// Avec Loop sur le même iPhone, l'historique et ses photos sont partagés, comme le Store.
    private static var folder: URL {
        Store.sharedURL.map { $0.deletingLastPathComponent().appendingPathComponent("claude-history", isDirectory: true) } ?? localFolder
    }
    private static var fileURL: URL { folder.appendingPathComponent("history.json") }
    private static var fileDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private init() {
        Self.prepareSharedFolder()
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([ClaudeEntry].self, from: data) {
            entries = saved
        }
        lastSync = Self.fileDate
    }

    /// Une seule fois par app : ajoute ses réponses et leurs photos à l'historique partagé.
    /// L'historique propre reste en place, comme le fichier du Store.
    private static func prepareSharedFolder() {
        let flag = "claudeHistory.shared.merged"
        let manager = FileManager.default
        guard folder != localFolder, !UserDefaults.standard.bool(forKey: flag) else { return }
        defer { UserDefaults.standard.set(true, forKey: flag) }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        let local = (try? Data(contentsOf: localFolder.appendingPathComponent("history.json")))
            .flatMap { try? decoder.decode([ClaudeEntry].self, from: $0) } ?? []
        guard !local.isEmpty else { return }
        let shared = (try? Data(contentsOf: fileURL)).flatMap { try? decoder.decode([ClaudeEntry].self, from: $0) } ?? []
        let known = Set(shared.map(\.id))
        let added = local.filter { !known.contains($0.id) }
        for entry in added where entry.hasImage {
            let name = "\(entry.id.uuidString).jpg"
            try? manager.copyItem(at: localFolder.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        let merged = (shared + added).sorted { $0.date > $1.date }
        guard let data = try? JSONEncoder().encode(merged) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Relit l'historique si l'autre app (Loop ou Gluciprote) l'a modifié depuis notre dernier passage.
    func reloadIfChanged() {
        guard let date = Self.fileDate, date > lastSync ?? .distantPast,
              let data = try? Data(contentsOf: Self.fileURL),
              let saved = try? JSONDecoder().decode([ClaudeEntry].self, from: data)
        else { return }
        entries = saved
        lastSync = date
    }

    /// Ajoute une réponse en tête de l'historique, avec sa photo s'il y en a une.
    func add(_ entry: ClaudeEntry, image: UIImage? = nil) {
        reloadIfChanged()
        var entry = entry
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let image, let data = Self.resized(image).jpegData(compressionQuality: 0.7),
           (try? data.write(to: imageURL(entry.id), options: .atomic)) != nil {
            entry.hasImage = true
        }
        entries.insert(entry, at: 0)
        save()
    }

    func delete(_ entry: ClaudeEntry) {
        reloadIfChanged()
        entries.removeAll { $0.id == entry.id }
        try? FileManager.default.removeItem(at: imageURL(entry.id))
        save()
    }

    func image(for entry: ClaudeEntry) -> UIImage? {
        guard entry.hasImage else { return nil }
        return UIImage(contentsOfFile: imageURL(entry.id).path)
    }

    /// Dernière explication de Claude pour ce repas.
    func latestAdvice(for mealID: UUID) -> ClaudeEntry? {
        entries.first { $0.kind == .coach && $0.mealID == mealID && $0.advice != nil }
    }

    /// Réponses accompagnées d'une photo, de la plus récente à la plus ancienne.
    var withImages: [ClaudeEntry] { entries.filter(\.hasImage) }

    private func imageURL(_ id: UUID) -> URL {
        Self.folder.appendingPathComponent("\(id.uuidString).jpg")
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
        lastSync = Self.fileDate
    }

    private static func resized(_ image: UIImage) -> UIImage {
        let side = max(image.size.width, image.size.height)
        guard side > imageSide else { return image }
        let scale = imageSide / side
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

// MARK: - Écrans

/// Liste des réponses de Claude, filtrable par type.
struct ClaudeHistoryView: View {
    @State private var kind: ClaudeEntry.Kind?
    private let history = ClaudeHistory.shared

    var body: some View {
        let entries = history.entries.filter { kind == nil || $0.kind == kind }
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button("Tout") { kind = nil }
                            .buttonStyle(ChipButtonStyle(selected: kind == nil))
                        ForEach(ClaudeEntry.Kind.allCases) { option in
                            Button {
                                kind = option
                            } label: {
                                Label(option.label, systemImage: option.symbol)
                            }
                            .buttonStyle(ChipButtonStyle(selected: kind == option))
                        }
                    }
                }
            } footer: {
                Text("Chaque réponse de l'IA est gardée sur cet iPhone, avec sa photo : tu peux la relire sans refaire la demande. Glisse vers la gauche pour en supprimer une.")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            ForEach(entries) { entry in
                NavigationLink {
                    ClaudeEntryView(entry: entry)
                } label: {
                    ClaudeEntryRow(entry: entry)
                }
            }
            .onDelete { offsets in
                offsets.map { entries[$0] }.forEach(history.delete)
            }
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView(
                    "Aucune réponse",
                    systemImage: "sparkles",
                    description: Text("Les analyses de photos et les explications de l'IA apparaîtront ici.")
                )
            }
        }
        .themedList()
        .navigationTitle("Historique de l'IA")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ClaudeEntryRow: View {
    let entry: ClaudeEntry

    var body: some View {
        HStack(spacing: 12) {
            if let image = ClaudeHistory.shared.image(for: entry) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: entry.kind.symbol)
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 48, height: 48)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(2)
                Text("\(entry.date.formatted(date: .abbreviated, time: .shortened)) · \(entry.model)")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
    }
}

/// Une réponse de Claude, telle qu'elle a été reçue.
struct ClaudeEntryView: View {
    let entry: ClaudeEntry
    @State private var creatingFood = false

    var body: some View {
        let image = ClaudeHistory.shared.image(for: entry)
        List {
            if let image {
                Section {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 260)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Button {
                        creatingFood = true
                    } label: {
                        Label("Créer un aliment avec cette photo", systemImage: "carrot.fill")
                    }
                }
            }
            if let request = entry.request, !request.isEmpty {
                Section("Ta demande") {
                    Text(request).font(.subheadline)
                }
            }
            ForEach(entry.parts, id: \.self) { part in
                Section(part.title) {
                    ForEach(part.lines, id: \.self) { line in
                        Text(markdown(line))
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Section {
                LabeledContent("Date", value: entry.date.formatted(date: .complete, time: .shortened))
                LabeledContent("Modèle", value: entry.model)
            } footer: {
                Text("Réponse gardée telle que l'IA l'a donnée : vérifie toujours les valeurs avant de t'en servir.")
            }
        }
        .themedList()
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $creatingFood) {
            if let image {
                FoodPhotoView(image: image)
            }
        }
    }
}

// MARK: - Mise en forme des réponses

/// Gras et italique des réponses de Claude ; texte brut si la mise en forme est invalide.
/// Les liens sont retirés : la réponse peut reprendre des noms d'aliments venus d'Open Food Facts,
/// base modifiable par tous, et un lien piégé ne doit pas devenir cliquable.
func markdown(_ text: String) -> AttributedString {
    guard var attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
        return AttributedString(text)
    }
    for run in attributed.runs where run.link != nil {
        attributed[run.range].link = nil
    }
    return attributed
}

extension ClaudeEntry {
    static func plate(_ estimate: PlateEstimate, model: PlateModel, provider: AIProvider) -> ClaudeEntry {
        let carbs = estimate.items.reduce(0) { $0 + $1.grams * $1.carbsPer100g / 100 }
        let lines = estimate.items.map { item in
            "\(item.name) : \(item.grams.fr(0)) g, \((item.grams * item.carbsPer100g / 100).fr(0)) g de glucides (\(item.carbsPer100g.fr()) g / 100 g, confiance \(item.confidence))"
        }
        var parts = [Part(title: "Aliments reconnus", lines: lines.isEmpty ? ["Aucun aliment reconnu."] : lines)]
        if !estimate.notes.isEmpty { parts.append(Part(title: "Remarques", lines: [estimate.notes])) }
        return ClaudeEntry(
            kind: .plate,
            title: "Assiette · \(carbs.fr()) g de glucides",
            model: model.name(for: provider),
            parts: parts
        )
    }

    static func food(_ estimate: FoodPhotoEstimate, details: String, model: PlateModel, provider: AIProvider) -> ClaudeEntry {
        var values = [
            "Glucides : \(estimate.carbsPer100g.fr()) g",
            "Protéines : \(estimate.proteinPer100g.fr()) g",
            "Calories : \(estimate.kcalPer100g.fr(0)) kcal",
            "Sel : \(estimate.saltPer100g.fr(2)) g",
            "Lipides : \(estimate.fatPer100g.map { "\($0.fr()) g" } ?? "inconnus") · dont saturés : \(estimate.satFatPer100g.fr()) g · fibres : \(estimate.fiberPer100g.fr()) g",
        ]
        if estimate.servingGrams > 0 { values.append("Portion habituelle : \(estimate.servingGrams.fr(0)) g") }
        var parts = [Part(title: "Valeurs pour 100 g (confiance \(estimate.confidence))", lines: values)]
        if !estimate.notes.isEmpty { parts.append(Part(title: "Remarques", lines: [estimate.notes])) }
        let details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        return ClaudeEntry(
            kind: .food,
            title: estimate.name.isEmpty ? "Aliment" : estimate.name,
            model: model.name(for: provider),
            request: details.isEmpty ? nil : details,
            parts: parts
        )
    }

    static func analysis(_ text: String, request: AnalysisRequest, provider: AIProvider) -> ClaudeEntry {
        // Un bloc par paragraphe, pour garder la mise en forme de la réponse.
        let paragraphs = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return ClaudeEntry(
            kind: .analysis,
            title: request.title,
            model: PlateModel.sonnet.name(for: provider),
            request: request.instructions,
            parts: [Part(title: "Réponse de l'IA", lines: paragraphs)]
        )
    }

    static func coach(_ advice: CoachAdvice, meal: Meal, alert: ForecastAlert?, provider: AIProvider) -> ClaudeEntry {
        let parts = [
            Part(title: "Résumé", lines: [advice.summary]),
            Part(title: "Pourquoi", lines: advice.causes),
            Part(title: "Tes habitudes", lines: advice.patterns),
            Part(title: "Pour la prochaine fois", lines: advice.tips),
            Part(title: "Questions", lines: advice.questions),
        ].filter { !$0.lines.isEmpty && !($0.lines.first ?? "").isEmpty }
        return ClaudeEntry(
            kind: .coach,
            title: "Repas du \(meal.date.formatted(date: .abbreviated, time: .shortened))",
            model: PlateModel.sonnet.name(for: provider),
            request: alert.map { "Alerte : \($0.message)" },
            parts: parts,
            mealID: meal.id,
            advice: advice
        )
    }
}
