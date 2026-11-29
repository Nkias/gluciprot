import SwiftUI
import Observation

/// Réglages thérapeutiques : quand Loop est là, Loop est la seule source. Gluciprote recopie les réglages de Loop
/// (basale, ratio, sensibilité, cible, sécurités, durée d'action) et n'envoie rien, ni à Loop ni à la pompe : ils se
/// modifient dans les réglages de Loop. Un réglage que Loop n'a pas garde la valeur de Gluciprote, et une alerte
/// demande de le compléter dans Loop. Sans Loop, Gluciprote utilise ses propres réglages.
@MainActor
@Observable
final class LoopTherapySync {
    struct Issue: Identifiable, Hashable {
        let id: String
        let label: String
    }

    /// Réglages à compléter dans Loop.
    private(set) var issues: [Issue] = []
    /// Toujours nil depuis que rien n'est envoyé à Loop ; gardé pour les écrans qui l'affichent.
    private(set) var error: String?
    private(set) var lastSync: Date?

    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var syncing = false

    /// Après une modification des réglages (dans Loop ou ici) : on attend la fin de la saisie.
    func scheduleSync(store: Store, bridge: GlucoprotLoopBridge) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await sync(store: store, bridge: bridge)
        }
    }

    /// Recopie les réglages de Loop dans Gluciprote. Sens unique : rien ne part vers Loop ni vers la pompe.
    func sync(store: Store, bridge: GlucoprotLoopBridge) async {
        guard store.settings.tracksGlucose, !syncing else { return }
        syncing = true
        defer { syncing = false }

        let inLoop = bridge.therapy()
        var settings = store.settings
        Self.adopt(inLoop, into: &settings)
        // Écrit seulement s'il y a un écart : chaque écriture relance une synchronisation.
        if settings != store.settings { store.settings = settings }
        error = nil
        lastSync = .now
        issues = Self.missing(inLoop)
    }

    /// Met dans les réglages de Gluciprote tout ce que Loop a. Ce que Loop n'a pas reste tel quel.
    nonisolated static func adopt(_ loop: LoopTherapy, into settings: inout Settings) {
        let fromMgdl = settings.glucoseUnit.fromMgdl
        /// Écart négligeable (arrondis de conversion) : la valeur n'est pas réécrite.
        func take(_ value: Double?, _ target: WritableKeyPath<Settings, Double?>, scale: Double, precision: Double) {
            guard let value else { return }
            let new = value * scale
            if let old = settings[keyPath: target], abs(old - new) < precision * scale { return }
            settings[keyPath: target] = new
        }
        take(loop.maxBolus, \.maxBolus, scale: 1, precision: 0.005)
        take(loop.maxBasalRate, \.maxBasalRate, scale: 1, precision: 0.005)
        take(loop.suspendThreshold, \.suspendThreshold, scale: fromMgdl, precision: 0.5)
        take(loop.preMealTarget, \.preMealTarget, scale: fromMgdl, precision: 0.5)
        take(loop.workoutTarget, \.workoutTarget, scale: fromMgdl, precision: 0.5)
        if let model = loop.insulinModel.flatMap(InsulinModel.init(rawValue:)), settings.insulinModel != model {
            settings.insulinModel = model
        }
        // Durée d'action : l'historique daté de Loop (Réglages › Durée d'action de l'insuline). Chaque dose garde
        // la durée de son injection.
        if let actions = loop.insulinActions, !actions.isEmpty {
            if settings.insulinActions != actions { settings.insulinActions = actions }
            let hours = settings.insulinCurve(at: .now).actionDuration / 3600
            if settings.insulinDurationHours != hours { settings.insulinDurationHours = hours }
        }
        // Ratio : toutes les plages de Loop (minuit, puis les suivantes), heures ramenées à la demi-heure.
        if let items = loop.carbRatios, let first = items.first {
            let mine = LoopTherapy(settings: settings).carbRatios ?? []
            let same = mine.count == items.count && zip(mine, items).allSatisfy {
                $0.startMinutes == $1.startMinutes / 30 * 30 && abs($0.gramsPerUnit - $1.gramsPerUnit) < 0.05
            }
            if !same {
                settings.carbRatio = first.gramsPerUnit
                settings.carbRatioSegments = items.dropFirst().map {
                    CarbRatioSegment(startMinutes: $0.startMinutes / 30 * 30, grams: $0.gramsPerUnit)
                }
            }
        }
        if let value = loop.sensitivity, abs(settings.sensitivity - value * fromMgdl) >= 0.5 * fromMgdl {
            settings.sensitivity = value * fromMgdl
        }
        if let value = loop.target, abs(settings.targetGlucose - value * fromMgdl) >= 0.5 * fromMgdl {
            settings.targetGlucose = value * fromMgdl
        }
        // Basale : le programme de Loop devient le profil, tel quel. Les basales programmées chaque jour de
        // Gluciprote sont coupées : avec Loop, une basale par plage horaire se saisit dans le programme de Loop.
        if !loop.basal.isEmpty {
            let mine = settings.basalProfile.sorted { $0.startMinutes < $1.startMinutes }
            let same = mine.count == loop.basal.count && zip(mine, loop.basal).allSatisfy {
                $0.startMinutes == $1.startMinutes && abs($0.unitsPerHour - $1.unitsPerHour) < 0.005
            }
            if !same {
                settings.basalProfile = loop.basal.map { BasalSegment(startMinutes: $0.startMinutes, unitsPerHour: $0.unitsPerHour) }
            }
            for index in settings.basalPrograms.indices where settings.basalPrograms[index].isActive {
                settings.basalPrograms[index].isActive = false
            }
        }
    }

    /// Réglages que Loop n'a pas : à compléter dans Loop.
    nonisolated static func missing(_ loop: LoopTherapy) -> [Issue] {
        var result: [Issue] = []
        if loop.basal.isEmpty { result.append(Issue(id: "basal", label: "basale")) }
        if loop.maxBolus == nil { result.append(Issue(id: "maxBolus", label: "bolus maximal")) }
        if loop.maxBasalRate == nil { result.append(Issue(id: "maxBasal", label: "débit maximal")) }
        if loop.suspendThreshold == nil { result.append(Issue(id: "suspend", label: "seuil de sécurité")) }
        if loop.insulinModel == nil { result.append(Issue(id: "model", label: "modèle d'insuline")) }
        return result
    }
}

