import SwiftUI
import ActivityKit

struct SettingsView: View {
    /// Version installée, ex. « 3.14.9 (82) » : version, puis numéro de compilation (celui de Loop dans Loop).
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Vrai quand les réglages sont ouverts en feuille (v2) plutôt qu'en onglet (v1).
    @Environment(\.isPresented) private var isPresented
    /// Ouvert depuis le menu ☰ : la flèche de retour suffit, pas de « Fermer » en plus.
    @Environment(\.menuAction) private var menuAction
    @Environment(LibreService.self) private var libre
    @Environment(\.loopBridge) private var loop
    @Environment(HealthSync.self) private var health: HealthSync?

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $store.settings.tracksGlucose) {
                        Label("Suivi du diabète", systemImage: "drop.fill")
                    }
                    // Loop pilote une vraie pompe : son écran ne doit jamais disparaître.
                    .disabled(store.settings.tracksGlucose && loop?.pilotsRealPump == true)
                    if store.settings.tracksGlucose {
                        Picker("Type de diabète", selection: $store.settings.diabetesType) {
                            ForEach(DiabetesType.allCases) { Text($0.label).tag($0) }
                        }
                        // Loop pilote la pompe lui-même : rien à préciser.
                        if loop?.pilotsRealPump != true {
                            Picker("Pompe gérée par", selection: $store.settings.pumpManagedBy) {
                                ForEach(PumpManagement.allCases) { Text($0.label).tag($0) }
                            }
                        }
                        // Date de bascule vers Gluciprote : notée seule, corrigeable (rapport avant / après).
                        if let since = store.settings.gluciprotePumpSince {
                            DatePicker("Pompe pilotée par Gluciprote depuis",
                                       selection: Binding(get: { since }, set: { store.settings.gluciprotePumpSince = $0 }),
                                       in: ...Date.now, displayedComponents: .date)
                        }
                    }
                } footer: {
                    Text(store.settings.tracksGlucose
                         ? (loop?.pilotsRealPump == true
                            ? "Glycémie, bolus, basale et insuline sont suivis. Loop pilote la pompe : le suivi ne peut pas être coupé tant qu'elle est reliée."
                            : "Glycémie, bolus, basale et insuline sont suivis.")
                         : loop == nil
                            ? "Profil sans diabète : seuls les glucides, protéines et calories des repas sont suivis. Glycémie, bolus et insuline sont masqués ; tes données restent enregistrées."
                            : "Profil sans diabète : seuls les glucides, protéines et calories des repas sont suivis. Loop, la pompe, glycémie, bolus et insuline sont masqués ; tes données restent enregistrées.")
                }

                // Sans suivi du diabète, l'îlot affiche les briques sans glycémie (calories, protéines, pouls) : celui
                // de l'app seule, ou dans Loop son activité en direct ; la montre ancienne aussi, dans les deux apps.
                if !store.settings.tracksGlucose {
                    Section {
                        SettingsLink(title: "Dynamic Island", symbol: "capsule.portrait", color: Theme.protein, soft: Theme.proteinSoft,
                                     value: islandValue) {
                            SettingsPage(title: "Dynamic Island") { IslandSection() }
                        }
                        watchLink
                    }
                }

                // Même réglage que la ligne « Alertes » du menu ☰ et que le bouton des réglages de Loop (AlertsMuteStore).
                if let loop, !loop.alertsMuteChoices.isEmpty {
                    Section {
                        AlertsMuteSettingsSection(loop: loop)
                    } footer: {
                        Text("Le même interrupteur que « Alertes » dans le menu ☰ : coupées ici, elles le sont partout. Les alertes d'hypo sonnent toujours.")
                    }
                }

                Section("Mon profil") {
                    SettingsLink(title: "Taille, poids et calories", symbol: "figure", color: Theme.kcal, soft: Theme.kcalSoft,
                                 value: profileValue) {
                        WeightSettingsPage()
                    }
                }

                if store.settings.tracksGlucose {
                summarySection

                Section("Insuline") {
                    if let loop {
                        SettingsLink(title: "Loop", symbol: "circle.circle", color: Theme.accent, soft: Theme.accentSoft,
                                     value: loop.isPumpConfigured ? "Pompe connectée" : (loop.predictionWithoutPump ? "Sans pompe, sécurité levée" : "Sans pompe")) {
                            SettingsPage(title: "Loop") { LoopSection() }
                        }
                    } else {
                        // Mêmes réglages et mêmes sécurités que dans Loop, pour le calcul du bolus.
                        SettingsLink(title: "Sécurités", symbol: "shield.lefthalf.filled", color: Theme.danger, soft: Theme.dangerSoft,
                                     value: store.settings.maxBolus.map { "max \($0.fr(2)) U" } ?? "à régler") {
                            SettingsPage(title: "Réglages et sécurités") { LoopTherapySection() }
                        }
                    }
                    SettingsLink(title: "Basale", symbol: "chart.bar.xaxis", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: store.settings.basalProfile.isEmpty
                                    ? "Non saisie"
                                    : "\(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(1)) U / 24 h") {
                        BasalSettingsPage()
                    }
                    SettingsLink(title: "Ratio insuline / glucides", symbol: "divide", color: Theme.carbs, soft: Theme.carbsSoft,
                                 value: store.settings.hasCarbRatioPlages ? "\(store.settings.carbRatioSchedule.count) plages" : "\(store.settings.carbRatio.fr()) g") {
                        SettingsPage(title: "Ratio insuline / glucides") { RatioSection() }
                    }
                    SettingsLink(title: "Correction", symbol: "scope", color: Theme.accent, soft: Theme.accentSoft,
                                 value: "\(store.settings.targetGlucose.fr(store.settings.glucoseUnit.fractionDigits)) · \(store.settings.sensitivity.fr(store.settings.glucoseUnit.fractionDigits))") {
                        SettingsPage(title: "Correction") { CorrectionSection() }
                    }
                    SettingsLink(title: "Pompe", symbol: "cross.vial", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: "pas de \(store.settings.bolusStep.fr(3)) U") {
                        SettingsPage(title: "Pompe") { PumpSection() }
                    }
                }

                Section("Glycémie") {
                    SettingsLink(title: "Capteur FreeStyle Libre", symbol: "sensor.tag.radiowaves.forward", color: Theme.accent, soft: Theme.accentSoft,
                                 value: libreStatus) {
                        SettingsPage(title: "Capteur FreeStyle Libre") { LibreSection() }
                    }
                    SettingsLink(title: "Prévisions et alertes", symbol: "bell.badge", color: Theme.danger, soft: Theme.dangerSoft,
                                 value: store.settings.forecastAlerts ? "Activées" : "Coupées") {
                        SettingsPage(title: "Prévisions et alertes") { AlertsSection() }
                    }
                    // Dans Loop, l'îlot est celui de Loop : la page y règle « Mes îlots » et l'activité en direct de Loop.
                    SettingsLink(title: "Dynamic Island", symbol: "capsule.portrait", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: islandValue) {
                        SettingsPage(title: "Dynamic Island") { IslandSection() }
                    }
                    watchLink
                    SettingsLink(title: "Plage cible des graphiques", symbol: "arrow.up.and.down", color: Theme.good, soft: Theme.goodSoft,
                                 value: "\(store.settings.rangeLow.fr(store.settings.glucoseUnit.fractionDigits)) – \(store.settings.rangeHigh.fr(store.settings.glucoseUnit.fractionDigits))") {
                        SettingsPage(title: "Plage cible") { RangeSection() }
                    }
                }
                }

                Section("Alimentation") {
                    // Heures des repas : alerte du bolus (Loop) et « Prochain repas » de l'îlot.
                    SettingsLink(title: "Heures des repas", symbol: "clock", color: Theme.carbs, soft: Theme.carbsSoft,
                                 value: store.settings.mealTimes.isEmpty && store.settings.mealTimeRules.isEmpty ? "Auto" : "Réglées") {
                        SettingsPage(title: "Heures des repas") {
                            MealHoursSection(footer: loop != nil
                                             ? "L'alerte du bolus vise ces heures, et l'îlot annonce le prochain repas."
                                             : "Elles annoncent le prochain repas dans l'îlot.")
                        }
                    }
                    SettingsLink(title: "Protéines", symbol: "fork.knife", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: "\(store.settings.proteinGoal.fr(0)) g / jour") {
                        SettingsPage(title: "Protéines") { ProteinSection() }
                    }
                    SettingsLink(title: "Repères par jour", symbol: "checklist", color: Theme.good, soft: Theme.goodSoft,
                                 value: "7 repères") {
                        SettingsPage(title: "Repères par jour") { GuidesSection() }
                    }
                    SettingsLink(title: "Cholestérol", symbol: "heart.text.square", color: Theme.danger, soft: Theme.dangerSoft,
                                 value: store.settings.tracksCholesterol
                                    ? store.lipidResults.max(by: { $0.date < $1.date })?.resolvedLDL.map { "LDL \($0.fr(2)) g/L" } ?? "Suivi actif"
                                    : "Désactivé") {
                        SettingsPage(title: "Cholestérol") { CholesterolPage() }
                    }
                }

                Section {
                    SettingsLink(title: "Intelligence artificielle", symbol: "sparkles", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: "\(store.settings.aiProvider.shortName) · \(store.settings.plateModel.name(for: store.settings.aiProvider))") {
                        SettingsPage(title: "Intelligence artificielle") { AISection() }
                    }
                    // Module « Vaisselle de la maison » : son point de branchement dans la Configuration.
                    if AppModule.tableware.isConnected {
                        SettingsLink(title: "Vaisselle de la maison", symbol: "circle.circle", color: Theme.protein, soft: Theme.proteinSoft,
                                     value: { let n = TablewareStore.load().count; return n == 0 ? "Repère pour les photos" : "\(n) pièce\(n > 1 ? "s" : "")" }()) {
                            TablewareSettingsView()
                        }
                    }
                    SettingsLink(title: "Modules", symbol: "puzzlepiece.extension", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: "\(AppModule.allCases.filter(\.isConnected).count) sur \(AppModule.allCases.count) connectés") {
                        ModulesSettingsView()
                    }
                    SettingsLink(title: "Historique des réponses de l'IA", symbol: "clock.arrow.circlepath", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: "\(ClaudeHistory.shared.entries.count) réponse\(ClaudeHistory.shared.entries.count > 1 ? "s" : "")") {
                        ClaudeHistoryView()
                    }
                    SettingsLink(title: "Sauvegarde", symbol: "square.and.arrow.down", color: Theme.neutral, soft: Theme.neutralSoft,
                                 value: "Exporter, importer") {
                        BackupPage()
                    }
                    SettingsLink(title: "Notifications", symbol: "bell", color: Theme.warning, soft: Theme.warningSoft,
                                 value: notificationsStatus) {
                        SettingsPage(title: "Notifications") { NotificationsSection() }
                    }
                    if let health {
                        SettingsLink(title: "Santé", symbol: "heart.fill", color: Theme.danger, soft: Theme.dangerSoft,
                                     value: healthStatus(health)) {
                            SettingsPage(title: "Santé") { HealthSection(health: health) }
                        }
                    }
                    SettingsLink(title: "Apnée du sommeil (myAir)", symbol: "bed.double.fill", color: Theme.protein, soft: Theme.proteinSoft,
                                 value: myAirStatus) {
                        SettingsPage(title: "Apnée du sommeil") { MyAirSection() }
                    }
                } header: {
                    Text("Connexions et données")
                } footer: {
                    Text("Gluciprote est une aide au calcul et ne remplace pas un avis médical.")
                }

                Section {
                    LabeledContent("Version", value: Self.appVersion)
                }
            }
            .themedList()
            .navigationTitle("Configuration")
            .menuButton()
            .toolbar {
                if isPresented && menuAction == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Fermer") { dismiss() }
                    }
                }
            }
        }
    }

    /// Résumé des réglages du bolus, ou invitation à les valider.
    @ViewBuilder
    private var summarySection: some View {
        let settings = store.settings
        let digits = settings.glucoseUnit.fractionDigits
        Section {
            VStack(alignment: .leading, spacing: 12) {
                if settings.isConfigured {
                    Label("Réglages validés", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.heroAccent)
                } else {
                    Label("Réglages à vérifier", systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(Theme.warning)
                }
                HStack(alignment: .top) {
                    summaryValue("Ratio", settings.hasCarbRatioPlages ? "\(settings.carbRatioSchedule.count) plages" : "1 U / \(settings.carbRatio.fr()) g")
                    summaryValue("Cible", settings.targetGlucose.fr(digits))
                    summaryValue("Sensibilité", settings.sensitivity.fr(digits))
                }
                if !settings.isConfigured {
                    Button("Valider mes réglages") {
                        store.settings.isConfigured = true
                    }
                    .buttonStyle(SoftButtonStyle(filled: true))
                    // Accent foncé du mode clair : le texte blanc reste lisible sur la carte sombre.
                    .environment(\.colorScheme, .light)
                }
            }
            .padding(.vertical, 6)
            .heroRows()
        } footer: {
            if !settings.isConfigured {
                Text("Utilise les valeurs définies avec ton diabétologue, identiques à celles de ta pompe.")
            }
        }
    }

    private func summaryValue(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.heroMuted)
            Text(value)
                .font(.title3.bold())
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// « 75 kg · 1630 kcal », ou « À renseigner » sans taille ni poids.
    private var profileValue: String {
        guard let needs = store.settings.energyNeeds else { return "À renseigner" }
        return "\(store.settings.weightKg.fr(0)) kg · \(needs.goal.fr(0)) kcal"
    }

    /// Valeur de la ligne « Notifications » : activées si au moins un des réglages proposés l'est.
    private var notificationsStatus: String {
        let hasVitals = !HealthVitals.shared.present(settings: store.settings).isEmpty
        return store.settings.monthlyReview || (hasVitals && store.settings.healthAlerts) ? "Activées" : "Coupées"
    }

    private func healthStatus(_ health: HealthSync) -> String {
        guard store.settings.writeEnabled else { return store.settings.readEnabled ? "Lecture" : "Désactivé" }
        if case .readOnly = health.role { return "Lecture seule" }
        return health.access == .denied ? "Accès refusé" : "Écriture"
    }

    private var myAirStatus: String {
        let myAir = MyAirService.shared
        guard myAir.isEnabled else { return "Désactivé" }
        switch myAir.status {
        case .notConnected: return "Non connecté"
        case .working: return "Connexion…"
        case .needsCode: return "Code à saisir"
        case .connected: return "Connecté"
        case .failed: return "Erreur"
        }
    }

    /// Configuration › Apple Watch (ancienne) : l'événement du calendrier « Gluciprote montre ».
    private var watchLink: some View {
        SettingsLink(title: "Apple Watch (ancienne)", symbol: "applewatch", color: Theme.danger, soft: Theme.dangerSoft,
                     value: store.settings.watchCalendarEnabled ? "Activée" : "Coupée") {
            SettingsPage(title: "Apple Watch (ancienne)") { WatchCalendarSection() }
        }
    }

    /// Valeur de la ligne « Dynamic Island » : dans Loop, le réglage de l'activité en direct de Loop.
    private var islandValue: String {
        if let loop { return loop.liveActivityEnabled ? (store.settings.tracksGlucose ? "Par Loop" : "Activé") : "Coupé" }
        return store.settings.islandEnabled ? "Activé" : "Coupé"
    }

    private var libreStatus: String {
        switch libre.status {
        case .notConfigured: "Non connecté"
        case .idle: "En attente"
        case .syncing: "Connexion…"
        case .connected: "Connecté"
        case .failed: "Erreur"
        }
    }
}

