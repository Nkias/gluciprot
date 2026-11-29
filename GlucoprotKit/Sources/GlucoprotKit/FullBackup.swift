import Foundation
import Security
import SQLite3
import CryptoKit
import Compression

// Export et import complets de Loop et de Gluciprote, pour le changement de compte Apple.
//
// Un nouveau compte (nouvelle équipe) change l'identifiant de Loop et son App Group : iOS voit une
// nouvelle app, aux données vides. L'export copie, sans jamais rien modifier, tout ce que Loop et ses
// modules gardent ; l'import le remet en place au démarrage suivant de Loop, avant l'ouverture des bases.
// Le moteur ne dépend que de chemins et de UserDefaults (`FullBackup.Locations`) : il est testé sur des
// dossiers temporaires. Ce qui demande Loop (réglages lisibles, pompe, capteur) passe par `LoopFullBackup`.

/// Ce que Loop fournit pour l'export complet. Implémenté dans l'app Loop (`GlucoprotLoopConnector`).
@MainActor
public protocol LoopFullBackup: AnyObject {
    /// « 3.14.9 (57) ».
    var loopVersion: String { get }
    /// Type, modèle et numéro de série de la pompe, « Aucune » sinon.
    var pumpDescription: String { get }
    /// Type et numéro du capteur, « Aucun » sinon.
    var cgmDescription: String { get }
    /// Contenu de `reglages-therapeutiques.txt` : tout ce qu'il faudrait ressaisir à la main.
    func therapyReport() -> String
    /// nil si l'import est permis : ni pompe ni capteur dans Loop. Sinon la raison, affichée sous le bouton.
    var importBlockedReason: String? { get }
}

public enum FullBackup {
    /// Version du format de l'export, relue par l'import.
    static let formatVersion = 1
    static let manifestName = "manifest.json"
    static let localFolder = "conteneur-app"
    static let groupFolder = "app-group"
    static let standardDefaultsName = "userdefaults-standard.plist"
    static let groupDefaultsName = "userdefaults-appgroup.plist"
    static let keychainName = "trousseau.json"
    /// Import en attente du prochain démarrage, dans le conteneur propre de l'app (jamais exporté).
    static let stagingPath = "Library/Application Support/Gluciprote-import-en-attente"
    /// Compte rendu du dernier import appliqué (UserDefaults de l'app).
    public static let reportKey = "glucoprot.fullImport.report"

    /// Dossiers du conteneur de l'app jamais copiés : caches et fichiers recréés par iOS ou par Loop.
    /// Library/Preferences : les UserDefaults, exportés à part (`userdefaults-*.plist`).
    static let localExclusions: Set<String> = [
        "tmp", "Library/Caches", "Library/Preferences", "Library/SplashBoard", "Library/Saved Application State",
        "Library/Cookies", "Library/WebKit", "Library/HTTPStorages", "Library/Sounds", stagingPath,
        "SystemData", ".com.apple.mobile_container_manager.metadata.plist",
    ]
    static let groupExclusions: Set<String> = [
        "Library/Caches", "Library/Preferences", ".com.apple.mobile_container_manager.metadata.plist",
    ]
    /// Dossiers remplacés en entier à l'import (base de LoopKit, données de Gluciprote) : rien d'une
    /// installation neuve ne reste mêlé aux données importées.
    static let replacedWholeInGroup = ["com.loopkit.LoopKit", "Library/Application Support/Glucoprot"]
    static let replacedWholeLocally = ["Documents"]

    // MARK: Emplacements

    /// Où vivent les données : l'app en cours, ou des dossiers temporaires dans les tests.
    public struct Locations {
        /// Racine du conteneur de l'app (Documents, Library…).
        public var localRoot: URL
        /// Racine du conteneur de l'App Group.
        public var groupRoot: URL
        public var standardDefaults: UserDefaults
        /// Domaine des UserDefaults de l'app (son identifiant).
        public var standardDomain: String
        public var groupDefaults: UserDefaults
        /// Nom de l'App Group, `group.com.<équipe>.loopkit.LoopGroup`.
        public var groupSuite: String
        public var bundleIdentifier: String
        /// Service du trousseau ; nil : tous les éléments lisibles par l'app (cas réel).
        public var keychainServices: Set<String>?
        /// Équipe Apple ; par défaut lue dans le nom de l'App Group (les tests la donnent).
        public var teamID: String