extension LoopTherapy {
    /// Réglages de Gluciprote au format de Loop (mg/dL) : pour les comparer à ceux de Loop et vérifier ses limites.
    init(settings: Settings) {
        self.init()
        let toMgdl = 1 / settings.glucoseUnit.fromMgdl
        // Heures ramenées à la demi-heure, comme la basale.
        carbRatios = settings.carbRatioSchedule.map {
            RatioItem(startMinutes: $0.startMinutes / 30 * 30, gramsPerUnit: $0.grams)
        }
        sensitivity = settings.sensitivity * toMgdl
        target = settings.targetGlucose * toMgdl
        preMealTarget = settings.preMealTarget.map { $0 * toMgdl }
        workoutTarget = settings.workoutTarget.map { $0 * toMgdl }
        suspendThreshold = settings.suspendThreshold.map { $0 * toMgdl }
        maxBolus = settings.maxBolus
        maxBasalRate = settings.maxBasalRate
        insulinModel = settings.insulinModel?.rawValue
        basal = Self.basalItems(settings)
    }

    /// Programme de 24 h : le profil, remplacé par les basales programmées chaque jour aux heures où elles
    /// s'appliquent (la dernière de la liste l'emporte, comme dans Journée). Les heures sont ramenées à la
    /// demi-heure, que les pompes exigent. Un « pas cette fois » n'est pas transmis : Loop n'a pas d'exception.
    static func basalItems(_ settings: Settings) -> [BasalItem] {
        let profile = settings.basalProfile.sorted { $0.startMinutes < $1.startMinutes }
        guard !profile.isEmpty else { return [] }
        let programs = settings.basalPrograms.filter { $0.isActive && $0.durationMinutes > 0 }
        func rate(at minute: Int) -> Double {
            let programmed = (profile.last { $0.startMinutes <= minute } ?? profile.last!).unitsPerHour
            let program = programs.last { ((minute - $0.startMinutes) % 1440 + 1440) % 1440 < $0.durationMinutes }
            guard let program else { return programmed }
            return program.rateMode == .percent ? programmed * program.value / 100 : program.value
        }
        var items: [BasalItem] = []
        for minute in stride(from: 0, to: 1440, by: 30) {
            // Valeur au milieu de la demi-heure : une basale qui commence à 23 h 15 compte dès 23 h.
            let value = (rate(at: minute) * 100).rounded() / 100
            let middle = (rate(at: minute + 15) * 100).rounded() / 100
            let chosen = middle != value ? middle : value
            if items.last?.unitsPerHour != chosen {
                items.append(BasalItem(startMinutes: minute, unitsPerHour: chosen))
            }
        }
        return items
    }
}