/// Ligne d'une famille de réglages : icône colorée, intitulé, valeur actuelle, puis sa page.
struct SettingsLink<Destination: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let soft: Color
    let value: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            SettingsRow(title: title, symbol: symbol, color: color, soft: soft, value: value)
        }
    }
}

/// Contenu d'une ligne de réglages : pastille colorée, titre et valeur (aussi la liste de l'onglet Autre).
struct SettingsRow: View {
    let title: String
    let symbol: String
    let color: Color
    let soft: Color
    let value: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.bold())
                .foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(soft, in: RoundedRectangle(cornerRadius: 11))
            Text(title)
                .font(.body.weight(.semibold))
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

/// Page d'une famille de réglages, avec le bouton « OK » qui ferme le pavé numérique.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var keyboardVisible = false

    var body: some View {
        Form { content() }
            .themedList()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // Le pavé numérique n'a pas de touche « OK » et recouvre la barre d'onglets.
            // Le bouton va dans la barre de navigation : la barre au-dessus du clavier
            // ne s'affiche pas de façon fiable dans un TabView.
            .scrollDismissesKeyboard(.interactively)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
            .toolbar {
                if keyboardVisible {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("OK") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .bold()
                    }
                }
            }
    }
}


// MARK: - Pages des réglages (sections de la v2, inchangées)

