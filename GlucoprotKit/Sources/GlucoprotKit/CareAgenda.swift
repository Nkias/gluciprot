import SwiftUI
import UserNotifications

// Rendez-vous des soignants et prises de sang (demande du 15/11/2026). Depuis le 18/11/2026 : écran à part,
// « RDVs », dans le menu ☰ juste sous Suivi (plus en bas de l'onglet Suivi).
// Depuis la version 72 : trois équipes d'infirmières, et plusieurs rendez-vous par soignant.
// Depuis la version 78 : soignants ajoutés hors liste (intitulé libre) et intitulés modifiables.
// Tout est saisi par l'utilisateur : aucun nom, aucune date n'est supposé.

struct Caregiver: Codable, Identifiable, Equatable {
    enum Role: String, Codable, CaseIterable, Identifiable {
        // Les médecins, puis les trois équipes d'infirmières. `nurses` garde son nom d'origine : c'est la fiche
        // « Infirmières » d'avant la version 72, dont les données sont conservées.
        case cardiologist, nephrologist, diabetologist, pulmonologist
        case hospitalDiabetesNurses, nephrologyNurses, nurses
        /// Soignant ajouté par l'utilisateur, hors de la liste : son intitulé est libre (`Caregiver.customLabel`).
        case other
        /// Les fiches toujours présentes, dans l'ordre d'affichage (sans les soignants ajoutés).
        static let fixed: [Role] = allCases.filter { $0 != .other }
        var id: String { rawValue }
        var label: String {
            switch self {
            case .cardiologist: "Cardiologue"
            case .nephrologist: "Néphrologue"
            case .diabetologist: "Diabétologue"
            case .pulmonologist: "Pneumologue"
            case .hospitalDiabetesNurses: "Infirmières diabète (hôpital)"
            case .nephrologyNurses: "Infirmières néphrologie"
            case .nurses: "Infirmière pompe à insuline"
            case .other: "Autre soignant"
            }
        }
        var symbol: String {
            switch self {
            case .cardiologist: "heart"
            case .nephrologist: "drop"
            case .diabetologist: "syringe"
            case .pulmonologist: "lungs"
            case .hospitalDiabetesNurses: "cross.case"
            case .nephrologyNurses: "cross.case"
            case .nurses: "cross.case"
            case .other: "stethoscope"
            }
        }
        /// Rendez-vous d'un médecin : une prise de sang complète est à faire une semaine avant.
        var isDoctor: Bool {
            switch self {
            case .cardiologist, .nephrologist, .diabetologist, .pulmonologist: true
            case .hospitalDiabetesNurses, .nephrologyNurses, .nurses, .other: false
            }
        }
    }

    var role: Role
    /// Intitulé choisi par l'utilisateur ; vide : l'intitulé d'origine du rôle.
    var customLabel = ""
    /// Identifiant d'un soignant ajouté (rôle `other`), pour distinguer plusieurs fiches ajoutées.
    var customID: String?
    /// Soignant ajouté : est-ce un médecin (prise de sang complète une semaine avant) ? nil : selon le rôle.
    var doctor: Bool?
    var name = ""
    var email = ""
    var address = ""
    /// Tous les rendez-vous notés, passés et à venir, du plus ancien au plus récent.
    var appointments: [Date] = []

    var id: String { role == .other ? "autre-\(customID ?? "")" : role.rawValue }

    /// Intitulé affiché : celui choisi par l'utilisateur, sinon celui du rôle.
    var label: String {
        let chosen = customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return chosen.isEmpty ? role.label : chosen
    }

    /// Rendez-vous d'un médecin : une prise de sang complète est à faire une semaine avant.
    var isDoctor: Bool { doctor ?? role.isDoctor }

    /// Fiche ajoutée par l'utilisateur : la seule qui peut être supprimée.
    var isCustom: Bool { role == .other }

    /// Nouveau soignant hors liste, à compléter.
    static func custom() -> Caregiver {
        var caregiver = Caregiver(role: .other)
        caregiver.customID = UUID().uuidString
        caregiver.doctor = true
        return caregiver
    }

    init(role: Role, name: String = "", email: String = "", address: String = "", appointments: [Date] = []) {
        self.role = role
        self.name = name
        self.email = email
        self.address = address
        self.appointments = appointments.sorted()
    }

    /// Rendez-vous à venir, du plus proche au plus lointain.
    func upcoming(now: Date) -> [Date] {
        appointments.filter { $0 > now }.sorted()
    }

