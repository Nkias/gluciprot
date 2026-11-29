import SwiftUI
import UserNotifications

/// Tranche du profil de basale : débit programmé à partir d'une heure, jusqu'à la tranche suivante.
struct BasalSegment: Identifiable, Codable, Hashable {
    var id = UUID()
    /// Minutes depuis minuit, par pas de 30 min.
    var startMinutes: Int
    var unitsPerHour: Double
}

/// Basale temporaire ou suspension, saisie à la main : sans Loop, la pompe ne transmet rien.
struct BasalOverride: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case temporary, suspension

        var id: String { rawValue }
        var label: String { self == .temporary ? "Basale temporaire" : "Suspension" }
    }

    enum RateMode: String, Codable, CaseIterable, Identifiable {
        case percent, unitsPerHour

        var id: String { rawValue }
        var label: String { self == .percent ? "En %" : "En U/h" }

        /// Valeur équivalente dans l'autre mode, pour qu'un 80 % ne devienne pas 80 U/h.
        /// Sans profil connu : 100 % ou 0 U/h, à saisir.
        static func convert(_ value: Double, from: RateMode, to: RateMode, programmed: Double?) -> Double {
            guard from != to else { return value }
            guard let programmed, programmed > 0 else { return to == .percent ? 100 : 0 }
            return to == .percent
                ? (value / programmed * 100).rounded()
                : (programmed * value / 100 * 100).rounded() / 100
        }
    }

    var id = UUID()
    var kind: Kind
    var start: Date
    var end: Date
    var rateMode = RateMode.percent
    /// Pourcentage de la basale programmée, ou débit en U/h, selon `rateMode`. Ignoré pour une suspension.
    var value: Double = 100

    /// Débit réellement délivré, la basale programmée valant `programmed` U/h à ce moment.
    func rate(programmed: Double) -> Double {
        switch kind {
        case .suspension: 0
        case .temporary: rateMode == .percent ? programmed * value / 100 : value
        }
    }

    /// « Suspension », « Basale temporaire à 50 % », « Basale temporaire à 0,4 U/h ».
    var title: String {
        switch kind {
        case .suspension: kind.label
        case .temporary: "\(kind.label) à \(value.fr(rateMode == .percent ? 0 : 2)) \(rateMode == .percent ? "%" : "U/h")"
        }
    }
}

/// Basale temporaire répétée chaque jour à la même heure, tant qu'elle est active. L'app ne
/// commande pas la pompe : elle la compte dans ses calculs et rappelle de la programmer.
struct BasalProgram: Identifiable, Codable, Hashable {
    /// Une application de la basale programmée, un jour donné.
    struct Occurrence: Identifiable {
        var program: BasalProgram
        /// Jour où elle commence (minuit).
        var day: Date
        var override: BasalOverride

        var id: String { "\(program.id)-\(day.timeIntervalSince1970)" }
    }

    var id = UUID()
    /// Heure de début, en minutes depuis minuit.
    var startMinutes = 0
    var durationMinutes = 7 * 60
    var rateMode = BasalOverride.RateMode.unitsPerHour
    /// Pourcentage de la basale programmée, ou débit en U/h, selon `rateMode`.
    var value: Double = 0.8
    /// Premier jour où elle s'applique (minuit).
    var firstDay = Calendar.current.startOfDay(for: .now)
    /// Dernier jour où elle commence ; nil : jusqu'à ce qu'on l'arrête.
    var lastDay: Date?
    var isActive = true
    /// Jours (minuit) où elle ne s'applique pas, pour une exception.
    var skippedDays: [Date] = []
    /// Rappel, en minutes avant le début ; nil : pas de rappel.
    var reminderLead: Int? = 0

    /// « 0,8 U/h » ou « 80 % ».
    var rateText: String {
        "\(value.fr(rateMode == .percent ? 0 : 2)) \(rateMode == .percent ? "%" : "U/h")"
    }

    /// « 00:00 – 07:00 ».
    var hoursText: String {
        "\(timeLabel(startMinutes)) – \(timeLabel((startMinutes + durationMinutes) % (24 * 60)))"
    }