private struct BasalSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        // Loop utilisé : la basale est celle de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Section {
            NavigationLink {
                BasalProfileView()
            } label: {
                LabeledContent(
                    "Profil de basale",
                    value: store.settings.basalProfile.isEmpty
                        ? "Non saisi"
                        : "\(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(2)) U / 24 h"
                )
            }
            if owned {
                LoopOwnedNote()
            } else {
                NavigationLink {
                    BasalProgramsView()
                } label: {
                    LabeledContent(
                        "Basales programmées chaque jour",
                        value: store.settings.basalPrograms.filter(\.isActive).isEmpty ? "Aucune" : "\(store.settings.basalPrograms.filter(\.isActive).count)"
                    )
                }
            }
            TextField("ex. 0,8 U/h ou 18 U par jour", text: $store.settings.basalReminder)
        } header: {
            Text(owned ? "Basale de Loop" : "Basale")
        } footer: {
            Text(owned ? "Le profil est le programme de basale de Loop, celui que suit la pompe : il se modifie dans les réglages de Loop. Il ajoute la basale aux graphiques et au total d'insuline. Le texte libre est un rappel affiché en petit sous la glycémie, en haut de l'écran Repas." : "Le profil ajoute la basale aux graphiques et au total d'insuline ; les basales temporaires et les suspensions se saisissent dans Journée. Le texte libre est un rappel affiché en petit sous la glycémie, en haut de l'écran Repas.")
        }
    }
}

struct RatioSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        // Loop utilisé : le ratio est celui de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Section {
            Group {
            NumberRow(title: store.settings.carbRatioSegments.isEmpty ? "1 U couvre" : "Dès 0 h, 1 U couvre",
                      value: $store.settings.carbRatio, unit: "g")
            ForEach($store.settings.carbRatioSegments) { $segment in
                HStack {
                    Text("Dès")
                    // Menu sans bordure, pas un Picker : un Picker capte le toucher de toute la ligne,
                    // et la case des grammes devenait impossible à modifier.
                    Menu {
                        Picker("Début", selection: $segment.startMinutes) {
                            // Heures libres, plus la sienne : deux plages ne peuvent pas commencer à la même heure.
                            let taken = Set(store.settings.carbRatioSegments.filter { $0.id != segment.id }.map(\.startMinutes))
                            ForEach(Array(stride(from: 30, to: 24 * 60, by: 30)).filter { !taken.contains($0) }, id: \.self) {
                                Text(timeLabel($0)).tag($0)
                            }
                        }
                    } label: {
                        Text(timeLabel(segment.startMinutes))
                            .fixedSize()
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    TextField("0", value: $segment.grams, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("g").foregroundStyle(.secondary)
                }
            }
            .onDelete { store.settings.carbRatioSegments.remove(atOffsets: $0) }
            .deleteDisabled(owned)
            if !owned {
                Button {
                    addSegment()
                } label: {
                    Label("Ajouter une plage", systemImage: "plus.circle")
                }
                .disabled(store.settings.carbRatioSegments.count >= 47)
            }
            }
            .disabled(owned)
            if owned { LoopOwnedNote() }
            GuardrailNote(field: .carbRatio, findings: LoopGuardrails.check(store.settings))
        } header: {
            Text("Ratio insuline / glucides")
        } footer: {
            Text("Grammes de glucides couverts par 1 U. Exemple : avec 10, un repas de 60 g donne 6 U. Chaque ratio s'applique jusqu'à la plage suivante, d'après l'heure où le repas est saisi (comme dans Loop). Avec Loop, ce sont les plages de Loop : elles se modifient dans ses réglages. Sans Loop, glisse vers la gauche pour supprimer une plage.")
        }
        .onChange(of: store.settings.carbRatioSegments.map(\.startMinutes)) { normalize() }
    }

    /// Nouvelle plage à la première heure libre après la dernière, avec le même ratio : il reste à saisir l'heure et
    /// la valeur.
    private func addSegment() {
        let settings = store.settings
        let last = settings.carbRatioSchedule.last ?? CarbRatioSegment(startMinutes: 0, grams: settings.carbRatio)
        let taken = Set(settings.carbRatioSegments.map(\.startMinutes))
        guard let start = stride(from: last.startMinutes + 60, to: 24 * 60, by: 30).first(where: { !taken.contains($0) })
                ?? stride(from: 30, to: 24 * 60, by: 30).first(where: { !taken.contains($0) }) else { return }
        store.settings.carbRatioSegments.append(CarbRatioSegment(startMinutes: start, grams: last.grams))
    }

    /// Plages triées, une seule par heure de début (la première saisie est gardée).
    private func normalize() {
        var seen = Set<Int>()
        let sorted = store.settings.carbRatioSegments
            .sorted { $0.startMinutes < $1.startMinutes }
            .filter { $0.startMinutes > 0 && seen.insert($0.startMinutes).inserted }
        if sorted != store.settings.carbRatioSegments { store.settings.carbRatioSegments = sorted }
    }
}