/// Sécurités des réglages de Loop (LoopKit, Guardrail+Settings.swift), reproduites à l'identique :
/// hors des limites absolues, la valeur est refusée ; hors des valeurs recommandées, un avertissement s'affiche.
enum LoopGuardrails {
    enum Field: Hashable {
        case carbRatio, sensitivity, target, preMeal, workout, suspend, maxBolus, maxBasal, basal
    }

    enum Level { case refused, warning }

    struct Finding: Identifiable, Hashable {
        let field: Field
        let level: Level
        let message: String
        var id: Field { field }
    }

    static func check(_ settings: Settings) -> [Finding] {
        let therapy = LoopTherapy(settings: settings)
        let unit = settings.glucoseUnit
        func glucose(_ mgdl: Double) -> String { "\((mgdl * unit.fromMgdl).fr(unit.fractionDigits)) \(unit.label)" }
        func units(_ suffix: String) -> (Double) -> String { { "\($0.fr(2)) \(suffix)" } }
        let ratio: (Double) -> String = { "\($0.fr(1)) g" }
        let sensitivity: (Double) -> String = { "\(glucose($0))/U" }

        var findings: [Finding] = []
        func evaluate(_ field: Field, _ value: Double?, _ absolute: ClosedRange<Double>, _ recommended: ClosedRange<Double>?, _ label: String, _ text: (Double) -> String) {
            guard let value else { return }
            if !absolute.contains(value) {
                findings.append(Finding(field: field, level: .refused, message: "\(label) : Loop accepte de \(text(absolute.lowerBound)) à \(text(absolute.upperBound))."))
            } else if let recommended, !recommended.contains(value) {
                findings.append(Finding(field: field, level: .warning, message: "\(label) inhabituel : Loop recommande de \(text(recommended.lowerBound)) à \(text(recommended.upperBound))."))
            }
        }

        let suspend = therapy.suspendThreshold
        let target = therapy.target ?? 100
        // Seuil de sécurité : jamais au-dessus d'une cible.
        let suspendMaximum = [110.9, therapy.target, therapy.preMealTarget, therapy.workoutTarget].compactMap { $0 }.min()!
        evaluate(.suspend, suspend, 66.1...max(66.1, suspendMaximum), 73.1...80.9, "Seuil de sécurité", glucose)
        evaluate(.target, therapy.target, max(86.1, suspend ?? 0)...180.5, 99.1...115.9, "Glycémie cible", glucose)
        let preMealMinimum = suspend ?? 66.1
        evaluate(.preMeal, therapy.preMealTarget, preMealMinimum...130, preMealMinimum...min(max(preMealMinimum, target), 130), "Cible avant repas", glucose)
        let workoutMinimum = max(86.1, suspend ?? 0)
        evaluate(.workout, therapy.workoutTarget, workoutMinimum...250, min(max(workoutMinimum, target), 180)...180, "Cible activité", glucose)
        evaluate(.sensitivity, therapy.sensitivity, 9.1...500.9, 15.1...399.9, "Sensibilité", sensitivity)
        let ratios = therapy.carbRatios ?? []
        for item in ratios {
            evaluate(.carbRatio, item.gramsPerUnit, 2...150, 4...28,
                     ratios.count > 1 ? "Ratio de \(timeLabel(item.startMinutes))" : "Ratio", ratio)
        }
        evaluate(.maxBolus, therapy.maxBolus, 0.05...30, 0.1...19.95, "Bolus maximal", units("U"))
        for item in therapy.basal {
            evaluate(.basal, item.unitsPerHour, 0...30, nil, "Basale de \(timeLabel(item.startMinutes))", units("U/h"))
        }
        // Débit maximal : au moins la basale la plus haute, au plus 70 ÷ le plus petit ratio (ou 6,4 × la basale), comme Loop.
        let ceiling = 70 / max(2, ratios.map(\.gramsPerUnit).min() ?? 2)
        if let highest = therapy.basal.map(\.unitsPerHour).max(), highest > 0 {
            let absolute = highest...max(ceiling, 6.4 * highest)
            let low = min(max(2.1 * highest, absolute.lowerBound), absolute.upperBound)
            let high = min(6.4 * highest, absolute.upperBound)
            evaluate(.maxBasal, therapy.maxBasalRate, absolute, low...max(low, high), "Débit maximal", units("U/h"))
        } else {
            evaluate(.maxBasal, therapy.maxBasalRate, 0.05...max(0.05, ceiling), nil, "Débit maximal", units("U/h"))
        }
        return findings
    }
}

