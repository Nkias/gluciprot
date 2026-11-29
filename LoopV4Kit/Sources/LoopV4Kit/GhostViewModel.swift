import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Données de l'onglet Fantôme : lues dans les fichiers du fantôme sans jamais les écrire (sauf les réglages de
// l'algorithme et les débriefs, qui ont leurs propres fichiers). Rien ici ne peut envoyer d'insuline.

/// Sections de l'onglet, dans l'ordre d'affichage.
public enum GhostSection: String, CaseIterable, Sendable {
    case today, meals, debrief, decisions, settings
}

/// Boîte pour passer des objets non `Sendable` entre le fil de lecture et le fil principal.
private struct Loaded: @unchecked Sendable {
    var journal: GhostJournal
    var readable: Bool
    var events: [ProposalEvent]
    var reconstruction: ReconstructionState?
}

/// Fichier exporté, pour `sheet(item:)`.
struct ExportedFile: Identifiable, Equatable {
    var id: URL { url }
    var url: URL
}

/// Toutes les méthodes qui modifient l'état tournent sur le fil principal.
public final class GhostViewModel: ObservableObject {
    @Published public private(set) var day: Date
    @Published private(set) var report: GhostDayReport?
    @Published private(set) var stats: DebriefStats?
    @Published private(set) var debrief: DebriefRecord?
    /// Dernier envoi raté du jour (affiché tant qu'aucun débrief n'a réussi).
    @Published private(set) var debriefError: DebriefRecord?
    @Published private(set) var settings: AlgorithmSettings = .default
    @Published private(set) var history: [SettingsVersionRecord] = []
    @Published private(set) var versions: [AlgorithmSettings] = [.default]
    @Published private(set) var vacations: [VacationPeriod] = []
    @Published private(set) var journalReadable = true
    /// État de la reconstitution des 14 jours d'avant l'installation (ligne de progression tant qu'elle tourne).
    @Published private(set) var reconstruction: ReconstructionState?
    @Published private(set) var loading = false
    @Published private(set) var sending = false
    @Published private(set) var hasKey = false
    /// Fichier du débrief prêt à partager (feuille de partage ouverte tant qu'il est là).
    @Published var exportedFile: ExportedFile?
    @Published private(set) var exporting = false
    /// Message bref après une action (copie, collage, retour arrière).
    @Published var message: String?
    /// Mode de boucle choisi dans les réglages de Loop : le fantôme joue ses règles (§ 2 bis).
    @Published private(set) var loopMode: LoopMode = LoopModeStore().mode

    let service: GhostDebriefService
    let timeZone: TimeZone
    private let now: () -> Date
    private var loaded: Loaded?

    public init(service: GhostDebriefService = .shared, timeZone: TimeZone = .current,
                day: Date? = nil, now: @escaping () -> Date = Date.init) {
        self.service = service
        self.timeZone = timeZone
        self.now = now
        self.day = DebriefSchedule.calendar(timeZone).startOfDay(for: day ?? now())
    }

    var isToday: Bool {
        DebriefSchedule.calendar(timeZone).isDate(day, inSameDayAs: now())
    }

    var canGoForward: Bool { !isToday && day < now() }

    /// « Reconstitution : 6/14 jours » pendant la reconstitution, `nil` sinon.
    var reconstructionProgress: String? {
        guard let reconstruction, !reconstruction.finished else { return nil }
        return reconstruction.progressText
    }

    /// Relit les fichiers (journal, propositions, réglages, débriefs) puis recalcule le jour affiché.
    @MainActor
    public func reload() async {
        loading = true
        let service = self.service
        let result = await Task.detached(priority: .userInitiated) { () -> Loaded in
            let (journal, readable) = GhostJournal.readOnly(fileURL: service.journalURL)
            return Loaded(journal: journal, readable: readable,
                          events: ProposalLog(fileURL: service.proposalsURL).events,
                          reconstruction: GhostReconstruction.readState(
                              directory: service.journalURL.deletingLastPathComponent()))
        }.value
        loaded = result
        loopMode = LoopModeStore().mode
        journalReadable = result.readable
        reconstruction = result.reconstruction
        hasKey = ClaudeDebriefClient.storedKey() != nil
        await refreshDay()
        loading = false
    }

    /// Recalcule le jour affiché à partir des fichiers déjà lus.
    @MainActor
    func refreshDay() async {
        guard let loaded else { return }
        let (service, day, timeZone) = (self.service, self.day, self.timeZone)
        let computed = await Task.detached(priority: .userInitiated) { () -> DayData in
            let report = GhostDayReport.build(journal: loaded.journal, proposals: loaded.events, day: day,
                                              timeZone: timeZone)
            let stats = service.stats(day: day, timeZone: timeZone, journal: loaded.journal).0
            return DayData(report: report, stats: stats)
        }.value
        report = computed.report
        stats = computed.stats
        refreshFiles()
    }