private struct CorrectionSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop

    var body: some View {
        @Bindable var store = store
        let unit = store.settings.glucoseUnit.label
        // Loop utilisé : cible et sensibilité sont celles de Loop, en lecture seule.
        let owned = LoopPresence.isUsed(inLoop: loop != nil)
        Section {
            Picker("Unité", selection: Binding(
                get: { store.settings.glucoseUnit },
                set: { store.settings.setGlucoseUnit($0) }
            )) {
                ForEach(GlucoseUnit.allCases) { unit in
                    Text(unit.label).tag(unit)
                }
            }
            Group {
                NumberRow(title: "Glycémie cible", value: $store.settings.targetGlucose, unit: unit)
                NumberRow(title: "1 U fait baisser de", value: $store.settings.sensitivity, unit: unit)
            }
            .disabled(owned)
            if owned { LoopOwnedNote() }
        } header: {
            Text("Correction")
        } footer: {
            Text("Correction = (glycémie − cible) ÷ sensibilité. Sous la cible, elle est négative et réduit le bolus repas.")
        }
    }
}

private struct RangeSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        let unit = store.settings.glucoseUnit.label
        Section {
            NumberRow(title: "Bas de la plage", value: $store.settings.rangeLow, unit: unit)
            NumberRow(title: "Haut de la plage", value: $store.settings.rangeHigh, unit: unit)
        } header: {
            Text("Plage cible des graphiques")
        } footer: {
            Text("Zone verte des graphiques de glycémie de l'onglet Suivi (par défaut 70 à 180 mg/dL). Le temps passé dans la plage est calculé avec ces valeurs.")
        }
    }
}

private struct PumpSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    private let steps: [Double] = [0.01, 0.025, 0.05, 0.1, 0.5, 1]

    /// Gluciprote dans Loop, ou Gluciprote seule sur l'iPhone où Loop tourne (signe de vie de moins de 24 h) :
    /// la durée d'action vient de l'historique daté de Loop (`LoopTherapySync.adopt`).
    private var followsLoop: Bool {
        loop != nil || HealthSync.inLoopHeartbeat.map { Date.now.timeIntervalSince($0) < 86_400 } == true
    }


    var body: some View {
        @Bindable var store = store
        Section {
            Picker("Incrément du bolus", selection: $store.settings.bolusStep) {
                ForEach(steps, id: \.self) { step in
                    Text("\(step.fr(3)) U").tag(step)
                }
            }
        } header: {
            Text("Pompe")
        } footer: {
            Text("Le bolus proposé est arrondi à cet incrément, vers le bas.")
        }

        Section {
            if followsLoop {
                LabeledContent("Durée d'action", value: Settings.hoursText(store.settings.insulinDurationHours))
            } else {
                // Chaque changement est daté : il vaut pour les bolus faits à partir de maintenant.
                Picker("Durée d'action", selection: Binding(
                    get: { store.settings.insulinDurationHours },
                    set: { store.settings.setInsulinDuration(hours: $0) })) {
                    ForEach(Array(stride(from: 3.0, through: 8, by: 0.5)), id: \.self) { hours in
                        Text(Settings.hoursText(hours)).tag(hours)
                    }
                }
            }
            ForEach(Array(store.settings.insulinActions.reversed().enumerated()), id: \.offset) { _, entry in
                LabeledContent(entry.date == .distantPast ? "Au début" : entry.date.formatted(date: .numeric, time: .shortened),
                               value: Settings.hoursText(entry.durationMinutes / 60))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Insuline active")
        } footer: {
            if followsLoop {
                Text("C'est le réglage de Loop, le même partout : Loop, Gluciprote, prévisions et doses automatiques.\nIl se change dans les réglages de Loop › Durée d'action de l'insuline.\nChaque bolus garde la durée en vigueur quand il a été fait.")
            } else {
                Text("Durée pendant laquelle un bolus agit encore : elle dépend de l'insuline prescrite.\nUn changement vaut pour les bolus faits à partir de maintenant ; les précédents gardent leur durée.")
            }
        }
    }
}

/// Configuration › Notifications : bilan mensuel et, seulement si une montre alimente Santé, alertes santé.
private struct NotificationsSection: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Bilan mensuel", isOn: $store.settings.monthlyReview)
        } footer: {
            Text("Le 1er du mois à 10 h, une notification ouvre ton bilan du mois écoulé.")
        }

        // Sans mesure de la montre dans Santé, rien à surveiller : le réglage n'existe pas.
        if !HealthVitals.shared.present(settings: store.settings).isEmpty {
            Section {
                Toggle("Alertes santé", isOn: $store.settings.healthAlerts)
                    .onChange(of: store.settings.healthAlerts) { _, enabled in
                        if enabled { Task { await monitor.requestAuthorization() } }
                    }
            } footer: {
                Text("Cœur au repos inhabituel, oxygène bas la nuit ou événement signalé par la montre : une notification au plus par jour. Ce sont des informations, jamais des consignes de soin.")
            }
        }
    }
}

