import SwiftUI
import UIKit

/// Vaisselle de la maison (15/11/2026) : chaque assiette, bol ou verre avec ses mesures et sa photo. L'analyse des
/// photos de repas s'en sert comme repère de taille pour estimer les quantités.
struct Tableware: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case plate, bowl, glass, other
        var id: String { rawValue }
        var label: String {
            switch self {
            case .plate: "Assiette"
            case .bowl: "Bol"
            case .glass: "Verre"
            case .other: "Autre"
            }
        }
        var symbol: String {
            switch self {
            case .plate: "circle.circle"
            case .bowl: "cup.and.saucer"
            case .glass: "wineglass"
            case .other: "fork.knife"
            }
        }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.plate
    /// Diamètre extérieur, en cm.
    var diameterCm: Double?
    /// Profondeur intérieure, en cm.
    var depthCm: Double?
    /// Contenance à ras bord, en mL.
    var volumeMl: Double?
    var hasPhoto = false

    /// Description donnée à l'analyse photo. Vide sans aucune mesure : une vaisselle sans mesure n'est pas un repère.
    var promptLine: String? {
        var measures: [String] = []
        if let diameterCm, diameterCm > 0 { measures.append("diamètre \(diameterCm.fr(1)) cm") }
        if let depthCm, depthCm > 0 { measures.append("profondeur \(depthCm.fr(1)) cm") }
        if let volumeMl, volumeMl > 0 { measures.append("contenance \(volumeMl.fr(0)) mL") }
        guard !measures.isEmpty else { return nil }
        let label = name.trimmingCharacters(in: .whitespaces).isEmpty ? kind.label : name
        // Nom saisi : donnée, ramenée à une ligne courte sans caractère de contrôle.
        let safe = String(label.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(60))
        return "\(kind.label) « \(safe) » : " + measures.joined(separator: ", ")
    }

    var summary: String {
        var parts: [String] = []
        if let diameterCm, diameterCm > 0 { parts.append("⌀ \(diameterCm.fr(1)) cm") }
        if let depthCm, depthCm > 0 { parts.append("prof. \(depthCm.fr(1)) cm") }
        if let volumeMl, volumeMl > 0 { parts.append("\(volumeMl.fr(0)) mL") }
        return parts.isEmpty ? "Mesures à saisir" : parts.joined(separator: " · ")
    }
}

/// Fichiers de la vaisselle : `vaisselle.json` et une petite photo par pièce, dans les documents de l'app.
enum TablewareStore {
    /// Photos de vaisselle jointes à une analyse, au plus (chaque photo jointe coûte des jetons).
    static let maxPhotosSent = 6
    private static let photoSide: CGFloat = 640

    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Vaisselle", isDirectory: true)
    }
    private static var listURL: URL { folder.appendingPathComponent("vaisselle.json") }
    private static func photoURL(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).jpg") }

    static func load() -> [Tableware] {
        guard let data = try? Data(contentsOf: listURL) else { return [] }
        return (try? JSONDecoder().decode([Tableware].self, from: data)) ?? []
    }

    @discardableResult
    static func save(_ items: [Tableware]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: listURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func photo(_ id: UUID) -> UIImage? {
        (try? Data(contentsOf: photoURL(id))).flatMap(UIImage.init(data:))
    }

    /// Photo réduite et enregistrée. Faux si l'écriture échoue.
    static func setPhoto(_ image: UIImage, for id: UUID) -> Bool {
        let scale = min(1, photoSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let small = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = small.jpegData(compressionQuality: 0.6) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: photoURL(id), options: .atomic)) != nil
    }

    static func removePhoto(_ id: UUID) {
        try? FileManager.default.removeItem(at: photoURL(id))
    }

    /// Repères pour une analyse : les pièces qui ont au moins une mesure, avec leur photo quand elle existe.
    static func references() -> [(line: String, photo: UIImage?)] {
        // Module déconnecté : aucun repère de vaisselle n'est envoyé.
        guard AppModule.tableware.isConnected else { return [] }
        var photos = 0
        return load().compactMap { item in
            guard let line = item.promptLine else { return nil }
            var image: UIImage?
            if item.hasPhoto, photos < maxPhotosSent, let stored = photo(item.id) {
                image = stored
                photos += 1
            }
            return (line, image)
        }
    }
}