    /// Un seul rendez-vous : le prochain, sinon le dernier passé. L'écrire remplace tous les rendez-vous.
    var appointment: Date? {
        get { upcoming(now: .now).first ?? appointments.max() }
        set { appointments = newValue.map { [$0] } ?? [] }
    }

    private enum CodingKeys: String, CodingKey {
        case role, name, email, address, appointments, appointment, customLabel, customID, doctor
    }

    /// Lit aussi les fiches d'avant la version 72, qui n'avaient qu'un rendez-vous (`appointment`).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(Role.self, forKey: .role)
        customLabel = try container.decodeIfPresent(String.self, forKey: .customLabel) ?? ""
        customID = try container.decodeIfPresent(String.self, forKey: .customID)
        doctor = try container.decodeIfPresent(Bool.self, forKey: .doctor)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
        address = try container.decodeIfPresent(String.self, forKey: .address) ?? ""
        if let dates = try container.decodeIfPresent([Date].self, forKey: .appointments) {
            appointments = dates.sorted()
        } else if let date = try container.decodeIfPresent(Date.self, forKey: .appointment) {
            appointments = [date]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if !customLabel.isEmpty { try container.encode(customLabel, forKey: .customLabel) }
        try container.encodeIfPresent(customID, forKey: .customID)
        try container.encodeIfPresent(doctor, forKey: .doctor)
        try container.encode(name, forKey: .name)
        try container.encode(email, forKey: .email)
        try container.encode(address, forKey: .address)
        try container.encode(appointments, forKey: .appointments)
    }
}

struct BloodTest: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var note = ""
    /// Faite (sert de départ au rappel mensuel) ou seulement prévue.
    var done: Bool
}

struct CareAgenda: Codable, Equatable {
    var caregivers: [Caregiver] = Caregiver.Role.fixed.map { Caregiver(role: $0) }
    var tests: [BloodTest] = []

    /// Une fiche par soignant de la liste, dans l'ordre fixe, même après une mise à jour qui en ajoute ;
    /// puis les soignants ajoutés par l'utilisateur, dans leur ordre d'ajout.
    mutating func normalize() {
        var added: [Caregiver] = []
        for var caregiver in caregivers where caregiver.isCustom {
            // Deux fiches ajoutées ne partagent jamais le même identifiant.
            if (caregiver.customID ?? "").isEmpty || added.contains(where: { $0.id == caregiver.id }) {
                caregiver.customID = UUID().uuidString
            }
            added.append(caregiver)
        }
        caregivers = Caregiver.Role.fixed.map { role in caregivers.first { $0.role == role } ?? Caregiver(role: role) } + added
    }
}

/// Échéances de prises de sang, calculées (jamais enregistrées : elles suivent les rendez-vous).
struct BloodTestDue: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Rappel mensuel, un mois après la dernière prise de sang faite.
        case monthly
        /// Prise de sang complète, une semaine avant le rendez-vous de ce soignant.
        case beforeAppointment(id: String, label: String)
        /// Prévue à la main.
        case planned(String)
    }
    var kind: Kind
    var date: Date

    var id: String {
        switch kind {
        case .monthly: "mensuelle"
        case .beforeAppointment(let id, _): "rdv-\(id)-\(date.timeIntervalSinceReferenceDate)"
        case .planned(let note): "prevue-\(date.timeIntervalSinceReferenceDate)-\(note)"
        }
    }

    var title: String {
        switch kind {
        case .monthly: "Prise de sang mensuelle"
        case .beforeAppointment(_, let label): "Prise de sang complète avant le rendez-vous : \(label.lowercased())"
        case .planned(let note): note.isEmpty ? "Prise de sang prévue" : "Prise de sang prévue : \(note)"
        }
    }
}