/// Configuration › Santé.
private struct HealthSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let health: HealthSync

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Écrire dans Santé", isOn: $store.settings.writeEnabled)
                .onChange(of: store.settings.writeEnabled) { _, enabled in
                    guard enabled else { return }
                    Task {
                        await health.requestAuthorization()
                        await health.run(store: store, loop: loop)
                    }
                }
            if store.settings.writeEnabled {
                switch health.role {
                case .writer:
                    LabeledContent("Rôle", value: "Écrivain")
                case .readOnly(let reason):
                    LabeledContent("Rôle", value: "Lecture seule")
                    // Ce qu'il faut faire sur ce téléphone : l'écriture se règle dans Gluciprote de Loop.
                    Text(reason).font(.caption).foregroundStyle(Theme.muted)
                }
                LabeledContent("Accès", value: accessText)
                // Le poids (3.15) se demande à part : les autres écritures continuent en attendant.
                if health.access == .notDetermined || health.weightAccessNotDetermined {
                    Button("Autoriser l'accès à Santé") {
                        Task {
                            await health.requestAuthorization()
                            await health.run(store: store, loop: loop)
                        }
                    }
                } else if health.access == .denied || health.access == .partial {
                    // iOS ne repose pas la question : l'accès se rouvre dans les réglages de Santé.
                    Text("À autoriser dans Réglages › Santé › Accès et appareils › Gluciprote.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                if let lastRun = health.lastRun {
                    LabeledContent("Dernier passage", value: lastRun.formatted(date: .abbreviated, time: .shortened))
                }
                if health.deferredCount > 0 {
                    LabeledContent("Modifications en attente", value: "\(health.deferredCount)")
                }
                if health.deletionsSuspended {
                    Label(HealthSync.deletionsSuspendedMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
                if let error = health.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
            }
        } header: {
            Text("Écriture")
        } footer: {
            Text("Glucides, protéines, lipides et calories des repas, bolus, basales, glycémies et pesées partent dans Santé, tout l'historique compris. Ce qui y est déjà (écrit par Loop ou une autre app) n'est pas écrit une deuxième fois. Une modification ou une suppression dans Gluciprote est reportée dans Santé.")
        }

        if store.settings.writeEnabled && health.foreignGlucoseDetected {
            Section {
                Label("Une autre app écrit déjà des glycémies dans Santé. Gluciprote n'y écrit plus les siennes, pour qu'elles ne soient pas comptées deux fois.", systemImage: "drop.triangle.fill")
                    .foregroundStyle(Theme.warning)
            } header: {
                Text("Glycémies")
            }
        }

        Section {
            Toggle("Lire l'activité", isOn: $store.settings.readEnabled)
                .onChange(of: store.settings.readEnabled) { _, enabled in
                    if enabled {
                        Task {
                            await health.requestAuthorization()
                            await HealthVitals.shared.refresh(settings: store.settings)
                        }
                    }
                }
        } header: {
            Text("Lecture")
        } footer: {
            Text("Entraînements, pas, énergie active et, si une montre ou un appareil les enregistre, cœur, sommeil, oxygène, respiration, température et tension, pour les analyses. Santé ne dit pas si la lecture est autorisée : si rien n'apparaît, vérifie dans Réglages › Santé › Accès et appareils.")
        }
        .task { health.refreshStatus(loop: loop) }
    }

    private var accessText: String {
        switch health.access {
        case .unavailable: "Santé indisponible sur cet appareil"
        case .notDetermined: "Non demandé"
        case .denied: "Accès refusé"
        case .partial: "Accès refusé en partie"
        case .authorized: "Autorisé"
        }
    }
}

/// Configuration › Prévisions et alertes.
private struct AlertsSection: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor
    @Environment(\.loopBridge) private var loop

    private func preBolus(_ moment: MealMoment) -> Binding<Bool> {
        Binding(get: { store.settings.preBolusMoments.contains(moment) },
                set: { on in
                    store.settings.preBolusMoments.removeAll { $0 == moment }
                    if on { store.settings.preBolusMoments.append(moment) }
                })
    }

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Alertes de prévision", isOn: $store.settings.forecastAlerts)
                .onChange(of: store.settings.forecastAlerts) { _, enabled in
                    if enabled { Task { await monitor.requestAuthorization() } }
                }
            Toggle("Son des alarmes d'hyper", isOn: $store.settings.hyperAlarms)
            Toggle("Son des alarmes d'hypo la nuit (0 h – 6 h)", isOn: $store.settings.nightHypoAlarms)
            Button("Tester une alerte") {
                Task { await monitor.sendTest() }
            }
            if let lastCheck = monitor.lastCheck {
                LabeledContent("Dernière vérification", value: lastCheck.formatted(date: .omitted, time: .shortened))
            }
        } footer: {
            Text("Gluciprote prévoit les 3 prochaines heures (capteur, glucides en cours, insuline active) et prévient, avec un son, une vibration et un bandeau, s'il voit venir une hypo (sous \(store.settings.formatGlucose(store.settings.glucoseUnit.hypoThreshold))), une hyper (au-dessus de \(store.settings.formatGlucose(250 * store.settings.glucoseUnit.fromMgdl))), ou une glycémie qui monte ou descend anormalement vite. Une même alerte ne revient pas avant une heure.\n\nL'alerte reste affichée, seul le son est coupé. Les alarmes de Libre et de Loop ne sont pas concernées. Une glycémie mesurée sous 55 sonne toujours.")
        }

        if loop != nil {
            Section {
                ForEach([MealMoment.breakfast, .lunch, .dinner]) { moment in
                    Toggle(moment.title, isOn: preBolus(moment))
                }
            } header: {
                Text("Heure du bolus (boucle ouverte)")
            } footer: {
                Text("À partir de 30 min avant l'heure du repas, ta glycémie est vérifiée toutes les 5 min, et l'alerte part au bon moment : 30 min avant si elle est haute, plus près du repas si elle est normale, au moment du repas si elle est sous 90 ou baisse. Elle donne la dose, sur ton repas préparé ou tes glucides habituels. Si elle n'a pas pu partir (Loop fermé), un rappel sonne à l'heure du repas. Jamais entre 0 h et 6 h. Heures : Configuration › Heures des repas.")
            }
        }

        Section {
            Label("App ouverte : vérification toutes les 5 minutes.", systemImage: "iphone")
            Label("App fermée : iOS réveille Gluciprote environ toutes les 2 h, plus rarement si la batterie est faible ou si l'app n'a pas servi depuis longtemps.", systemImage: "moon.zzz")
            Label("Les alarmes du capteur FreeStyle Libre restent la référence : garde-les activées.", systemImage: "exclamationmark.shield")
        } header: {
            Text("À savoir")
        }
        .font(.subheadline)
    }
}

