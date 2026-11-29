import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// État et actions de l'export et de l'import complets. Les fenêtres (choix des mots de passe, partage, choix du
/// fichier, résumé, alertes) sont posées sur la page par `fullBackupPresentation`, pas sur la rubrique : posées
/// sur une rubrique de liste, elles se referment toutes seules dès qu'une ligne change (vu le 22/11/2026 sur
/// l'iPhone d'André, la feuille de partage de l'export se fermait aussitôt).
@MainActor
@Observable
final class FullBackupFlow {
    let backup: LoopFullBackup

    var busy: String?
    var shareURL: URL?
    var askKeychain = false
    var importing = false
    var prepared: FullBackup.Prepared?
    var staged = false
    var message: String?
    var refresh = 0

    init(backup: LoopFullBackup) { self.backup = backup }

    var locations: FullBackup.Locations? { FullBackup.Locations.current() }

    func export(includeKeychain: Bool) {
        guard let locations else { message = FullBackup.Failure.noContainer.localizedDescription; return }
        let header = FullBackup.Header(loopVersion: backup.loopVersion, pump: backup.pumpDescription,
                                       cgm: backup.cgmDescription, therapyReport: backup.therapyReport())
        busy = "Export en cours…"
        Task {
            let result = await Task.detached(priority: .utility) { () -> Result<URL, Error> in
                Result {
                    let parent = FileManager.default.temporaryDirectory.appendingPathComponent("export-complet", isDirectory: true)
                    try? FileManager.default.removeItem(at: parent)
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    let folder = try FullBackup.export(header: header, locations: locations, includeKeychain: includeKeychain, to: parent)
                    let zip = try FullBackup.zip(folder)
                    try? FileManager.default.removeItem(at: folder)
                    return zip
                }
            }.value
            busy = nil
            switch result {
            case .success(let url): shareURL = url
            case .failure(let error): message = "L'export a échoué : \(error.localizedDescription)"
            }
        }
    }

    func prepareImport(_ picked: URL) {
        busy = "Vérification de l'export…"
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<FullBackup.Prepared, Error> in
                Result {
                    let accessing = picked.startAccessingSecurityScopedResource()
                    defer { if accessing { picked.stopAccessingSecurityScopedResource() } }
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("import-choisi.zip")
                    try? FileManager.default.removeItem(at: copy)
                    try FileManager.default.copyItem(at: picked, to: copy)
                    defer { try? FileManager.default.removeItem(at: copy) }
                    return try FullBackup.prepare(zip: copy)
                }
            }.value
            busy = nil
            switch result {
            case .success(let value): prepared = value
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    func stage(_ value: FullBackup.Prepared) {
        prepared = nil
        // Revérifié au dernier moment : jamais d'import sur un iPhone qui boucle.
        if let reason = backup.importBlockedReason { message = reason; return }
        guard let locations else { message = FullBackup.Failure.noContainer.localizedDescription; return }
        busy = "Préparation de l'import…"
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try FullBackup.stage(value, locations: locations) } }.value
            busy = nil
            if let root = value.workRoot { try? FileManager.default.removeItem(at: root) }
            switch result {
            case .success: staged = true
            case .failure(let error): message = "L'import n'a pas pu être préparé : \(error.localizedDescription)"
            }
        }
    }
}

/// Sauvegarde › Changement de compte Apple (dans Loop seulement) : export complet de Loop et de
/// Gluciprote, et import sur un Loop neuf, sans pompe ni capteur. Les lignes seulement ; les fenêtres
/// sont dans `fullBackupPresentation`.
struct FullBackupSection: View {
    @Bindable var flow: FullBackupFlow