enum CareAgendaRules {
    /// Échéances à venir ou en retard, de la plus proche à la plus lointaine.
    /// - Mensuelle : un mois après la dernière prise de sang faite (aucune notée : pas de rappel mensuel).
    /// - Avant un rendez-vous de médecin à venir : 7 jours avant, recalculée si le rendez-vous change ; pas d'échéance
    ///   si une prise de sang a déjà été faite dans les 7 jours qui précèdent le rendez-vous.
    /// - Prévues à la main : celles qui ne sont pas encore faites.
    static func due(_ agenda: CareAgenda, now: Date, calendar: Calendar = .current) -> [BloodTestDue] {
        var out: [BloodTestDue] = []
        let done = agenda.tests.filter(\.done).map(\.date)
        if let last = done.max(), let next = calendar.date(byAdding: .month, value: 1, to: last) {
            out.append(BloodTestDue(kind: .monthly, date: next))
        }
        for caregiver in agenda.caregivers where caregiver.isDoctor {
            // Une échéance par rendez-vous à venir : plusieurs rendez-vous peuvent être notés à la suite.
            for appointment in caregiver.upcoming(now: now) {
                guard let date = calendar.date(byAdding: .day, value: -7, to: appointment) else { continue }
                if done.contains(where: { $0 >= date && $0 <= appointment }) { continue }
                out.append(BloodTestDue(kind: .beforeAppointment(id: caregiver.id, label: caregiver.label), date: date))
            }
        }
        for test in agenda.tests where !test.done {
            out.append(BloodTestDue(kind: .planned(test.note), date: test.date))
        }
        return out.sorted { $0.date < $1.date }
    }
}

enum CareAgendaStore {
    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("rendez-vous.json")
    }

    static func load() -> CareAgenda {
        var agenda = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CareAgenda.self, from: $0) } ?? CareAgenda()
        agenda.normalize()
        return agenda
    }

    static func save(_ agenda: CareAgenda) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(agenda).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static let prefix = "suivi.prise-de-sang."

    static func removeReminders() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }

    /// Rappels par notification (message et son), à 9 h 15 : une semaine avant, puis la veille, de chaque rendez-vous
    /// à venir et de chaque prise de sang à faire. Refaits à chaque enregistrement.
    static func scheduleReminders(_ agenda: CareAgenda, now: Date = .now) async {
        await removeReminders()
        // Module déconnecté : aucun rappel.
        guard AppModule.careAgenda.isConnected else { return }
        let center = UNUserNotificationCenter.current()
        // iOS garde 64 notifications en attente par app, toutes fonctions confondues : les plus proches d'abord.
        for reminder in CareAgendaRules.reminders(agenda, now: now).prefix(30) {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fire)
            try? await center.add(UNNotificationRequest(
                identifier: prefix + reminder.id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
        }
    }
}

/// Un rappel à envoyer : une semaine avant ou la veille d'un rendez-vous ou d'une prise de sang.
struct CareReminder: Identifiable, Equatable {
    let id: String
    let fire: Date
    let title: String
    let body: String
}

extension CareAgendaRules {
    /// Jours avant l'échéance où un rappel part : une semaine avant, puis la veille.
    static let reminderLeads = [7, 1]
    /// Heure des rappels : 9 h 15.
    static let reminderHour = 9
    static let reminderMinute = 15

    /// Rappels à venir, du plus proche au plus lointain : pour chaque rendez-vous de chaque soignant et pour chaque
    /// prise de sang à faire (mensuelle, avant un rendez-vous de médecin, ou prévue à la main).
    static func reminders(_ agenda: CareAgenda, now: Date, calendar: Calendar = .current) -> [CareReminder] {
        var out: [CareReminder] = []
        func add(event: Date, key: String, title: String, what: String, showsTime: Bool) {
            for lead in reminderLeads {
                guard let day = calendar.date(byAdding: .day, value: -lead, to: calendar.startOfDay(for: event)),
                      let fire = calendar.date(bySettingHour: reminderHour, minute: reminderMinute, second: 0, of: day),
                      fire > now else { continue }
                let when = lead == 1 ? "demain" : "dans une semaine"
                let date = event.formatted(.dateTime.weekday(.wide).day().month(.wide))
                let time = showsTime ? " à \(event.formatted(date: .omitted, time: .shortened))" : ""
                out.append(CareReminder(id: "\(key)-\(event.timeIntervalSinceReferenceDate)-j\(lead)", fire: fire, title: title,
                                        body: "\(what) \(when) : \(date)\(time)."))
            }
        }
        for caregiver in agenda.caregivers {
            let who = caregiver.name.isEmpty ? caregiver.label : "\(caregiver.label) (\(caregiver.name))"
            for appointment in caregiver.upcoming(now: now) {
                add(event: appointment, key: "rdv-\(caregiver.id)", title: "Rendez-vous", what: who, showsTime: true)
            }
        }
        for due in due(agenda, now: now, calendar: calendar) where due.date > now {
            add(event: due.date, key: due.id, title: "Prise de sang", what: due.title, showsTime: false)
        }
        return out.sorted { $0.fire < $1.fire }
    }
}