    private struct DayData: @unchecked Sendable {
        var report: GhostDayReport
        var stats: DebriefStats
    }

    /// Réglages et débriefs (petits fichiers).
    @MainActor
    private func refreshFiles() {
        settings = service.settings.current
        history = service.settings.history
        versions = service.settings.versions
        vacations = service.vacations.periods
        let name = DebriefSchedule.dayName(day, timeZone: timeZone)
        let ofDay = service.debriefs.records.filter { $0.day == name }
        debrief = ofDay.last { $0.error == nil }
        debriefError = debrief == nil ? ofDay.last { $0.error != nil } : nil
    }

    @MainActor
    func move(days: Int) {
        let cal = DebriefSchedule.calendar(timeZone)
        guard let target = cal.date(byAdding: .day, value: days, to: day), target <= now() else { return }
        day = cal.startOfDay(for: target)
        Task { await refreshDay() }
    }

    // MARK: Débrief

    /// Envoie le rapport du jour affiché à Claude (clé du trousseau).
    @MainActor
    func analyze() async {
        guard !sending else { return }
        sending = true
        let (service, day, timeZone) = (self.service, self.day, self.timeZone)
        let record = await Task.detached { await service.sendToClaude(day: day, timeZone: timeZone, source: .manual) }.value
        sending = false
        message = record.error ?? "Débrief reçu."
        await reload()
    }

    /// Texte copié : consigne puis rapport, à coller dans Claude.
    @MainActor
    func requestText() -> String {
        let request = service.request(day: day, timeZone: timeZone, journal: loaded?.journal)
        return request.system + "\n\n---\n\n" + request.user
    }

    @MainActor
    func copyRequest() {
        #if canImport(UIKit)
        UIPasteboard.general.string = requestText()
        #endif
        message = "Rapport et prompt copiés : colle-les dans ton IA, puis copie sa réponse entière."
    }

    /// Écrit `debrief-AAAA-MM-JJ.md` du jour affiché dans le dossier temporaire, puis ouvre la feuille de partage.
    /// Aucune clé : le trousseau n'est pas lu. Marche sans clé et même si le débrief de 22 h a raté.
    @MainActor
    func exportForChat() async {
        guard !exporting else { return }
        exporting = true
        let (service, day, timeZone, loaded) = (self.service, self.day, self.timeZone, self.loaded)
        let url = await Task.detached(priority: .userInitiated) { () -> URL? in
            let text = service.exportMarkdown(day: day, timeZone: timeZone, journal: loaded?.journal,
                                              proposals: loaded?.events)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("debrief-export", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(DebriefExport.fileName(day: day, timeZone: timeZone))
            return (try? Data(text.utf8).write(to: url, options: .atomic)) != nil ? url : nil
        }.value
        exporting = false
        if let url {
            exportedFile = ExportedFile(url: url)
        } else {
            message = "Fichier du débrief non écrit (mémoire pleine ?)."
        }
    }

    /// Lit la réponse de Claude dans le presse-papiers.
    @MainActor
    func pasteResponse() async {
        #if canImport(UIKit)
        let text = UIPasteboard.general.string ?? ""
        #else
        let text = ""
        #endif
        await record(response: text)
    }

    @MainActor
    func record(response text: String) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "Le presse-papiers est vide : copie d'abord la réponse de l'IA."
            return
        }
        sending = true
        let (service, day, timeZone) = (self.service, self.day, self.timeZone)
        let record = await Task.detached {
            service.record(response: text, day: day, timeZone: timeZone, source: .pasted)
        }.value
        sending = false
        message = record.proposals.isEmpty ? "Réponse enregistrée, aucune correction proposée."
            : "Réponse enregistrée : \(record.proposals.filter(\.accepted).count) correction(s) adoptée(s) par le fantôme."
        refreshFiles()
    }

    // MARK: Vacances

    var todayName: String { DebriefSchedule.dayName(now(), timeZone: timeZone) }

    func date(fromDay day: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: day + " 12:00")
    }

    @MainActor
    func saveVacation(id: UUID, start: Date, end: Date) {
        let period = VacationPeriod(id: id, start: DebriefSchedule.dayName(start, timeZone: timeZone),
                                    end: DebriefSchedule.dayName(end, timeZone: timeZone))
        if !service.vacations.save(period, today: todayName) {
            message = "Vacances non enregistrées : la fin doit être aujourd'hui ou plus tard, et après le début."
        }
        refreshFiles()
    }

    @MainActor
    func removeVacation(_ id: UUID) {
        service.vacations.remove(id: id, today: todayName)
        refreshFiles()
    }

    // MARK: Réglages

    @MainActor
    func rollback(to version: Int) {
        if let record = service.settings.rollback(to: version) {
            message = record.accepted ? "Fantôme revenu aux valeurs de la version \(version) (nouvelle version "
                + "\(record.settings.version))." : record.verdict
        } else {
            message = "Rien à changer : ces valeurs sont déjà en vigueur."
        }
        refreshFiles()
    }
}