        public init(localRoot: URL, groupRoot: URL, standardDefaults: UserDefaults, standardDomain: String,
                    groupDefaults: UserDefaults, groupSuite: String, bundleIdentifier: String,
                    keychainServices: Set<String>? = nil, teamID: String? = nil) {
            self.localRoot = localRoot
            self.groupRoot = groupRoot
            self.standardDefaults = standardDefaults
            self.standardDomain = standardDomain
            self.groupDefaults = groupDefaults
            self.groupSuite = groupSuite
            self.bundleIdentifier = bundleIdentifier
            self.keychainServices = keychainServices
            self.teamID = teamID ?? FullBackup.teamID(fromGroup: groupSuite) ?? ""
        }

        /// L'app en cours. nil sans accès à l'App Group.
        public static func current() -> Locations? {
            let suite = AppGroup.identifier
            guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite),
                  let groupDefaults = UserDefaults(suiteName: suite) else { return nil }
            let bundle = Bundle.main.bundleIdentifier ?? ""
            return Locations(localRoot: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), groupRoot: group,
                             standardDefaults: .standard, standardDomain: bundle,
                             groupDefaults: groupDefaults, groupSuite: suite, bundleIdentifier: bundle)
        }
    }

    /// Équipe Apple lue dans le nom de l'App Group (`group.com.<équipe>.loopkit.LoopGroup` → `<équipe>`).
    static func teamID(fromGroup group: String) -> String? {
        let parts = group.split(separator: ".")
        guard parts.count >= 3, parts[0] == "group", parts[1] == "com" else { return nil }
        return String(parts[2])
    }

    // MARK: Manifeste

    public struct Manifest: Codable, Equatable {
        public struct FileEntry: Codable, Equatable {
            public var path: String
            public var size: Int
            public var sha256: String
        }

        public var format: Int
        public var createdAt: Date
        public var loopVersion: String
        public var bundleIdentifier: String
        public var appGroup: String
        public var teamID: String
        public var pump: String
        public var cgm: String
        public var therapyReport: String
        public var includesKeychain: Bool
        /// Bases SQLite copiées par instantané cohérent (VACUUM INTO) ; les autres, copiées telles quelles.
        public var sqliteSnapshots: [String]
        public var files: [FileEntry]
    }

    /// Ce que Loop dit de lui-même au moment de l'export.
    public struct Header {
        public var loopVersion: String
        public var pump: String
        public var cgm: String
        public var therapyReport: String

        public init(loopVersion: String, pump: String, cgm: String, therapyReport: String) {
            self.loopVersion = loopVersion
            self.pump = pump
            self.cgm = cgm
            self.therapyReport = therapyReport
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case noContainer
        case notAnExport
        case newerFormat
        case corrupted(String)
        case zip(String)
        case blocked(String)

        public var errorDescription: String? {
            switch self {
            case .noContainer: "L'espace partagé de Loop (App Group) est inaccessible."
            case .notAnExport: "Ce fichier n'est pas un export complet de Loop et Gluciprote."
            case .newerFormat: "Cet export vient d'une version plus récente : mets d'abord Loop à jour."
            case .corrupted(let path): "Fichier abîmé dans l'export : \(path)."
            case .zip(let detail): "Archive illisible (\(detail))."
            case .blocked(let reason): reason
            }
        }
    }

    // MARK: Export

    /// Crée le dossier `Export-Loop-<date>` dans `parent` et renvoie son adresse. Ne modifie rien de Loop :
    /// les fichiers sont lus, les bases SQLite copiées par une connexion en lecture seule.
    public static func export(header: Header, locations: Locations, includeKeychain: Bool,
                              to parent: URL, date: Date = .now) throws -> URL {
        let manager = FileManager.default
        let folder = parent.appendingPathComponent("Export-Loop-\(folderDate(date))", isDirectory: true)
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)

        var snapshots: [String] = []
        snapshots += try copyTree(from: locations.localRoot, to: folder.appendingPathComponent(localFolder),
                                  excluding: localExclusions).map { "\(localFolder)/\($0)" }
        snapshots += try copyTree(from: locations.groupRoot, to: folder.appendingPathComponent(groupFolder),
                                  excluding: groupExclusions).map { "\(groupFolder)/\($0)" }

        try writePlist(locations.standardDefaults.persistentDomain(forName: locations.standardDomain) ?? [:],
                       to: folder.appendingPathComponent(standardDefaultsName))
        try writePlist(locations.groupDefaults.persistentDomain(forName: locations.groupSuite) ?? [:],
                       to: folder.appendingPathComponent(groupDefaultsName))
        if includeKeychain {
            let items = KeychainExport.readAll(services: locations.keychainServices)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(KeychainExport.File(items: items)).write(to: folder.appendingPathComponent(keychainName))
        }
        try header.therapyReport.write(to: folder.appendingPathComponent("reglages-therapeutiques.txt"), atomically: true, encoding: .utf8)

        // Manifeste et README en dernier : ils décrivent les fichiers déjà écrits.
        let files = try inventory(of: folder)
        let manifest = Manifest(format: formatVersion, createdAt: date, loopVersion: header.loopVersion,
                                bundleIdentifier: locations.bundleIdentifier, appGroup: locations.groupSuite,
                                teamID: locations.teamID, pump: header.pump, cgm: header.cgm,
                                therapyReport: header.therapyReport, includesKeychain: includeKeychain,
                                sqliteSnapshots: snapshots.sorted(), files: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: folder.appendingPathComponent(manifestName))
        try FullBackupReadme.text(manifest: manifest).write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        return folder
    }

    static func folderDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter.string(from: date)
    }

    /// Zippe le dossier (`NSFileCoordinator`, `.forUploading`) à côté de lui. Renvoie l'archive.
    public static func zip(_ folder: URL) throws -> URL {
        let destination = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".zip")
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zipped in
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: zipped, to: destination)
            } catch {
                copyError = error
            }
        }
        if let error = coordinationError ?? copyError { throw error }
        return destination
    }

    /// Copie l'arborescence. Une base SQLite est copiée par instantané (`VACUUM INTO`, connexion en lecture
    /// seule, sans bloquer Loop qui écrit en WAL) : ses -wal et -shm ne sont pas copiés, l'instantané les
    /// contient. Si l'instantané échoue, la base et ses -wal/-shm sont copiés tels quels.
    /// Renvoie les chemins (relatifs) copiés par instantané.
    static func copyTree(from source: URL, to destination: URL, excluding: Set<String>) throws -> [String] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: source.path) else { return [] }
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        var snapshots: [String] = []
        var skipped: Set<String> = []
        let entries = relativeFiles(in: source, excluding: excluding)
        let paths = Set(entries)
        for relative in entries where !skipped.contains(relative) {
            let from = source.appendingPathComponent(relative)
            let to = destination.appendingPathComponent(relative)
            try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if isSQLite(from) {
                let siblings = ["-wal", "-shm", "-journal"].map { relative + $0 }
                if sqliteSnapshot(from: from, to: to) {
                    siblings.forEach { skipped.insert($0) }
                    snapshots.append(relative)
                    continue
                }
                try? manager.removeItem(at: to)
                for sibling in siblings where paths.contains(sibling) {
                    try? manager.removeItem(at: destination.appendingPathComponent(sibling))
                    try manager.copyItem(at: source.appendingPathComponent(sibling), to: destination.appendingPathComponent(sibling))
                    skipped.insert(sibling)
                }
            }
            try? manager.removeItem(at: to)
            try manager.copyItem(at: from, to: to)
        }
        return snapshots
    }

    /// Fichiers ordinaires sous `root`, en chemins relatifs triés (les -wal après leur base).
    static func relativeFiles(in root: URL, excluding: Set<String>) -> [String] {
        let manager = FileManager.default
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]) else { return [] }
        var result: [String] = []
        for case let url as URL in enumerator {
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(base) else { continue }
            let relative = String(full.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if excluding.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values?.isSymbolicLink == true { continue }
            if values?.isRegularFile == true { result.append(relative) }
        }
        return result.sorted()
    }

    /// En-tête « SQLite format 3 » : les -wal et -shm ne l'ont pas.
    static func isSQLite(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        return header == Data("SQLite format 3\0".utf8)
    }

    /// Instantané cohérent d'une base ouverte par Loop : une lecture (`VACUUM INTO`) sur une connexion en
    /// lecture seule. En WAL, une lecture ne bloque pas l'écriture de Loop ; on n'attend jamais plus de 2 s.
    static func sqliteSnapshot(from source: URL, to destination: URL) -> Bool {
        try? FileManager.default.removeItem(at: destination)
        var db: OpaquePointer?
        guard sqlite3_open_v2(source.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return false
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        let escaped = destination.path.replacingOccurrences(of: "'", with: "''")
        guard sqlite3_exec(db, "VACUUM INTO '\(escaped)'", nil, nil, nil) == SQLITE_OK else {
            try? FileManager.default.removeItem(at: destination)
            return false
        }
        return true
    }

    static func writePlist(_ dictionary: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        try data.write(to: url, options: .atomic)
    }

    static func readPlist(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    }

    /// Tous les fichiers de l'export, avec taille et empreinte SHA-256.
    static func inventory(of folder: URL) throws -> [Manifest.FileEntry] {
        try relativeFiles(in: folder, excluding: [manifestName, "README.txt"]).map { relative in
            let data = try Data(contentsOf: folder.appendingPathComponent(relative), options: .alwaysMapped)
            return Manifest.FileEntry(path: relative, size: data.count, sha256: sha256(data))
        }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Import

    /// Export prêt à être importé, décompressé et vérifié.
    public struct Prepared {
        public var folder: URL
        public var manifest: Manifest
        /// Dossier temporaire de décompression, à supprimer après usage (nil : rien à supprimer).
        public var workRoot: URL?
    }

    /// Décompresse l'archive dans un dossier temporaire et vérifie chaque fichier (empreinte du manifeste).
    public static func prepare(zip: URL, workDirectory: URL = FileManager.default.temporaryDirectory) throws -> Prepared {
        let target = workDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        do {
            try ZipReader.extract(zip, to: target)
            var prepared = try validate(target)
            prepared.workRoot = target
            return prepared
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    /// Cherche le manifeste (à la racine ou dans le dossier `Export-Loop-…`) et vérifie les fichiers.
    static func validate(_ unzipped: URL) throws -> Prepared {
        let manager = FileManager.default
        var folder = unzipped
        if !manager.fileExists(atPath: folder.appendingPathComponent(manifestName).path) {
            let children = (try? manager.contentsOfDirectory(at: unzipped, includingPropertiesForKeys: nil)) ?? []
            guard let inner = children.first(where: { manager.fileExists(atPath: $0.appendingPathComponent(manifestName).path) })
            else { throw Failure.notAnExport }
            folder = inner
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(Manifest.self, from: Data(contentsOf: folder.appendingPathComponent(manifestName)))
        else { throw Failure.notAnExport }
        guard manifest.format <= formatVersion else { throw Failure.newerFormat }
        for entry in manifest.files {
            guard isSafe(entry.path),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(entry.path), options: .alwaysMapped),
                  data.count == entry.size, sha256(data) == entry.sha256
            else { throw Failure.corrupted(entry.path) }
        }
        return Prepared(folder: folder, manifest: manifest)
    }

    static func isSafe(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    /// Range l'export vérifié en attente du prochain démarrage de Loop. Rien de Loop n'est touché ici :
    /// tout sera mis en place par `applyStagedImport`, avant l'ouverture des bases.
    public static func stage(_ prepared: Prepared, locations: Locations) throws {
        let manager = FileManager.default
        let staging = locations.localRoot.appendingPathComponent(stagingPath, isDirectory: true)
        try? manager.removeItem(at: staging)
        try manager.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.copyItem(at: prepared.folder, to: staging)
        // L'empreinte est revérifiée au démarrage : la copie doit être intacte.
        _ = try validate(staging)
    }

    public static func hasStagedImport(locations: Locations) -> Bool {
        FileManager.default.fileExists(atPath: locations.localRoot.appendingPathComponent(stagingPath).appendingPathComponent(manifestName).path)
    }

    public static func cancelStagedImport(locations: Locations) {
        try? FileManager.default.removeItem(at: locations.localRoot.appendingPathComponent(stagingPath))
    }

    /// Fichiers de Loop qui prouvent une pompe ou un capteur configuré : l'import est alors refusé.
    static let deviceStateFiles = ["Documents/PumpManagerState.plist", "Documents/CGMManagerState.plist"]

    /// Au démarrage de Loop, avant toute ouverture de base : met en place l'import en attente, s'il y en a un.
    /// Refusé si une pompe ou un capteur est configuré sur cet iPhone. Renvoie le compte rendu (aussi gardé
    /// sous `reportKey`), nil sans import en attente.
    @discardableResult
    public static func applyStagedImport(locations: Locations? = .current()) -> String? {
        guard let locations, hasStagedImport(locations: locations) else { return nil }
        let manager = FileManager.default
        let staging = locations.localRoot.appendingPathComponent(stagingPath, isDirectory: true)
        let report: String
        do {
            if let device = deviceStateFiles.first(where: { manager.fileExists(atPath: locations.localRoot.appendingPathComponent($0).path) }) {
                throw Failure.blocked("Import refusé : une pompe ou un capteur est configuré sur cet iPhone (\(device)).")
            }
            let prepared = try validate(staging)
            report = try apply(prepared, locations: locations)
            try? manager.removeItem(at: staging)
        } catch {
            // Jamais rejoué : l'import en échec est écarté, à refaire depuis la Sauvegarde.
            try? manager.removeItem(at: staging)
            report = "Import non appliqué : \(error.localizedDescription)"
        }
        locations.standardDefaults.set("\(Date.now.formatted(date: .abbreviated, time: .shortened)) — \(report)", forKey: reportKey)
        return report
    }

    /// Met en place fichiers, UserDefaults et trousseau. Les noms propres à l'ancienne équipe
    /// (App Group, identifiant de Loop) sont traduits dans les UserDefaults ; les fichiers sont recopiés
    /// à l'identique (l'état de la pompe doit rester octet pour octet).
    static func apply(_ prepared: Prepared, locations: Locations) throws -> String {
        let manager = FileManager.default
        let folder = prepared.folder
        let translation = TeamTranslation(from: prepared.manifest.teamID, to: locations.teamID)

        func install(_ exported: String, into root: URL, replacingWhole: [String]) throws -> Int {
            let source = folder.appendingPathComponent(exported)
            guard manager.fileExists(atPath: source.path) else { return 0 }
            for whole in replacingWhole where manager.fileExists(atPath: source.appendingPathComponent(whole).path) {
                try? manager.removeItem(at: root.appendingPathComponent(whole))
            }
            let files = relativeFiles(in: source, excluding: [])
            for relative in files {
                let to = root.appendingPathComponent(relative)
                try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Base remplacée : ses -wal/-shm de l'installation neuve ne doivent pas lui être rejoués.
                for suffix in ["", "-wal", "-shm", "-journal"] {
                    try? manager.removeItem(at: URL(fileURLWithPath: to.path + suffix))
                }
                try manager.copyItem(at: source.appendingPathComponent(relative), to: to)
            }
            return files.count
        }

        let localCount = try install(localFolder, into: locations.localRoot, replacingWhole: replacedWholeLocally)
        let groupCount = try install(groupFolder, into: locations.groupRoot, replacingWhole: replacedWholeInGroup)

        var keys = 0
        for (name, defaults) in [(standardDefaultsName, locations.standardDefaults), (groupDefaultsName, locations.groupDefaults)] {
            let url = folder.appendingPathComponent(name)
            guard manager.fileExists(atPath: url.path) else { continue }
            for (key, value) in try readPlist(url) {
                defaults.set(translation.translate(value), forKey: translation.translate(key))
                keys += 1
            }
        }

        var secrets = 0
        let keychainURL = folder.appendingPathComponent(keychainName)
        if manager.fileExists(atPath: keychainURL.path) {
            let file = try JSONDecoder().decode(KeychainExport.File.self, from: Data(contentsOf: keychainURL))
            secrets = KeychainExport.restore(file.items)
        }
        return "import de l'export du \(prepared.manifest.createdAt.formatted(date: .abbreviated, time: .shortened)) appliqué : \(localCount + groupCount) fichiers, \(keys) réglages, \(secrets) identifiants."
    }
}

/// Noms qui portent l'équipe Apple (`com.<équipe>.…`, `group.com.<équipe>.…`), traduits vers la nouvelle.
struct TeamTranslation {
    var from: String
    var to: String

    var isIdentity: Bool { from.isEmpty || to.isEmpty || from == to }

    func translate(_ string: String) -> String {
        isIdentity ? string : string.replacingOccurrences(of: "com.\(from).", with: "com.\(to).")
    }

    /// Clés et chaînes, en profondeur dans les tableaux et dictionnaires. Les Data restent intactes.
    func translate(_ value: Any) -> Any {
        guard !isIdentity else { return value }
        switch value {
        case let string as String: return translate(string)
        case let array as [Any]: return array.map { translate($0) }
        case let dictionary as [String: Any]:
            return Dictionary(dictionary.map { (translate($0.key), translate($0.value)) }, uniquingKeysWith: { first, _ in first })
        default: return value
        }
    }
}

/// App Group partagé par Loop et Gluciprote. Lu dans l'Info.plist (`AppGroupIdentifier`, que Loop et ses
/// extensions déclarent déjà) : il suit l'équipe Apple au changement de compte. Sans cette clé (app autonome), un nom propre à l'app.
enum AppGroup {
    static let identifier: String = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
        ?? "group.\(Bundle.main.bundleIdentifier ?? "gluciprote")"
}

// MARK: Trousseau

/// Éléments du trousseau lisibles par l'app (mots de passe génériques et Internet) : identifiants
/// LibreLinkUp, clé d'IA, MyAir, Nightscout… SENSIBLES : en clair (base64) dans `trousseau.json`.
enum KeychainExport {
    struct Item: Codable, Equatable {
        /// « genp » (générique) ou « inet » (Internet).
        var itemClass: String
        var service: String?
        var account: String?
        var server: String?
        var path: String?
        var port: Int?
        var protocolType: String?
        var authenticationType: String?
        var securityDomain: String?
        var label: String?
        var generic: Data?
        var accessible: String?
        /// Groupe d'accès d'origine (pour information : l'import prend celui de la nouvelle app).
        var accessGroup: String?
        var value: Data
    }

    struct File: Codable {
        var avertissement = "SENSIBLE : mots de passe et clés en clair (valeur en base64). Ne pas partager, supprimer après l'import."
        var items: [Item]
    }

    private static let classes: [(CFString, String)] = [(kSecClassGenericPassword, "genp"), (kSecClassInternetPassword, "inet")]

    static func readAll(services: Set<String>? = nil) -> [Item] {
        var items: [Item] = []
        for (secClass, name) in classes {
            let query: [String: Any] = [
                kSecClass as String: secClass,
                kSecMatchLimit as String: kSecMatchLimitAll,
                kSecReturnAttributes as String: true,
            ]
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let list = result as? [[String: Any]] else { continue }
            for attributes in list {
                let service = attributes[kSecAttrService as String] as? String
                if let services, !services.contains(service ?? "") { continue }
                var item = Item(itemClass: name, service: service,
                                account: attributes[kSecAttrAccount as String] as? String,
                                server: attributes[kSecAttrServer as String] as? String,
                                path: attributes[kSecAttrPath as String] as? String,
                                port: attributes[kSecAttrPort as String] as? Int,
                                protocolType: attributes[kSecAttrProtocol as String] as? String,
                                authenticationType: attributes[kSecAttrAuthenticationType as String] as? String,
                                securityDomain: attributes[kSecAttrSecurityDomain as String] as? String,
                                label: attributes[kSecAttrLabel as String] as? String,
                                generic: attributes[kSecAttrGeneric as String] as? Data,
                                accessible: attributes[kSecAttrAccessible as String] as? String,
                                accessGroup: attributes[kSecAttrAccessGroup as String] as? String,
                                value: Data())
                var dataQuery = identity(item, secClass: secClass)
                dataQuery[kSecReturnData as String] = true
                dataQuery[kSecMatchLimit as String] = kSecMatchLimitOne
                if let group = item.accessGroup { dataQuery[kSecAttrAccessGroup as String] = group }
                var data: AnyObject?
                guard SecItemCopyMatching(dataQuery as CFDictionary, &data) == errSecSuccess, let value = data as? Data else { continue }
                item.value = value
                items.append(item)
            }
        }
        return items
    }

    /// Attributs qui désignent un élément (pour le relire ou le remplacer).
    private static func identity(_ item: Item, secClass: CFString) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: secClass]
        if let service = item.service { query[kSecAttrService as String] = service }
        if let account = item.account { query[kSecAttrAccount as String] = account }
        if let server = item.server { query[kSecAttrServer as String] = server }
        if let path = item.path { query[kSecAttrPath as String] = path }
        if let port = item.port { query[kSecAttrPort as String] = port }
        if let protocolType = item.protocolType { query[kSecAttrProtocol as String] = protocolType }
        if let authenticationType = item.authenticationType { query[kSecAttrAuthenticationType as String] = authenticationType }
        if let securityDomain = item.securityDomain { query[kSecAttrSecurityDomain as String] = securityDomain }
        return query
    }

    /// Remplace chaque élément (même service et compte) par celui de l'export. Renvoie le nombre écrit.
    @discardableResult
    static func restore(_ items: [Item]) -> Int {
        var written = 0
        for item in items {
            guard let secClass = classes.first(where: { $0.1 == item.itemClass })?.0 else { continue }
            let query = identity(item, secClass: secClass)
            SecItemDelete(query as CFDictionary)
            var add = query
            add[kSecValueData as String] = item.value
            if let label = item.label { add[kSecAttrLabel as String] = label }
            if let generic = item.generic { add[kSecAttrGeneric as String] = generic }
            add[kSecAttrAccessible as String] = item.accessible ?? (kSecAttrAccessibleAfterFirstUnlock as String)
            if SecItemAdd(add as CFDictionary, nil) == errSecSuccess { written += 1 }
        }
        return written
    }

    /// Retire les éléments d'un service (tests).
    static func remove(service: String) {
        for (secClass, _) in classes {
            SecItemDelete([kSecClass as String: secClass, kSecAttrService as String: service] as CFDictionary)
        }
    }
}

// MARK: Lecture des archives zip

/// Lecteur zip minimal (sans bibliothèque tierce) : entrées stockées ou compressées (deflate), zip64
/// compris. Suffit pour les archives créées par `NSFileCoordinator` (`.forUploading`) et par le Finder.
enum ZipReader {
    struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: UInt64
        var size: UInt64
        var localHeaderOffset: UInt64
    }

    static func extract(_ zip: URL, to destination: URL) throws {
        let data = try Data(contentsOf: zip, options: .alwaysMapped)
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        for entry in try entries(data) {
            guard FullBackup.isSafe(entry.name) else { throw FullBackup.Failure.zip("chemin interdit \(entry.name)") }
            let url = destination.appendingPathComponent(entry.name)
            if entry.name.hasSuffix("/") {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
                continue
            }
            // Fichiers cachés du Finder, jamais utiles.
            if entry.name.hasPrefix("__MACOSX/") { continue }
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content(of: entry, in: data).write(to: url)
        }
    }

    private static func read<T: FixedWidthInteger>(_ data: Data, _ offset: Int, _: T.Type = T.self) throws -> T {
        guard offset >= 0, offset + MemoryLayout<T>.size <= data.count else { throw FullBackup.Failure.zip("lecture hors limites") }
        var value: T = 0
        for i in 0..<MemoryLayout<T>.size {
            value |= T(data[data.startIndex + offset + i]) << (8 * i)
        }
        return value
    }

    static func entries(_ data: Data) throws -> [Entry] {
        // Fin du répertoire central, cherchée depuis la fin (commentaire de 64 Ko au plus).
        var end = -1
        var position = data.count - 22
        while position >= max(0, data.count - 22 - 65_535) {
            if try read(data, position, UInt32.self) == 0x0605_4b50 { end = position; break }
            position -= 1
        }
        guard end >= 0 else { throw FullBackup.Failure.zip("pas une archive zip") }
        var count = UInt64(try read(data, end + 10, UInt16.self))
        var offset = UInt64(try read(data, end + 16, UInt32.self))
        // Zip64 : localisateur juste avant la fin du répertoire central.
        if (count == 0xFFFF || offset == 0xFFFF_FFFF), end >= 20, try read(data, end - 20, UInt32.self) == 0x0706_4b50 {
            let record = Int(try read(data, end - 12, UInt64.self))
            guard try read(data, record, UInt32.self) == 0x0606_4b50 else { throw FullBackup.Failure.zip("zip64 invalide") }
            count = try read(data, record + 32, UInt64.self)
            offset = try read(data, record + 48, UInt64.self)
        }
        var result: [Entry] = []
        var cursor = Int(offset)
        for _ in 0..<count {
            guard try read(data, cursor, UInt32.self) == 0x0201_4b50 else { throw FullBackup.Failure.zip("répertoire central invalide") }
            let method: UInt16 = try read(data, cursor + 10)
            var compressed = UInt64(try read(data, cursor + 20, UInt32.self))
            var size = UInt64(try read(data, cursor + 24, UInt32.self))
            let nameLength = Int(try read(data, cursor + 28, UInt16.self))
            let extraLength = Int(try read(data, cursor + 30, UInt16.self))
            let commentLength = Int(try read(data, cursor + 32, UInt16.self))
            var local = UInt64(try read(data, cursor + 42, UInt32.self))
            let nameStart = data.startIndex + cursor + 46
            guard nameStart + nameLength <= data.endIndex else { throw FullBackup.Failure.zip("nom tronqué") }
            let name = String(decoding: data[nameStart..<nameStart + nameLength], as: UTF8.self)
            // Champ supplémentaire zip64 : seules les valeurs saturées y figurent, dans cet ordre.
            var extra = cursor + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let id: UInt16 = try read(data, extra)
                let length = Int(try read(data, extra + 2, UInt16.self))
                if id == 0x0001 {
                    var field = extra + 4
                    if size == 0xFFFF_FFFF { size = try read(data, field); field += 8 }
                    if compressed == 0xFFFF_FFFF { compressed = try read(data, field); field += 8 }
                    if local == 0xFFFF_FFFF { local = try read(data, field) }
                }
                extra += 4 + length
            }
            result.append(Entry(name: name, method: method, compressedSize: compressed, size: size, localHeaderOffset: local))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return result
    }

    static func content(of entry: Entry, in data: Data) throws -> Data {
        let header = Int(entry.localHeaderOffset)
        guard try read(data, header, UInt32.self) == 0x0403_4b50 else { throw FullBackup.Failure.zip("en-tête local invalide") }
        let start = header + 30 + Int(try read(data, header + 26, UInt16.self)) + Int(try read(data, header + 28, UInt16.self))
        let end = start + Int(entry.compressedSize)
        guard end <= data.count else { throw FullBackup.Failure.zip("entrée tronquée \(entry.name)") }
        let payload = data.subdata(in: data.startIndex + start..<data.startIndex + end)
        switch entry.method {
        case 0:
            return payload
        case 8:
            return try inflate(payload, size: Int(entry.size))
        default:
            throw FullBackup.Failure.zip("méthode \(entry.method) non gérée")
        }
    }

    /// Deflate brut (`COMPRESSION_ZLIB` d'Apple, sans en-tête zlib), taille attendue connue.
    static func inflate(_ payload: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            payload.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size,
                                          source.bindMemory(to: UInt8.self).baseAddress!, payload.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw FullBackup.Failure.zip("décompression incomplète") }
        return output
    }
}