/// Avertissement ou refus de Loop sous le réglage concerné.
struct GuardrailNote: View {
    let field: LoopGuardrails.Field
    let findings: [LoopGuardrails.Finding]

    var body: some View {
        ForEach(findings.filter { $0.field == field }) { finding in
            Label(finding.message, systemImage: finding.level == .refused ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(finding.level == .refused ? Theme.danger : .orange)
        }
    }
}

/// Alerte en haut des écrans Gluciprote dans Loop : réglage manquant ou refusé. Un toucher ouvre la page.
struct LoopTherapyBanner: View {
    let sync: LoopTherapySync
    @State private var showing = false

    var body: some View {
        if !sync.issues.isEmpty || sync.error != nil {
            Button {
                showing = true
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sync.error != nil ? "Loop n'a pas pu enregistrer tes réglages" : "Réglages à compléter dans Loop")
                            .font(.subheadline.bold())
                        Text(sync.error ?? sync.issues.map(\.label).joined(separator: ", ").capitalizedFirst)
                            .font(.caption)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                }
                .foregroundStyle(.white)
                .padding(12)
                .background(sync.error != nil ? Theme.danger : Color.orange, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showing) {
                NavigationStack {
                    SettingsPage(title: "Réglages Loop") { LoopTherapySection() }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("OK") { showing = false }
                            }
                        }
                }
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Tous les réglages thérapeutiques de Loop, modifiables ici et recopiés dans Loop.
struct LoopTherapySection: View {
    @Environment(Store.self) private var store
    @Environment(LoopTherapySync.self) private var sync: LoopTherapySync?
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        let unit = store.settings.glucoseUnit.label
        let basal = LoopTherapy.basalItems(store.settings)
        let findings = LoopGuardrails.check(store.settings)
        // Loop utilisé : ces réglages sont ceux de Loop, affichés en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)

        if owned {
            Section {
                LoopOwnedNote()
            } footer: {
                Text("Ces réglages sont ceux de Loop : Gluciprote les lit et ne les modifie pas. Loop est le seul à commander la pompe.")
            }
        }