/// Configuration › Dynamic Island.
private struct IslandSection: View {
    @Environment(Store.self) private var store
    @Environment(AlertMonitor.self) private var monitor
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.loopBridge) private var loop

    /// Loop actif sur ce téléphone : l'îlot est celui de Loop, Gluciprote n'affiche pas le sien.
    private var inLoop: Bool { NotificationRole.current == .bannersOnly }

    /// Résultat du dernier « Voir un aperçu » : nil tant qu'il n'a pas été touché.
    @State private var previewStarted: Bool?
    /// Feuille « Ajouter un îlot ».
    @State private var adding = false
    /// Dans Loop : copie du réglage de l'activité en direct de Loop (le connecteur n'est pas observable).
    @State private var loopIslandOn = false

    var body: some View {
        @Bindable var store = store
        if let loop {
            // Gluciprote dans Loop : l'îlot est l'activité en direct de Loop, qui affiche l'îlot choisi ici.
            loopSection(loop)
            layoutsSection
        } else {
            if store.settings.tracksGlucose {
                settingsSections
            } else {
                caloriesSection
            }
            // Sur l'iPhone de Loop aussi : « Mes îlots » est partagé, l'îlot de Loop affiche celui choisi ici.
            layoutsSection
            previewSection
        }
    }

    /// Gluciprote dans Loop : interrupteur de l'activité en direct de Loop et rythme de mise à jour.
    @ViewBuilder
    private func loopSection(_ loop: GlucoprotLoopBridge) -> some View {
        Section {
            Toggle("Dynamic Island", isOn: Binding {
                loopIslandOn
            } set: { enabled in
                loopIslandOn = enabled
                loop.liveActivityEnabled = enabled
            })
            Label("L'îlot est affiché par Loop : il se met à jour toutes les 5 min.", systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline)
            if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("Les activités en direct sont coupées pour Loop", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        } footer: {
            Text(store.settings.tracksGlucose
                 ? "Même réglage que Loop › Paramètres › Gestion des alertes › Activité en direct, où se règlent aussi la courbe et la ligne du bas."
                 : "Sans suivi du diabète, l'îlot montre l'îlot choisi dans « Mes îlots » (calories, protéines, pouls), sans glycémie ni courbe.")
        }
        .onAppear { loopIslandOn = loop.liveActivityEnabled }
    }

    /// « Mes îlots » : îlots proposés sur cet iPhone, celui affiché coché ; réordonner et supprimer avec « Modifier ».
    @ViewBuilder
    private var layoutsSection: some View {
        let settings = store.settings
        let shown = IslandLayouts.current(settings).id
        let layouts = settings.visibleIslandLayouts
        Section {
            ForEach(layouts) { layout in
                Button {
                    store.settings.showIsland(layout.id)
                    Task { await refresh() }
                } label: {
                    HStack {
                        MiniIsland(layout: layout, tracksGlucose: settings.tracksGlucose)
                        Spacer()
                        if layout.id == shown {
                            Image(systemName: "checkmark")
                                .font(.body.bold())
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
                .accessibilityLabel(layout.name)
                .accessibilityAddTraits(layout.id == shown ? .isSelected : [])
            }
            .onMove { from, to in
                store.settings.moveIslands(fromOffsets: from, toOffset: to)
                Task { await refresh() }
            }
            .onDelete { offsets in
                store.settings.deleteIslands(atOffsets: offsets)
                Task { await refresh() }
            }
            .deleteDisabled(layouts.count <= 1)
            Button {
                adding = true
            } label: {
                Label("Ajouter un îlot", systemImage: "plus.circle.fill")
            }
        } header: {
            HStack {
                Text("Mes îlots")
                Spacer()
                EditButton()
                    .font(.subheadline)
                    .textCase(nil)
            }
        } footer: {
            Text(loop != nil || inLoop
                 ? "Touche un îlot pour l'afficher dans l'îlot de Loop. Dans l'îlot déplié et sur l'écran verrouillé, la flèche passe au suivant."
                 : "Touche un îlot pour l'afficher. Dans l'îlot déplié et sur l'écran verrouillé, la flèche passe au suivant.")
        }
        .sheet(isPresented: $adding) {
            AddIslandSheet(tracksGlucose: settings.tracksGlucose) { layout in
                store.settings.addIsland(layout)
                Task { await refresh() }
            }
        }
    }

    /// Sans suivi du diabète : un seul interrupteur, l'îlot affiche les calories en permanence.
    /// Ni mode ni heures de repas, et jamais de notification (aucune autorisation demandée).
    @ViewBuilder
    private var caloriesSection: some View {
        @Bindable var store = store
        Section {
            Toggle("Dynamic Island", isOn: $store.settings.islandEnabled)
                .onChange(of: store.settings.islandEnabled) { _, enabled in
                    Task {
                        if enabled {
                            // Lecture des calories actives et au repos (Santé), puis premier affichage.
                            await health?.requestAuthorization()
                            await refresh()
                        } else {
                            await IslandController.shared.endAll()
                        }
                    }
                }
            // Activités en direct coupées : signalé une seule fois, dans la section de l'aperçu.
        } footer: {
            Text("Sans suivi du diabète, l'îlot affiche l'îlot choisi dans « Mes îlots », toujours sans glycémie ni insuline.")
        }
    }

    /// Aperçu de l'îlot avec un exemple fixe, utilisable sans suivi du diabète.
    @ViewBuilder
    private var previewSection: some View {
        Section {
            Button("Voir un aperçu") {
                previewStarted = nil
                Task {
                    let started = await IslandController.shared.startPreview()
                    previewStarted = started
                    guard started else { return }
                    // L'îlot de l'app au premier plan ne s'affiche pas : l'app passe d'elle-même en arrière-plan,
                    // après un court instant pour lire la confirmation. Appel privé d'iOS, accepté ici car
                    // Gluciprote est installée à la main (jamais sur l'App Store). L'aperçu reste protégé
                    // jusqu'au retour dans l'app (`IslandController.previewRunning`).
                    try? await Task.sleep(for: .milliseconds(600))
                    UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
                }
            }
            if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("Les activités en direct sont coupées pour Gluciprote", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else if previewStarted == false {
                Label("iOS a refusé d'afficher l'aperçu. Réessaie.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
            } else if previewStarted == true {
                Label("Aperçu lancé : l'app se ferme pour te le montrer.", systemImage: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.good)
            }
        } footer: {
            Text("L'aperçu s'affiche dans l'îlot et sur l'écran verrouillé ; quitte l'app pour le voir. Il s'arrête à ton retour dans l'app.")
        }
        // De retour dans l'app, l'aperçu est fermé : le message ne vaut plus.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { previewStarted = nil }
        }
    }

    @ViewBuilder
    private var settingsSections: some View {
        @Bindable var store = store
        Section {
            Toggle("Dynamic Island", isOn: $store.settings.islandEnabled)
                .disabled(inLoop)
                .onChange(of: store.settings.islandEnabled) { _, enabled in
                    Task {
                        if enabled {
                            // Notifications de l'îlot et lecture du pouls (Santé), puis premier affichage.
                            await monitor.requestAuthorization()
                            await health?.requestAuthorization()
                            await refresh()
                        } else {
                            await IslandController.shared.endAll()
                        }
                    }
                }
            if inLoop {
                Label("Loop est actif sur cet iPhone : l'îlot est affiché par Loop (Loop › Paramètres › Gestion des alertes › Activité en direct).", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline)
            } else if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("Les activités en direct sont coupées pour Gluciprote", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Ouvrir les Réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            // Sur l'iPhone de Loop, l'affichage se règle dans Loop : pas de mode ici.
            if !inLoop {
                Picker("Affichage", selection: $store.settings.islandMode) {
                    Text("Toujours").tag(IslandMode.always)
                    Text("Seulement aux événements").tag(IslandMode.eventsOnly)
                }
                .onChange(of: store.settings.islandMode) { Task { await refresh() } }
            }
        } footer: {
            Text("Sans Loop, iOS ne réveille l'app que toutes les 2 h environ : une mesure de plus de 15 min s'affiche en gris.")
        }

    }

    private static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    private func refresh() async {
        // Gluciprote seule sur l'iPhone de Loop : Loop relit aussitôt le réglage partagé et met son îlot à jour.
        // Dans Loop, le suivi des réglages s'en charge (`Glucoprot.observeIsland`).
        if Store.isStandaloneApp { IslandSync.notifyOtherApp() }
        // Réglage modifié : il s'applique aussitôt, même par-dessus un aperçu lancé.
        IslandController.shared.releasePreview()
        await IslandController.shared.refresh(store: store, isForeground: true)
        await IslandController.shared.scheduleMealReminders(store: store)
    }
}

/// Îlot replié dessiné en petit, avec des valeurs d'exemple (« 🩸 130 → | 💓 72 »).
private struct MiniIsland: View {
    let layout: IslandLayout
    let tracksGlucose: Bool

    var body: some View {
        HStack(spacing: 0) {
            tile(layout.left)
            // Place de la caméra, au centre de l'îlot.
            Spacer(minLength: 34)
            tile(layout.right)
        }
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 12)
        .frame(width: 230, height: 32)
        .background(Color.black, in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    private func tile(_ brick: IslandBrick) -> some View {
        let tile = IslandContent.sampleTile(brick, tracksGlucose: tracksGlucose)
        return HStack(spacing: 3) {
            MetricIcon(tile.icon)
            Text(tile.text)
                .foregroundStyle(color(tile.tint))
                .monospacedDigit()
            // « En alternance » : la brique montrée change toutes les 3 min 30.
            if brick == .rotation {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    /// Couleurs de l'îlot : vert de la plage cible (130 mg/dL), bleu du prochain repas, sinon blanc.
    private func color(_ tint: IslandTint) -> Color {
        switch tint {
        case .glucose: Color(UIColor(hex: 0x2FBF71))
        case .meal: Color(UIColor(hex: 0x64A8FF))
        case .plain: .white
        }
    }
}

/// « Ajouter un îlot » : une brique à gauche, une à droite, parmi celles de cet iPhone, avec un aperçu en direct.
private struct AddIslandSheet: View {
    let tracksGlucose: Bool
    let add: (IslandLayout) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var left: IslandBrick
    @State private var right: IslandBrick

    init(tracksGlucose: Bool, add: @escaping (IslandLayout) -> Void) {
        self.tracksGlucose = tracksGlucose
        self.add = add
        _left = State(initialValue: tracksGlucose ? .glucose : .burned)
        _right = State(initialValue: tracksGlucose ? .pulse : .eaten)
    }

    private var bricks: [IslandBrick] { IslandBrick.allCases.filter { $0.isAvailable(tracksGlucose: tracksGlucose) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        MiniIsland(layout: IslandLayout(left, right), tracksGlucose: tracksGlucose)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    picker("À gauche", selection: $left)
                    picker("À droite", selection: $right)
                }
            }
            .themedList()
            .navigationTitle("Ajouter un îlot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        add(IslandLayout(left, right))
                        dismiss()
                    }
                }
            }
        }
        .fontDesign(.rounded)
        .tint(Theme.accent)
    }

    private func picker(_ title: String, selection: Binding<IslandBrick>) -> some View {
        Picker(title, selection: selection) {
            ForEach(bricks, id: \.self) { brick in
                Label {
                    Text(brick.label)
                } icon: {
                    MetricIcon(IslandContent.sampleTile(brick, tracksGlucose: tracksGlucose).icon)
                }
                .tag(brick)
            }
        }
        .pickerStyle(.navigationLink)
    }
}

private struct ProteinSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Apport conseillé par jour", value: $store.settings.proteinGoal, unit: "g")
        } header: {
            Text("Protéines")
        } footer: {
            Text("Valeur donnée par ta diététicienne. L'onglet Journée signale quand tu la dépasses de plus de 10 %.")
        }
    }
}

private struct GuidesSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Viande, poisson, œufs", value: $store.settings.meatGoal, unit: "g")
            NumberRow(title: "Produits laitiers, min.", value: $store.settings.dairyMin, unit: "portions")
            NumberRow(title: "Produits laitiers, max.", value: $store.settings.dairyMax, unit: "portions")
            NumberRow(title: "dont fromage, max.", value: $store.settings.cheeseMax, unit: "portion")
            NumberRow(title: "Fruits", value: $store.settings.fruitMax, unit: "portions")
            NumberRow(title: "Légumes ou pommes de terre", value: $store.settings.vegetableMax, unit: "portions")
            NumberRow(title: "Sel, max.", value: $store.settings.saltMax, unit: "g")
        } header: {
            Text("Repères par jour")
        } footer: {
            Text("Valeurs des fiches diététiques : 120 g de viande, poisson ou œufs ; 2 à 3 produits laitiers dont 1 fromage maximum ; 2 fruits ; 2 portions de légumes ou pommes de terre ; 6 g de sel maximum.")
        }
    }
}