/// Écran « RDVs » du menu ☰ : rendez-vous des soignants, puis prises de sang.
struct CareAgendaView: View {
    @State private var agenda = CareAgendaStore.load()
    @State private var editingCaregiver: Caregiver?
    @State private var editingTest: BloodTest?
    @State private var saveFailed = false

    var body: some View {
        NavigationStack {
            List {
                sections
            }
            .themedList()
            .navigationTitle("RDVs")
            .menuButton()
            // Feuilles posées sur la liste, pas sur les rubriques : sur une rubrique, la feuille est recopiée sur
            // chaque ligne et se refermait aussitôt ouverte (constaté le 18/11/2026).
            .sheet(item: $editingCaregiver) { caregiver in
                CaregiverEditor(caregiver: caregiver, isNew: !agenda.caregivers.contains { $0.id == caregiver.id }) { saved in
                    if let saved {
                        if let index = agenda.caregivers.firstIndex(where: { $0.id == saved.id }) { agenda.caregivers[index] = saved } else { agenda.caregivers.append(saved) }
                    } else {
                        agenda.caregivers.removeAll { $0.id == caregiver.id && $0.isCustom }
                    }
                    persist()
                }
            }
            .sheet(item: $editingTest) { test in
                BloodTestEditor(test: test, isNew: !agenda.tests.contains { $0.id == test.id }) { saved in
                    if let saved {
                        if let index = agenda.tests.firstIndex(where: { $0.id == saved.id }) { agenda.tests[index] = saved } else { agenda.tests.append(saved) }
                    } else {
                        agenda.tests.removeAll { $0.id == test.id }
                    }
                    persist()
                }
            }
        }
    }