    var body: some View {
        Section {
            Button {
                flow.askKeychain = true
            } label: {
                Label("Exporter tout Loop et Gluciprote", systemImage: "archivebox")
            }
            .disabled(flow.busy != nil)
            Button {
                flow.importing = true
            } label: {
                Label("Importer un export Loop et Gluciprote", systemImage: "square.and.arrow.down.on.square")
            }
            .disabled(flow.busy != nil || flow.backup.importBlockedReason != nil)
            if let reason = flow.backup.importBlockedReason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
            if let busy = flow.busy {
                HStack {
                    ProgressView()
                    Text(busy).foregroundStyle(.secondary)
                }
            }
            if let locations = flow.locations, FullBackup.hasStagedImport(locations: locations) {
                let _ = flow.refresh
                Text("Import en attente : ferme Loop puis rouvre-le pour le mettre en place.")
                    .font(.footnote).foregroundStyle(.orange)
                Button("Annuler l'import en attente", role: .destructive) {
                    FullBackup.cancelStagedImport(locations: locations)
                    flow.refresh += 1
                }
            }
            if let report = UserDefaults.standard.string(forKey: FullBackup.reportKey) {
                Text("Dernier import : \(report)").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Changement de compte Apple")
        } footer: {
            Text("Crée un fichier .zip avec tout Loop (réglages, pompe et son appairage, capteur, historique) et toutes les données de Gluciprote, à ranger dans Fichiers ou à envoyer au Mac par AirDrop. Il servira à tout remettre dans le nouveau Loop le jour du passage à un compte Apple payant. L'import n'est possible que sur un Loop sans pompe ni capteur.")
        }
    }
}

extension View {
    /// Fenêtres de l'export et de l'import complets, à poser sur la page entière (jamais sur une rubrique).
    @ViewBuilder
    func fullBackupPresentation(_ flow: FullBackupFlow?) -> some View {
        if let flow { modifier(FullBackupPresentation(flow: flow)) } else { self }
    }
}

private struct FullBackupPresentation: ViewModifier {
    @Bindable var flow: FullBackupFlow

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Inclure les mots de passe ?", isPresented: $flow.askKeychain, titleVisibility: .visible) {
                Button("Avec les mots de passe") { flow.export(includeKeychain: true) }
                Button("Sans les mots de passe") { flow.export(includeKeychain: false) }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Avec : identifiants LibreLinkUp, clé Claude, Nightscout… en clair dans le fichier (trousseau.json). Garde alors le fichier en lieu sûr et supprime-le après l'import.")
            }
            .sheet(item: Binding(get: { flow.shareURL.map(ShareItem.init) }, set: { if $0 == nil { flow.shareURL = nil } })) { item in
                ActivityView(url: item.url)
            }
            .fileImporter(isPresented: $flow.importing, allowedContentTypes: [.zip]) { result in
                guard case .success(let url) = result else { return }
                flow.prepareImport(url)
            }
            .sheet(item: Binding(get: { flow.prepared.map(PreparedItem.init) }, set: { if $0 == nil { flow.prepared = nil } })) { item in
                FullImportSummary(manifest: item.prepared.manifest, blockedReason: flow.backup.importBlockedReason) {
                    flow.stage(item.prepared)
                } cancel: {
                    flow.prepared = nil
                }
            }
            .alert("Import prêt", isPresented: $flow.staged) {
                Button("Fermer Loop maintenant", role: .destructive) { exit(0) }
                Button("Plus tard", role: .cancel) { flow.refresh += 1 }
            } message: {
                Text("Les données seront mises en place au prochain démarrage de Loop, avant l'ouverture de ses bases. Ferme Loop, rouvre-le, puis vérifie les réglages thérapeutiques.")
            }
            .alert(flow.message ?? "", isPresented: Binding(get: { flow.message != nil }, set: { if !$0 { flow.message = nil } })) {
                Button("OK") {}
            }
    }
}

private struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct PreparedItem: Identifiable {
    let prepared: FullBackup.Prepared
    var id: URL { prepared.folder }
}

/// Feuille de partage (Fichiers, AirDrop vers le Mac…).
private struct ActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Résumé de l'export choisi, avant la confirmation explicite.
private struct FullImportSummary: View {
    let manifest: FullBackup.Manifest
    let blockedReason: String?
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Export") {
                    LabeledContent("Date", value: manifest.createdAt.formatted(date: .long, time: .shortened))
                    LabeledContent("Loop", value: manifest.loopVersion)
                    LabeledContent("Ancienne équipe", value: manifest.teamID)
                    LabeledContent("Fichiers", value: "\(manifest.files.count)")
                    LabeledContent("Mots de passe", value: manifest.includesKeychain ? "Inclus" : "Non inclus")
                }
                Section("Appareils") {
                    LabeledContent("Pompe", value: manifest.pump)
                    LabeledContent("Capteur", value: manifest.cgm)
                }
                Section {
                    Text(manifest.therapyReport).font(.caption.monospaced())
                } header: {
                    Text("Réglages thérapeutiques")
                }
                Section {
                    Text("Toutes les données de Loop et de Gluciprote de cet iPhone seront remplacées par celles de l'export, au prochain démarrage de Loop.")
                    Text("Le patch Medtrum en place pourra se reconnecter ; sinon, il faudra appairer un nouveau patch. À faire en journée, jamais avant de dormir, glycémie surveillée et stylo à portée de main.")
                        .foregroundStyle(.red)
                    Text("Ensuite, vérifier les réglages thérapeutiques et redonner les autorisations Santé, Notifications et Bluetooth.")
                } header: {
                    Text("Attention")
                }
                Section {
                    Button("Remplacer les données de cet iPhone", role: .destructive, action: confirm)
                        .disabled(blockedReason != nil)
                    if let blockedReason {
                        Text(blockedReason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Importer l'export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler", action: cancel) }
            }
        }
    }
}