        if let sync, !sync.issues.isEmpty || sync.error != nil {
            Section {
                if let error = sync.error {
                    Label(error, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(Theme.danger)
                }
                if !sync.issues.isEmpty {
                    Label("À compléter dans Loop : \(sync.issues.map(\.label).joined(separator: ", ")).", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }

        Section {
            Group {
            // Ratio par plages horaires : il se règle sur sa page, la même que dans la Configuration.
            NavigationLink {
                SettingsPage(title: "Ratio insuline / glucides") { RatioSection() }
            } label: {
                LabeledContent("Ratio", value: store.settings.hasCarbRatioPlages
                               ? store.settings.carbRatioScheduleText : "1 U / \(store.settings.carbRatio.fr()) g")
            }
            GuardrailNote(field: .carbRatio, findings: findings)
            NumberRow(title: "1 U fait baisser de", value: $store.settings.sensitivity, unit: unit)
            GuardrailNote(field: .sensitivity, findings: findings)
            NumberRow(title: "Glycémie cible", value: $store.settings.targetGlucose, unit: unit)
            GuardrailNote(field: .target, findings: findings)
            OptionalValueRow(title: "Cible avant repas", value: $store.settings.preMealTarget, unit: unit, placeholder: "aucune")
            GuardrailNote(field: .preMeal, findings: findings)
            OptionalValueRow(title: "Cible activité", value: $store.settings.workoutTarget, unit: unit, placeholder: "aucune")
            GuardrailNote(field: .workout, findings: findings)
            }
            .disabled(owned)
        } header: {
            Text("Bolus et cibles")
        } footer: {
            Text("Les cibles avant repas et activité sont facultatives : elles servent aux boutons du même nom dans Loop.")
        }

        Section {
            Group {
            OptionalValueRow(title: "Seuil de sécurité", value: $store.settings.suspendThreshold, unit: unit, placeholder: "à régler")
            GuardrailNote(field: .suspend, findings: findings)
            OptionalValueRow(title: "Bolus maximal", value: $store.settings.maxBolus, unit: "U", placeholder: "à régler")
            GuardrailNote(field: .maxBolus, findings: findings)
            OptionalValueRow(title: "Débit maximal", value: $store.settings.maxBasalRate, unit: "U/h", placeholder: "à régler")
            GuardrailNote(field: .maxBasal, findings: findings)
            Picker("Modèle d'insuline", selection: $store.settings.insulinModel) {
                Text("À choisir").tag(InsulinModel?.none)
                ForEach(InsulinModel.allCases) { Text($0.label).tag(Optional($0)) }
            }
            }
            .disabled(owned)
        } header: {
            Text("Sécurité")
        } footer: {
            Text("Seuil de sécurité : si ta glycémie est ou sera en dessous, Loop ne propose plus d'insuline. Bolus et débit maximaux : Loop refuse d'aller au-delà. Mêmes limites que Loop : en rouge, la valeur est hors limites ; en orange, elle est acceptée mais inhabituelle. À régler avec ton équipe médicale.")
        }

        Section {
            if basal.isEmpty {
                Text("Aucune basale saisie.")
                    .foregroundStyle(.orange)
            }
            ForEach(Array(basal.enumerated()), id: \.offset) { index, item in
                let end = index + 1 < basal.count ? basal[index + 1].startMinutes : 1440
                LabeledContent("\(timeLabel(item.startMinutes)) – \(timeLabel(end % 1440))", value: "\(item.unitsPerHour.fr(2)) U/h")
            }
            GuardrailNote(field: .basal, findings: findings)
            if !owned {
                NavigationLink("Profil de basale") { BasalProfileView() }
                NavigationLink("Basales programmées chaque jour") { BasalProgramsView() }
            }
        } header: {
            Text(owned ? "Basale de Loop" : "Basale")
        } footer: {
            Text(owned
                 ? "Le programme de basale de Loop, celui que suit la pompe. Il se modifie dans les réglages de Loop."
                 : "Ton profil, avec les basales programmées chaque jour aux heures où elles s'appliquent, arrondi à la demi-heure.")
        }

        if let sync {
            Section {
                LabeledContent("Relu dans Loop", value: sync.lastSync.map { $0.formatted(date: .omitted, time: .shortened) } ?? "pas encore")
            } footer: {
                Text("Gluciprote relit les réglages de Loop à chaque ouverture, toutes les 5 minutes et dès qu'ils changent dans Loop.")
            }
        }
    }
}

/// Nombre facultatif : vide tant qu'il n'est pas réglé.
private struct OptionalValueRow: View {
    let title: String
    @Binding var value: Double?
    let unit: String
    let placeholder: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, value: $value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
            Text(unit)
                .foregroundStyle(.secondary)
        }
    }
}