    @ViewBuilder private var sections: some View {
        let now = Date.now
        Section {
            ForEach(agenda.caregivers) { caregiver in
                Button {
                    editingCaregiver = caregiver
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: caregiver.role.symbol).frame(width: 28).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(caregiver.name.isEmpty ? caregiver.label : "\(caregiver.label) · \(caregiver.name)")
                                .foregroundStyle(.primary)
                            let upcoming = caregiver.upcoming(now: now)
                            if !upcoming.isEmpty {
                                // Tous les rendez-vous à venir, un par ligne.
                                ForEach(upcoming, id: \.self) { appointment in
                                    Text(appointment.formatted(date: .complete, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(Theme.accent)
                                }
                            } else if let last = caregiver.appointments.max() {
                                Text("Dernier : " + last.formatted(date: .complete, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Pas de rendez-vous noté").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
            }
            Button {
                editingCaregiver = .custom()
            } label: {
                Label("Ajouter un médecin ou un soignant", systemImage: "plus")
            }
        } header: {
            Text("Rendez-vous")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Touche une ligne pour modifier son intitulé, ses coordonnées et ses rendez-vous.")
                if saveFailed { Text("L'enregistrement a échoué. Réessaie.").foregroundStyle(.orange) }
            }
        }

        Section {
            let due = CareAgendaRules.due(agenda, now: now)
            if due.isEmpty {
                Text("Aucune prise de sang à prévoir pour l'instant.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(due) { item in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: item.date < now ? "exclamationmark.circle.fill" : "calendar.badge.clock")
                        .foregroundStyle(item.date < now ? Color.orange : Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                        Text((item.date < now ? "En retard depuis le " : "À faire le ") + item.date.formatted(date: .complete, time: .omitted))
                            .font(.caption)
                            .foregroundStyle(item.date < now ? Color.orange : Color.secondary)
                    }
                }
            }
            ForEach(agenda.tests.sorted { $0.date > $1.date }.prefix(6)) { test in
                Button {
                    editingTest = test
                } label: {
                    HStack {
                        Image(systemName: test.done ? "checkmark.circle.fill" : "circle").foregroundStyle(test.done ? Theme.good : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(test.date.formatted(date: .abbreviated, time: .omitted) + (test.done ? " · faite" : " · prévue"))
                                .foregroundStyle(.primary)
                            if !test.note.isEmpty { Text(test.note).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            Button {
                editingTest = BloodTest(date: now, done: true)
            } label: {
                Label("Noter une prise de sang", systemImage: "plus")
            }
        } header: {
            Text("Prises de sang")
        } footer: {
            Text("Prise de sang à faire un mois après la dernière, et une prise de sang complète une semaine avant chaque rendez-vous de médecin (date recalculée si le rendez-vous change). Deux rappels avec un son, à 9 h 15 : une semaine avant et la veille, pour chaque rendez-vous et chaque prise de sang.")
        }
    }

    private func persist() {
        saveFailed = !CareAgendaStore.save(agenda)
        let snapshot = agenda
        Task { await CareAgendaStore.scheduleReminders(snapshot) }
    }
}

private struct CaregiverEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var caregiver: Caregiver
    /// Soignant en cours d'ajout, pas encore enregistré.
    let isNew: Bool
    /// nil : fiche supprimée (soignant ajouté seulement).
    let onSave: (Caregiver?) -> Void
    /// Rendez-vous en cours de saisie : un identifiant par ligne, pour qu'une date modifiée ne change pas de ligne.
    @State private var drafts: [AppointmentDraft] = []
    @State private var confirmingDelete = false

    private struct AppointmentDraft: Identifiable {
        let id = UUID()
        var date: Date
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(caregiver.isCustom ? "Intitulé (ex. Ophtalmologue)" : caregiver.role.label, text: $caregiver.customLabel)
                    if caregiver.isCustom {
                        Toggle("Médecin", isOn: Binding(get: { caregiver.isDoctor }, set: { caregiver.doctor = $0 }))
                    }
                } header: {
                    Text("Intitulé")
                } footer: {
                    Text(caregiver.isCustom
                         ? "Médecin : une prise de sang complète est rappelée une semaine avant chaque rendez-vous."
                         : "Laisse vide pour garder « \(caregiver.role.label) ».")
                }
                Section("Coordonnées") {
                    TextField("Nom", text: $caregiver.name)
                    TextField("Adresse e-mail", text: $caregiver.email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Adresse", text: $caregiver.address, axis: .vertical)
                }
                Section {
                    ForEach($drafts) { $draft in
                        DatePicker("Rendez-vous", selection: $draft.date)
                            .foregroundStyle(draft.date < .now ? Color.secondary : Color.primary)
                    }
                    .onDelete { drafts.remove(atOffsets: $0) }
                    Button {
                        addAppointment()
                    } label: {
                        Label(drafts.isEmpty ? "Ajouter un rendez-vous" : "Ajouter un autre rendez-vous", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Rendez-vous")
                } footer: {
                    Text((drafts.isEmpty ? "" : "Glisse vers la gauche pour supprimer un rendez-vous. ")
                         + (caregiver.isDoctor ? "Une prise de sang complète est rappelée une semaine avant chaque rendez-vous à venir." : ""))
                }
                if caregiver.isCustom && !isNew {
                    Section {
                        Button("Supprimer ce soignant", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .themedList()
            .navigationTitle(isNew ? "Nouveau soignant" : "Rendez-vous")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        caregiver.customLabel = caregiver.customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        caregiver.appointments = drafts.map(\.date).sorted()
                        onSave(caregiver)
                        dismiss()
                    }
                    // Un soignant ajouté n'a pas d'intitulé d'origine : il en faut un.
                    .disabled(caregiver.isCustom && caregiver.customLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Supprimer ce soignant et ses rendez-vous ?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    onSave(nil)
                    dismiss()
                }
                Button("Annuler", role: .cancel) {}
            }
            .onAppear {
                drafts = caregiver.appointments.sorted().map { AppointmentDraft(date: $0) }
            }
        }
    }

    /// Nouveau rendez-vous : une semaine après le dernier noté (même heure), sinon demain à la même heure. La date
    /// se règle ensuite.
    private func addAppointment() {
        let calendar = Calendar.current
        let next: Date
        if let last = drafts.map(\.date).max(), last > .now {
            next = calendar.date(byAdding: .day, value: 7, to: last) ?? last
        } else {
            next = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now
        }
        drafts.append(AppointmentDraft(date: next))
    }
}

private struct BloodTestEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var test: BloodTest
    let isNew: Bool
    /// nil : supprimée.
    let onSave: (BloodTest?) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Date", selection: $test.date, displayedComponents: .date)
                    Toggle("Déjà faite", isOn: $test.done)
                    TextField("Note (ex. bilan complet, à jeun)", text: $test.note, axis: .vertical)
                } footer: {
                    Text(test.done ? "Le rappel mensuel repart de cette date." : "Elle apparaîtra dans les prises de sang à faire.")
                }
                if !isNew {
                    Section {
                        Button("Supprimer", role: .destructive) {
                            onSave(nil)
                            dismiss()
                        }
                    }
                }
            }
            .themedList()
            .navigationTitle("Prise de sang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        onSave(test)
                        dismiss()
                    }
                }
            }
        }
    }
}