    /// Applications qui touchent la période (celle de la veille peut déborder sur la nuit).
    func occurrences(in interval: DateInterval, includingSkipped: Bool = false, calendar: Calendar = .current) -> [Occurrence] {
        guard isActive, durationMinutes > 0 else { return [] }
        var result: [Occurrence] = []
        var day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: interval.start)) ?? interval.start
        while day < interval.end {
            if applies(on: day, includingSkipped: includingSkipped, calendar: calendar),
               let start = calendar.date(bySettingHour: startMinutes / 60, minute: startMinutes % 60, second: 0, of: day) {
                let end = start.addingTimeInterval(Double(durationMinutes) * 60)
                if start < interval.end && end > interval.start {
                    let override = BasalOverride(kind: .temporary, start: start, end: end, rateMode: rateMode, value: value)
                    result.append(Occurrence(program: self, day: day, override: override))
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    func applies(on day: Date, includingSkipped: Bool = false, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: day)
        return isActive
            && day >= calendar.startOfDay(for: firstDay)
            && lastDay.map { day <= calendar.startOfDay(for: $0) } ?? true
            && (includingSkipped || !isSkipped(day, calendar: calendar))
    }

    func isSkipped(_ day: Date, calendar: Calendar = .current) -> Bool {
        skippedDays.contains { calendar.isDate($0, inSameDayAs: day) }
    }
}

/// Basale délivrée d'après le profil saisi, corrigée par les basales temporaires et les suspensions.
enum BasalSchedule {
    /// Débit programmé à une heure donnée (0 sans profil). Avant la première tranche, la dernière
    /// tranche de la veille continue.
    static func programmedRate(at date: Date, profile: [BasalSegment], calendar: Calendar = .current) -> Double {
        let sorted = profile.sorted { $0.startMinutes < $1.startMinutes }
        guard let last = sorted.last else { return 0 }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return (sorted.last { $0.startMinutes <= minutes } ?? last).unitsPerHour
    }

    /// Total programmé sur 24 h, en U.
    static func dailyTotal(_ profile: [BasalSegment]) -> Double {
        let sorted = profile.sorted { $0.startMinutes < $1.startMinutes }
        guard let first = sorted.first, let last = sorted.last else { return 0 }
        var total = 0.0
        for (segment, next) in zip(sorted, sorted.dropFirst()) {
            total += segment.unitsPerHour * Double(next.startMinutes - segment.startMinutes) / 60
        }
        // La dernière tranche va jusqu'à la première du lendemain.
        total += last.unitsPerHour * Double(24 * 60 - last.startMinutes + first.startMinutes) / 60
        return total
    }

    /// Segments à débit constant sur la période, depuis `since` et jusqu'à maintenant au plus tard.
    static func deliveries(
        in interval: DateInterval,
        profile: [BasalSegment],
        overrides: [BasalOverride],
        since: Date,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> [InsulinDelivery] {
        guard !profile.isEmpty else { return [] }
        let start = max(interval.start, since)
        let end = min(interval.end, now)
        guard start < end else { return [] }

        // Coupures : changements de tranche chaque jour, début et fin de chaque saisie.
        var cuts: Set<Date> = [start, end]
        var day = calendar.startOfDay(for: start)
        while day < end {
            for segment in profile {
                // Heure d'horloge : les jours de changement d'heure durent 23 ou 25 h.
                if let cut = calendar.date(bySettingHour: segment.startMinutes / 60, minute: segment.startMinutes % 60, second: 0, of: day), cut > start, cut < end {
                    cuts.insert(cut)
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        for override in overrides {
            for cut in [override.start, override.end] where cut > start && cut < end {
                cuts.insert(cut)
            }
        }

        let sorted = cuts.sorted()
        return zip(sorted, sorted.dropFirst()).map { from, to in
            let programmed = programmedRate(at: from, profile: profile, calendar: calendar)
            // Deux saisies qui se chevauchent : la plus récente l'emporte.
            let active = overrides.last { $0.start <= from && from < $0.end }
            let rate = active?.rate(programmed: programmed) ?? programmed
            return InsulinDelivery(kind: .basal, start: from, end: to, units: rate * to.timeIntervalSince(from) / 3600, unitsPerHour: rate)
        }
    }
}

extension Store {
    /// Basale délivrée sur la période, d'après le profil et les saisies manuelles.
    func basalDeliveries(in interval: DateInterval) -> [InsulinDelivery] {
        BasalSchedule.deliveries(
            in: interval,
            profile: settings.basalProfile,
            overrides: allBasalOverrides(in: interval),
            since: settings.basalProfileStart
        )
    }

    /// Applications des basales programmées chaque jour sur la période.
    func basalProgramOccurrences(in interval: DateInterval, includingSkipped: Bool = false) -> [BasalProgram.Occurrence] {
        settings.basalPrograms.flatMap { $0.occurrences(in: interval, includingSkipped: includingSkipped) }.sorted { $0.override.start < $1.override.start }
    }

    /// Basales programmées puis saisies ponctuelles : en cas de chevauchement, la saisie
    /// ponctuelle (placée après) l'emporte.
    func allBasalOverrides(in interval: DateInterval) -> [BasalOverride] {
        basalProgramOccurrences(in: interval).map(\.override) + basalOverrides
    }

    /// Saute la basale programmée ce jour-là (exception), ou la rétablit.
    func toggleSkip(_ occurrence: BasalProgram.Occurrence) {
        guard let index = settings.basalPrograms.firstIndex(where: { $0.id == occurrence.program.id }) else { return }
        let calendar = Calendar.current
        if let skipped = settings.basalPrograms[index].skippedDays.firstIndex(where: { calendar.isDate($0, inSameDayAs: occurrence.day) }) {
            settings.basalPrograms[index].skippedDays.remove(at: skipped)
        } else {
            settings.basalPrograms[index].skippedDays.append(occurrence.day)
            // Les exceptions passées n'ont plus d'intérêt au-delà d'un an.
            let limit = calendar.date(byAdding: .year, value: -1, to: .now) ?? .distantPast
            settings.basalPrograms[index].skippedDays.removeAll { $0 < limit }
        }
    }

    /// Basales temporaires et suspensions qui touchent cette journée.
    func basalOverrides(on day: Date) -> [BasalOverride] {
        guard let interval = Calendar.current.dateInterval(of: .day, for: day) else { return [] }
        return basalOverrides
            .filter { $0.start < interval.end && $0.end > interval.start }
            .sorted { $0.start < $1.start }
    }

    func upsert(_ override: BasalOverride) {
        if let index = basalOverrides.firstIndex(where: { $0.id == override.id }) {
            basalOverrides[index] = override
        } else {
            basalOverrides.append(override)
        }
    }
}

/// « 06:30 » pour 390 minutes.
func timeLabel(_ minutes: Int) -> String {
    String(format: "%02d:%02d", minutes / 60, minutes % 60)
}

// MARK: - Profil (Configuration)

/// Saisie du profil de basale, recopié depuis la pompe.
struct BasalProfileView: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        // Loop utilisé : le profil est le programme de basale de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Form {
            Section {
                Group {
                ForEach($store.settings.basalProfile) { $segment in
                    HStack {
                        if segment.startMinutes == 0 && segment.id == store.settings.basalProfile.first?.id {
                            // La première tranche commence toujours à minuit.
                            Text("00:00").monospacedDigit()
                        } else {
                            Picker("Début", selection: $segment.startMinutes) {
                                ForEach(Array(stride(from: 30, to: 24 * 60, by: 30)), id: \.self) {
                                    Text(timeLabel($0)).tag($0)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        Spacer()
                        TextField("0", value: $segment.unitsPerHour, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("U/h").foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    store.settings.basalProfile.remove(atOffsets: offsets)
                    normalize()
                }
                .deleteDisabled(owned)

                if !owned {
                    Button {
                        addSegment()
                    } label: {
                        Label("Ajouter une tranche", systemImage: "plus.circle")
                    }
                    .disabled((store.settings.basalProfile.last?.startMinutes ?? 0) >= 23 * 60 + 30)
                }
                }
                .disabled(owned)
                if owned { LoopOwnedNote() }
            } header: {
                Text(owned ? "Programme de basale de Loop" : "Débits programmés")
            } footer: {
                Text(owned ? "C'est le programme de basale de Loop, celui que suit la pompe. Il se modifie dans les réglages de Loop." : "Recopie les tranches de ta pompe. Chaque débit s'applique jusqu'à la tranche suivante. Glisse vers la gauche pour supprimer une tranche.")
            }

            if !store.settings.basalProfile.isEmpty {
                Section {
                    LabeledContent("Total sur 24 h", value: "\(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(2)) U")
                    DatePicker("Pris en compte depuis le", selection: $store.settings.basalProfileStart, in: ...Date.now, displayedComponents: .date)
                } footer: {
                    Text("La basale est ajoutée aux graphiques et aux totaux à partir de cette date. Si tu changes ton profil, l'historique est recalculé avec le nouveau profil.")
                }
            }
        }
        .navigationTitle("Profil de basale")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.settings.basalProfile.map(\.startMinutes)) { normalize() }
    }

    private func addSegment() {
        var profile = store.settings.basalProfile
        if profile.isEmpty {
            profile.append(BasalSegment(startMinutes: 0, unitsPerHour: 0))
            // Le profil commence à compter le jour où il est saisi.
            store.settings.basalProfileStart = Calendar.current.startOfDay(for: .now)
        } else if let last = profile.last {
            profile.append(BasalSegment(startMinutes: min(last.startMinutes + 60, 23 * 60 + 30), unitsPerHour: last.unitsPerHour))
        }
        store.settings.basalProfile = profile
    }

    /// Trie les tranches, retire les doublons d'heure et fait commencer la première à minuit.
    private func normalize() {
        var seen = Set<Int>()
        var profile = store.settings.basalProfile
            .sorted { $0.startMinutes < $1.startMinutes }
            .filter { seen.insert($0.startMinutes).inserted }
        if !profile.isEmpty { profile[0].startMinutes = 0 }
        if profile != store.settings.basalProfile {
            store.settings.basalProfile = profile
        }
    }
}

// MARK: - Journée

/// Basale de la journée : total estimé, saisies manuelles et bouton d'ajout.
struct BasalDaySection: View {
    @Environment(Store.self) private var store
    let day: Date

    var body: some View {
        let overrides = store.basalOverrides(on: day)
        let programmed = Calendar.current.dateInterval(of: .day, for: day).map {
            store.basalProgramOccurrences(in: $0, includingSkipped: true).filter { Calendar.current.isDate($0.day, inSameDayAs: day) }
        } ?? []
        Section {
            if store.settings.basalProfile.isEmpty {
                Text("Saisis ton profil de basale dans Configuration › Profil de basale pour l'ajouter au total d'insuline.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(programmed) { occurrence in
                    let skipped = occurrence.program.isSkipped(occurrence.day)
                    NavigationLink {
                        BasalProgramEditor(program: occurrence.program)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Basale programmée à \(occurrence.program.rateText)", systemImage: "repeat")
                                .strikethrough(skipped)
                            Text(skipped ? "\(occurrence.program.hoursText) · sautée cette fois" : "\(occurrence.program.hoursText) · tous les jours")
                                .font(.subheadline)
                                .foregroundStyle(skipped ? .orange : .secondary)
                        }
                    }
                    .swipeActions {
                        Button(skipped ? "Rétablir" : "Pas cette fois") {
                            store.toggleSkip(occurrence)
                        }
                        .tint(skipped ? .green : .orange)
                    }
                }

                ForEach(overrides) { override in
                    NavigationLink {
                        BasalOverrideEditor(override: override)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(override.title, systemImage: override.kind == .suspension ? "pause.circle" : "clock.arrow.circlepath")
                            Text("\(override.start.formatted(date: .omitted, time: .shortened)) – \(override.end.formatted(date: Calendar.current.isDate(override.end, inSameDayAs: override.start) ? .omitted : .abbreviated, time: .shortened))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = Set(offsets.map { overrides[$0].id })
                    store.basalOverrides.removeAll { ids.contains($0.id) }
                }

                NavigationLink {
                    BasalOverrideEditor(override: nil, defaultStart: defaultStart)
                } label: {
                    Label("Ajouter une basale temporaire ou une suspension", systemImage: "plus.circle")
                }
                NavigationLink {
                    BasalProgramEditor(program: nil)
                } label: {
                    Label("Programmer une basale chaque jour", systemImage: "repeat.circle")
                }
            }
        } header: {
            Text("Basale temporaire et suspensions")
        } footer: {
            if !store.settings.basalProfile.isEmpty {
                Text("Saisis ce que tu as programmé sur la pompe : la basale du jour et les graphiques en tiennent compte. Une basale programmée chaque jour se saute pour une fois en glissant vers la gauche.")
            }
        }
    }

    /// Aujourd'hui : maintenant. Un autre jour : midi.
    private var defaultStart: Date {
        if Calendar.current.isDateInToday(day) { return .now }
        return Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
    }
}

/// Ajout ou modification d'une basale temporaire ou d'une suspension.
struct BasalOverrideEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BasalOverride
    @State private var durationMinutes: Int
    /// Basale temporaire à refaire chaque jour : enregistrée comme basale programmée.
    @State private var repeatsDaily = false
    @Environment(\.loopBridge) private var loop
    private let isNew: Bool

    /// Durées proposées : de 15 min à 24 h, par quart d'heure.
    private static let durations = Array(stride(from: 15, through: 24 * 60, by: 15))

    init(override: BasalOverride?, defaultStart: Date = .now) {
        let draft = override ?? BasalOverride(kind: .temporary, start: defaultStart, end: defaultStart.addingTimeInterval(3600))
        _draft = State(initialValue: draft)
        let minutes = Int((draft.end.timeIntervalSince(draft.start) / 60).rounded())
        // Une durée saisie avant arrondi au quart d'heure le plus proche.
        _durationMinutes = State(initialValue: max(15, min(24 * 60, (minutes + 7) / 15 * 15)))
        isNew = override == nil
    }

    var body: some View {
        Form {
            Section {
                Picker("Type", selection: $draft.kind) {
                    ForEach(BasalOverride.Kind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                DatePicker("Début", selection: $draft.start)
                Picker("Durée", selection: $durationMinutes) {
                    ForEach(Self.durations, id: \.self) { Text(durationLabel($0)).tag($0) }
                }
                LabeledContent("Fin", value: end.formatted(date: .abbreviated, time: .shortened))
                // Avec Loop, une basale qui revient chaque jour se saisit dans le programme de basale de Loop.
                if isNew && draft.kind == .temporary && !LoopPresence.isUsed(inLoop: loop != nil) {
                    Toggle("Répéter tous les jours", isOn: $repeatsDaily)
                }
            } footer: {
                if repeatsDaily {
                    Text("Elle sera comptée chaque jour à cette heure, avec un rappel pour la programmer sur la pompe. Tu pourras sauter un jour, ou l'arrêter.")
                }
            }

            if draft.kind == .temporary {
                Section {
                    Picker("Débit", selection: $draft.rateMode) {
                        ForEach(BasalOverride.RateMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    NumberRow(
                        title: draft.rateMode == .percent ? "Pourcentage" : "Débit",
                        value: $draft.value,
                        unit: draft.rateMode == .percent ? "%" : "U/h"
                    )
                } footer: {
                    Text(draft.rateMode == .percent
                         ? "Pourcentage de ta basale programmée : 100 % ne change rien, 50 % la divise par deux, 0 % l'arrête."
                         : "Débit fixe pendant toute la durée, quel que soit ton profil.")
                }
            } else {
                Section {
                    Text("Aucune basale n'est délivrée pendant la suspension.")
                        .foregroundStyle(.secondary)
                }
            }

            if !isNew {
                Section {
                    Button("Supprimer", role: .destructive) {
                        store.basalOverrides.removeAll { $0.id == draft.id }
                        dismiss()
                    }
                }
            }
        }
        .onChange(of: draft.rateMode) { old, new in
            let programmed = store.settings.basalProfile.isEmpty ? nil : BasalSchedule.programmedRate(at: draft.start, profile: store.settings.basalProfile)
            draft.value = BasalOverride.RateMode.convert(draft.value, from: old, to: new, programmed: programmed)
        }
        .navigationTitle(isNew ? "Nouvelle saisie" : "Modifier")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") {
                    if repeatsDaily && draft.kind == .temporary {
                        let calendar = Calendar.current
                        let components = calendar.dateComponents([.hour, .minute], from: draft.start)
                        store.settings.basalPrograms.append(BasalProgram(
                            startMinutes: (components.hour ?? 0) * 60 + (components.minute ?? 0),
                            durationMinutes: durationMinutes,
                            rateMode: draft.rateMode,
                            value: draft.value,
                            firstDay: calendar.startOfDay(for: draft.start)
                        ))
                    } else {
                        var saved = draft
                        saved.end = end
                        store.upsert(saved)
                    }
                    dismiss()
                }
                .disabled(draft.kind == .temporary && draft.value < 0)
            }
        }
    }

    private var end: Date { draft.start.addingTimeInterval(Double(durationMinutes) * 60) }

    private func durationLabel(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(String(format: "%02d", rest))"
    }
}

// MARK: - Basales programmées chaque jour

/// Liste des basales programmées chaque jour (Configuration).
struct BasalProgramsView: View {
    @Environment(Store.self) private var store

    var body: some View {
        List {
            Section {
                ForEach(store.settings.basalPrograms) { program in
                    NavigationLink {
                        BasalProgramEditor(program: program)
                    } label: {
                        BasalProgramRow(program: program)
                    }
                }
                .onDelete { store.settings.basalPrograms.remove(atOffsets: $0) }

                NavigationLink {
                    BasalProgramEditor(program: nil)
                } label: {
                    Label("Programmer une basale chaque jour", systemImage: "plus.circle")
                }
            } footer: {
                Text("Pour une baisse ou une hausse qui revient chaque jour (la nuit, par exemple) sans changer ton profil. Gluciprote ne commande pas la pompe : elle compte cette basale dans ses calculs et te rappelle de la programmer.")
            }
        }
        .navigationTitle("Basales programmées")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BasalProgramRow: View {
    let program: BasalProgram

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(program.rateText) · \(program.hoursText)")
            Text(status)
                .font(.subheadline)
                .foregroundStyle(program.isActive ? Color.secondary : Color.orange)
        }
    }

    private var status: String {
        guard program.isActive else { return "Arrêtée" }
        if let lastDay = program.lastDay {
            return "Tous les jours jusqu'au \(lastDay.formatted(.dateTime.day().month(.wide)))"
        }
        return "Tous les jours"
    }
}

/// Création ou modification d'une basale programmée chaque jour.
struct BasalProgramEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BasalProgram
    private let isNew: Bool

    private static let durations = Array(stride(from: 15, through: 24 * 60, by: 15))
    private static let leads: [Int?] = [nil, 0, 15, 30, 60, 90, 120]

    init(program: BasalProgram?) {
        _draft = State(initialValue: program ?? BasalProgram())
        isNew = program == nil
    }

    var body: some View {
        Form {
            if !isNew {
                Section {
                    Toggle("Active", isOn: $draft.isActive)
                }
            }

            Section {
                Picker("Début", selection: $draft.startMinutes) {
                    ForEach(Array(stride(from: 0, to: 24 * 60, by: 15)), id: \.self) { Text(timeLabel($0)).tag($0) }
                }
                Picker("Durée", selection: $draft.durationMinutes) {
                    ForEach(Self.durations, id: \.self) { Text(durationLabel($0)).tag($0) }
                }
                LabeledContent("Heures", value: draft.hoursText)
            } header: {
                Text("Chaque jour")
            }

            Section {
                Picker("Débit", selection: $draft.rateMode) {
                    ForEach(BasalOverride.RateMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                NumberRow(
                    title: draft.rateMode == .percent ? "Pourcentage" : "Débit",
                    value: $draft.value,
                    unit: draft.rateMode == .percent ? "%" : "U/h"
                )
                if let programmed = programmedRate {
                    LabeledContent("Profil à cette heure", value: "\(programmed.fr(2)) U/h")
                }
            } footer: {
                Text(draft.rateMode == .percent
                     ? "Pourcentage de ta basale programmée : 100 % ne change rien, 90 % la baisse de 10 %."
                     : "Débit fixe pendant toute la durée, quel que soit ton profil.")
            }

            Section {
                DatePicker("À partir du", selection: $draft.firstDay, displayedComponents: .date)
                Toggle("Jusqu'à une date", isOn: Binding(
                    get: { draft.lastDay != nil },
                    set: { draft.lastDay = $0 ? Calendar.current.date(byAdding: .day, value: 7, to: draft.firstDay) : nil }
                ))
                if draft.lastDay != nil {
                    DatePicker("Dernier jour", selection: Binding(
                        get: { draft.lastDay ?? draft.firstDay },
                        set: { draft.lastDay = $0 }
                    ), in: draft.firstDay..., displayedComponents: .date)
                }
            } header: {
                Text("Période")
            }

            Section {
                Picker("Rappel", selection: $draft.reminderLead) {
                    ForEach(Self.leads, id: \.self) { Text(leadLabel($0)).tag($0) }
                }
            } footer: {
                Text("Notification pour programmer la basale temporaire sur la pompe ou dans Loop. Sur la plupart des pompes, elle démarre dès qu'on la lance : un rappel à l'heure du début évite de la lancer trop tôt.")
            }

            if !isNew {
                Section {
                    Button("Supprimer", role: .destructive) {
                        store.settings.basalPrograms.removeAll { $0.id == draft.id }
                        dismiss()
                    }
                }
            }
        }
        .onChange(of: draft.rateMode) { old, new in
            draft.value = BasalOverride.RateMode.convert(draft.value, from: old, to: new, programmed: programmedRate)
        }
        .navigationTitle(isNew ? "Basale chaque jour" : "Modifier")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") {
                    var saved = draft
                    saved.firstDay = Calendar.current.startOfDay(for: saved.firstDay)
                    if let index = store.settings.basalPrograms.firstIndex(where: { $0.id == saved.id }) {
                        store.settings.basalPrograms[index] = saved
                    } else {
                        store.settings.basalPrograms.append(saved)
                    }
                    dismiss()
                }
                .disabled(draft.value < 0)
            }
        }
    }

    /// Débit du profil au début de la basale programmée, pour comparer.
    private var programmedRate: Double? {
        guard !store.settings.basalProfile.isEmpty,
              let date = Calendar.current.date(bySettingHour: draft.startMinutes / 60, minute: draft.startMinutes % 60, second: 0, of: .now) else {
            return nil
        }
        return BasalSchedule.programmedRate(at: date, profile: store.settings.basalProfile)
    }

    private func durationLabel(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(String(format: "%02d", rest))"
    }

    private func leadLabel(_ lead: Int?) -> String {
        switch lead {
        case nil: "Aucun"
        case 0: "À l'heure du début"
        case let minutes?: minutes < 60 ? "\(minutes) min avant" : (minutes % 60 == 0 ? "\(minutes / 60) h avant" : "\(minutes / 60) h \(minutes % 60) avant")
        }
    }
}

/// Rappels des basales programmées : notifications datées pour les deux prochaines semaines,
/// recalculées à chaque ouverture de l'app et à chaque modification (iOS en garde 64 au plus).
enum BasalReminders {
    private static let prefix = "glucoprot.basal."

    static func schedule(_ programs: [BasalProgram], now: Date = .now) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)

        let withReminder = programs.filter { $0.isActive && $0.reminderLead != nil }
        guard !withReminder.isEmpty else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])

        let window = DateInterval(start: now, duration: 14 * 24 * 3600)
        for program in withReminder {
            for occurrence in program.occurrences(in: window) {
                let fireDate = occurrence.override.start.addingTimeInterval(-Double(program.reminderLead ?? 0) * 60)
                guard fireDate > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Basale à \(program.rateText) à \(timeLabel(program.startMinutes))"
                content.body = "Programme une basale temporaire à \(program.rateText) pendant \(program.durationMinutes / 60) h\(program.durationMinutes % 60 == 0 ? "" : " \(program.durationMinutes % 60)") sur ta pompe ou dans Loop (\(program.hoursText))."
                content.sound = .default
                let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                let request = UNNotificationRequest(
                    identifier: "\(prefix)\(occurrence.id)",
                    content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                )
                try? await center.add(request)
            }
        }
    }
}
