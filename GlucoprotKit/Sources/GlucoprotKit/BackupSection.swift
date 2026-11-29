import SwiftUI
import UniformTypeIdentifiers

/// Fichier de sauvegarde JSON remis au sélecteur de fichiers.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Sauvegarde envoyée par la feuille de partage (« Drive », Mail, AirDrop…),
/// pour les services absents du sélecteur de fichiers.
struct BackupFile: Transferable {
    var data: Data
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(file.name).json")
            try file.data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// Réglages › Sauvegarde : exporter toutes les données dans un fichier et les réimporter.
struct BackupSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loopBridge
    /// Export et import complets (dans Loop seulement) ; ses fenêtres sont posées sur la page par `BackupPage`.
    var fullBackupFlow: FullBackupFlow?
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false
    /// Sauvegarde choisie, en attente de confirmation avant de tout remplacer.
    @State private var pendingImport: Data?
    @State private var message: String?

    private var fileName: String {
        "glucoprot-\(Date.now.formatted(.iso8601.year().month().day()))"
    }

    var body: some View {
        // Dans Loop seulement : Gluciprote seule garde son export habituel, ci-dessous.
        if let fullBackupFlow {
            FullBackupSection(flow: fullBackupFlow)
        }
        Section {
            Button {
                do {
                    document = BackupDocument(data: try store.exportData())
                    exporting = true
                } catch {
                    message = "La sauvegarde n'a pas pu être créée."
                }
            } label: {
                Label("Exporter mes données", systemImage: "folder")
            }
            ShareLink(
                item: BackupFile(data: (try? store.exportData()) ?? Data(), name: fileName),
                preview: SharePreview("Sauvegarde Gluciprote")
            ) {
                Label("Partager la sauvegarde (Drive, mail…)", systemImage: "square.and.arrow.up")
            }
            Button {
                importing = true
            } label: {
                Label("Importer une sauvegarde", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("Sauvegarde")
        } footer: {
            Text("L'export crée un fichier avec tes repas, tes aliments, tes repas favoris et tes réglages. Range-le dans iCloud Drive pour le retrouver si tu supprimes l'app. L'import remplace toutes les données actuelles.")
        }

        Section {
            let count = store.addedFoods.count
            ShareLink(
                item: BackupFile(data: (try? store.exportAddedFoods()) ?? Data(), name: "glucoprot-aliments-\(Date.now.formatted(.iso8601.year().month().day()))"),
                preview: SharePreview("Aliments ajoutés Gluciprote")
            ) {
                Label("Exporter mes aliments ajoutés (\(count))", systemImage: "square.and.arrow.up.on.square")
            }
            .disabled(count == 0)
        } header: {
            Text("Aliments ajoutés")
        } footer: {
            Text("Crée un fichier avec les aliments scannés ou saisis sur cet iPhone. Envoie-le au Mac (AirDrop, mail) : ils seront ajoutés à la liste d'origine de l'app, pour tous les iPhones.")
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: fileName) { result in
            if case .success = result {
                message = "Sauvegarde enregistrée."
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                pendingImport = data
            } else {
                message = "Le fichier n'a pas pu être lu."
            }
        }
        .alert("Remplacer toutes les données ?", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        )) {
            Button("Importer", role: .destructive) {
                guard let data = pendingImport else { return }
                do {
                    try store.importData(data)
                    message = "Sauvegarde importée : \(store.meals.count) repas, \(store.foods.count) aliments."
                } catch {
                    message = "Ce fichier n'est pas une sauvegarde Gluciprote."
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les repas, aliments, repas favoris et réglages actuels seront remplacés par ceux de la sauvegarde.")
        }
        .alert(message ?? "", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK") {}
        }
    }
}

/// Page Sauvegarde : les rubriques, et les fenêtres de l'export complet posées sur la page entière.
struct BackupPage: View {
    @Environment(\.loopBridge) private var loopBridge
    @State private var flow: FullBackupFlow?

    var body: some View {
        SettingsPage(title: "Sauvegarde") { BackupSection(fullBackupFlow: flow) }
            .fullBackupPresentation(flow)
            .task {
                // Dans Loop seulement : Gluciprote seule garde son export habituel.
                if flow == nil, let backup = loopBridge?.fullBackup { flow = FullBackupFlow(backup: backup) }
            }
    }
}