/// Champ Poids : la pesée du jour n'est créée ou remplacée qu'à la validation (fin de saisie, page quittée),
/// jamais à chaque frappe, et seulement pour un poids changé et plausible (`WeightTrend.configurationWeight`).
private struct WeightField: View {
    @Environment(Store.self) private var store
    @State private var text = ""
    /// Texte affiché au dernier rafraîchissement : on n'enregistre que ce que l'utilisatrice a changé.
    @State private var shown = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Text("Poids")
            Spacer()
            TextField("0", text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .focused($focused)
                .onSubmit(commit)
            Text("kg")
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onDisappear(perform: commit)
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        // Pesée saisie dans Suivi ou relue de l'autre app : le champ suit, sauf pendant la saisie.
        .onChange(of: store.settings.weightKg) { if !focused { refresh() } }
    }

    private func commit() {
        if text != shown, let kg = WeightTrend.configurationWeight(text, current: store.settings.weightKg) {
            store.recordWeight(kg)
        }
        // Ligne sortie de l'écran pendant la saisie : on ne réécrit pas ce qui est en train d'être tapé.
        if !focused { refresh() }
    }

    private func refresh() {
        let kg = store.settings.weightKg
        text = kg > 0 ? kg.formatted(.number) : ""
        shown = text
    }
}