/// Configuration › Vaisselle de la maison.
struct TablewareSettingsView: View {
    @State private var items = TablewareStore.load()
    @State private var editing: Tableware?
    @State private var saveFailed = false

    var body: some View {
        List {
            Section {
                ForEach(items) { item in
                    Button {
                        editing = item
                    } label: {
                        HStack(spacing: 12) {
                            if item.hasPhoto, let photo = TablewareStore.photo(item.id) {
                                Image(uiImage: photo).resizable().scaledToFill()
                                    .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                Image(systemName: item.kind.symbol).font(.title2)
                                    .frame(width: 48, height: 48)
                                    .background(Theme.neutralSoft, in: RoundedRectangle(cornerRadius: 8))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name.isEmpty ? item.kind.label : item.name).font(.headline).foregroundStyle(.primary)
                                Text(item.summary).font(.caption)
                                    .foregroundStyle(item.promptLine == nil ? Color.orange : Color.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { TablewareStore.removePhoto(items[index].id) }
                    items.remove(atOffsets: offsets)
                    saveFailed = !TablewareStore.save(items)
                }
                Button {
                    editing = Tableware()
                } label: {
                    Label("Ajouter une assiette, un bol ou un verre", systemImage: "plus")
                }
            } footer: {
                Text("Photographie chaque pièce et saisis ses mesures. Quand tu prends un repas en photo, l'analyse reconnaît ta vaisselle et s'en sert pour estimer les quantités. Au restaurant, pose une carte bancaire à côté du plat.")
            }
            if saveFailed {
                Section {
                    Label("L'enregistrement a échoué. Réessaie.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        .themedList()
        .navigationTitle("Vaisselle de la maison")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { item in
            TablewareEditor(item: item) { saved in
                if let index = items.firstIndex(where: { $0.id == saved.id }) { items[index] = saved } else { items.append(saved) }
                saveFailed = !TablewareStore.save(items)
            }
        }
    }
}

private struct TablewareEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: Tableware
    let onSave: (Tableware) -> Void
    @State private var photo: UIImage?
    @State private var takingPhoto = false
    @FocusState private var keyboardFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nom (ex. grande assiette blanche)", text: $item.name)
                    Picker("Type", selection: $item.kind) {
                        ForEach(Tableware.Kind.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section {
                    measure("Diamètre", unit: "cm", value: $item.diameterCm)
                    measure("Profondeur", unit: "cm", value: $item.depthCm)
                    measure("Contenance", unit: "mL", value: $item.volumeMl)
                } header: {
                    Text("Mesures")
                } footer: {
                    Text("Diamètre d'un bord à l'autre. Pour un bol ou un verre, la profondeur ou la contenance (remplis-le d'eau avec un verre doseur).")
                }
                Section("Photo") {
                    if let shown = photo ?? (item.hasPhoto ? TablewareStore.photo(item.id) : nil) {
                        Image(uiImage: shown).resizable().scaledToFit().frame(maxHeight: 180)
                            .frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    Button {
                        takingPhoto = true
                    } label: {
                        Label(item.hasPhoto || photo != nil ? "Reprendre la photo" : "Prendre la photo", systemImage: "camera")
                    }
                }
            }
            .themedList()
            .navigationTitle("Vaisselle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        if let photo { item.hasPhoto = TablewareStore.setPhoto(photo, for: item.id) }
                        onSave(item)
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { keyboardFocused = false }
                }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker { image in
                    takingPhoto = false
                    if let image { photo = image }
                }
                .ignoresSafeArea()
            }
        }
    }

    private func measure(_ title: String, unit: String, value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("—", value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .focused($keyboardFocused)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}