private struct WeightSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            NumberRow(title: "Taille", value: $store.settings.heightCm, unit: "cm")
            // Un poids modifié ici devient la pesée du jour (remplacée si on le modifie encore aujourd'hui).
            WeightField()
            HStack {
                Text("Année de naissance")
                Spacer()
                TextField("ex. 1980", value: Binding(
                    get: { store.settings.birthYear > 0 ? store.settings.birthYear : nil },
                    set: { store.settings.birthYear = $0 ?? 0 }
                ), format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
            }
            Picker("Sexe", selection: $store.settings.sex) {
                Text("Non renseigné").tag(Sex?.none)
                ForEach(Sex.allCases) { Text($0.label).tag(Sex?.some($0)) }
            }
            Picker("Activité", selection: $store.settings.activity) {
                ForEach(ActivityLevel.allCases) { Text($0.label).tag($0) }
            }
            NumberRow(title: "Poids cible", value: $store.settings.targetWeightKg, unit: "kg")
            if store.settings.kgToLose > 0 {
                Picker("Calcul", selection: $store.settings.weightGoalMode) {
                    ForEach(WeightGoalMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if store.settings.kgToLose > 0 && store.settings.weightGoalMode == .date {
                DatePicker(
                    "Date visée",
                    selection: $store.settings.targetDate,
                    in: (Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)...,
                    displayedComponents: .date
                )
            } else {
                Picker(store.settings.kgToLose > 0 ? "Rythme" : "Objectif", selection: $store.settings.weightPlan) {
                    ForEach(WeightPlan.allCases) { Text($0.label).tag($0) }
                }
            }
            if let needs = store.settings.energyNeeds {
                LabeledContent("IMC", value: needs.bmi.fr(1))
                LabeledContent("Métabolisme de base", value: "\(needs.basal.fr(0)) kcal")
                LabeledContent("Pour garder ton poids", value: "\(needs.maintenance.fr(0)) kcal")
                WeightGoalSummary(needs: needs, kgToLose: store.settings.kgToLose)
                LabeledContent("Objectif par jour", value: "\(needs.goal.fr(0)) kcal")
                    .bold()
            }
            NavigationLink("En savoir plus sur ce calcul") {
                WeightGoalInfoView()
            }
        } header: {
            Text("Poids et calories")
        } footer: {
            Text("À titre indicatif : estimation (formule de Mifflin-St Jeor), à ajuster avec ta diététicienne. L'objectif ne descend jamais sous le métabolisme de base. Mets ton poids à jour quand il change. En mangeant moins de glucides, les doses d'insuline peuvent devoir baisser : parles-en à ton équipe médicale pour éviter les hypos.")
        }
    }
}

/// Basale : profil, rappel et saisies du jour.
private struct BasalSettingsPage: View {
    var body: some View {
        SettingsPage(title: "Basale") { BasalSection() }
    }
}

/// Taille, poids et objectif de calories ; ouverte aussi depuis la carte Calories de Journée.
struct WeightSettingsPage: View {
    var body: some View {
        SettingsPage(title: "Taille, poids et calories") { WeightSection() }
    }
}

/// Heures des repas : une heure pour tous les jours (ou « auto », calculée d'après l'heure des bolus), puis des plages
/// pour certains jours (le week-end, ou lundi et mardi…). Servent à l'alerte du bolus et à l'îlot.
struct MealHoursSection: View {
    @Environment(Store.self) private var store
    let footer: String

    var body: some View {
        ForEach(MealSchedule.moments) { moment in
            Section {
                defaultRow(moment)
                ForEach(rules(moment)) { rule in
                    RuleRow(rule: ruleBinding(rule.id))
                }
                .onDelete { offsets in
                    let ids = Set(offsets.map { rules(moment)[$0].id })
                    store.settings.mealTimeRules.removeAll { ids.contains($0.id) }
                }
                HStack {
                    Button {
                        addRule(moment, days: [])
                    } label: {
                        Label("Jours différents", systemImage: "plus.circle")
                    }
                    Spacer()
                    if !rules(moment).contains(where: { $0.weekdays == MealTimeRule.weekend }) {
                        Button("Week-end") { addRule(moment, days: MealTimeRule.weekend) }
                    }
                }
                .buttonStyle(.borderless)
            } header: {
                Text(moment.label)
            } footer: {
                if moment == MealSchedule.moments.last {
                    Text("« Auto » : calculée d'après l'heure de tes bolus, semaine et week-end séparés. Une plage de jours l'emporte sur l'heure de tous les jours ; glisse vers la gauche pour la supprimer. \(footer)")
                }
            }
        }
    }

    @ViewBuilder
    private func defaultRow(_ moment: MealMoment) -> some View {
        HStack {
            Text("Tous les jours")
            Spacer()
            if let minutes = store.settings.mealTimes[moment.rawValue] {
                DatePicker("\(moment.label), tous les jours", selection: timeBinding(minutes) {
                    store.settings.mealTimes[moment.rawValue] = $0
                }, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                Button("Auto") { store.settings.mealTimes[moment.rawValue] = nil }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
            } else {
                let auto = MealSchedule.earlyMinutes(moment, weekend: false, meals: store.meals, now: .now)
                Button {
                    store.settings.mealTimes[moment.rawValue] = auto ?? Self.defaultMinutes(moment)
                } label: {
                    Text(auto.map { "auto : \(timeLabel($0))" } ?? "auto")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func rules(_ moment: MealMoment) -> [MealTimeRule] {
        store.settings.mealTimeRules.filter { $0.moment == moment }
    }

    private func ruleBinding(_ id: UUID) -> Binding<MealTimeRule> {
        Binding {
            store.settings.mealTimeRules.first { $0.id == id } ?? MealTimeRule(moment: .lunch, weekdays: [], minutes: 0)
        } set: { rule in
            if let index = store.settings.mealTimeRules.firstIndex(where: { $0.id == id }) { store.settings.mealTimeRules[index] = rule }
        }
    }

    /// Nouvelle plage à l'heure de tous les jours (ou calculée), sur les jours donnés : il reste à choisir les jours.
    private func addRule(_ moment: MealMoment, days: Set<Int>) {
        let weekend = days == MealTimeRule.weekend
        let minutes = store.settings.mealTimes[moment.rawValue]
            ?? MealSchedule.earlyMinutes(moment, weekend: weekend, meals: store.meals, now: .now)
            ?? Self.defaultMinutes(moment)
        store.settings.mealTimeRules.append(MealTimeRule(moment: moment, weekdays: days, minutes: minutes))
    }

    static func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            set((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        }
    }

    private func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Self.timeBinding(minutes, set: set)
    }

    private static func defaultMinutes(_ moment: MealMoment) -> Int {
        switch moment {
        case .breakfast: 7 * 60
        case .lunch: 12 * 60 + 30
        default: 20 * 60
        }
    }

    /// Une plage : les jours à cocher (L M M J V S D), puis l'heure.
    private struct RuleRow: View {
        @Binding var rule: MealTimeRule
        private static let letters = ["L", "M", "M", "J", "V", "S", "D"]

        var body: some View {
            HStack(spacing: 6) {
                ForEach(Array(MealTimeRule.weekOrder.enumerated()), id: \.offset) { index, weekday in
                    let on = rule.weekdays.contains(weekday)
                    Button {
                        if on { rule.weekdays.remove(weekday) } else { rule.weekdays.insert(weekday) }
                    } label: {
                        Text(Self.letters[index])
                            .font(.caption.bold())
                            .frame(width: 24, height: 24)
                            .background(on ? Theme.accent : Color.secondary.opacity(0.15), in: Circle())
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(rule.daysText.isEmpty ? "jour" : rule.daysText)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer(minLength: 4)
                DatePicker("Heure", selection: MealHoursSection.timeBinding(rule.minutes) { rule.minutes = $0 },
                           displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
        }
    }
}

/// Bouton « Alertes » (04/12/2026) : le même que dans les réglages de Loop, en tête de la section RÉGLAGES du menu ☰.
struct AlertsMuteSettingsSection: View {
    let loop: GlucoprotLoopBridge
    @State private var status: String?
    @State private var choosing = false
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            Toggle(isOn: Binding(get: { status == nil }, set: { on in
                if on { loop.unmuteAlerts(); refresh() } else { choosing = true }
            })) {
                SettingsRow(title: "Alertes", symbol: status == nil ? "bell" : "bell.slash",
                            color: status == nil ? Theme.warning : Theme.danger,
                            soft: status == nil ? Theme.warningSoft : Theme.dangerSoft, value: "")
            }
            if let status {
                Text(status).font(.callout.weight(.semibold)).foregroundStyle(Theme.danger)
            }
        }
        .confirmationDialog("Couper les alertes", isPresented: $choosing, titleVisibility: .visible) {
            ForEach(loop.alertsMuteChoices, id: \.id) { choice in
                Button(choice.label) { loop.muteAlerts(choice: choice.id); refresh() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Plus aucune alerte ne sonnera (pompe, capteur, Loop, repas), sauf celles d'hypo : glycémie basse, basse prévue, chute rapide. Elles reviennent seules à la fin de la durée choisie.")
        }
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private func refresh() { status = loop.alertsMuteStatus }
}
