import SwiftUI
import UserNotifications

/// Aliment en cours de saisie dans le repas.
private struct DraftItem: Identifiable {
    let id = UUID()
    var food: Food
    var quantity: Double
    var mode: QuantityMode

    var item: MealItem { food.item(quantity: quantity, mode: mode) }
}

/// Aliment du repas dont la fiche est incohérente.
private struct DoubtfulFood: Identifiable {
    let id: UUID
    let name: String
    let issue: FoodPlausibility.Issue
}

/// Photo d'assiette prise, à analyser.
private struct PlatePhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct MealView: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @Environment(AlertMonitor.self) private var monitor
    @Environment(AppNavigation.self) private var navigation
    @State private var items: [DraftItem] = []
    @State private var glucose: Double?
    /// La glycémie vient du capteur : elle est déjà dans l'historique, on ne la ré-enregistre pas.
    @State private var glucoseFromSensor = false
    /// Le dernier enregistrement ne contenait qu'une glycémie, sans aliment.
    @State private var savedGlucoseOnly = false
    /// Carte Glycémie à l'écran ; sortie par le défilement, la glycémie du capteur reste affichée en haut.
    @State private var glucoseCardVisible = true
    /// Messages d'alerte pas encore fermés, en haut de l'écran.
    @State private var inboxMessages: [InboxMessage] = []
    @State private var showingPicker = false
    /// Photo de l'assiette : appareil photo, puis analyse par Claude.
    @State private var takingPlatePhoto = false
    @State private var platePhoto: PlatePhoto?
    /// « Capteur défaillant » : confirmation, et fin de la déclaration en cours (relue de Loop).
    @State private var confirmingSensorFault = false
    @State private var sensorFaultySince: Date?
    /// Heure de la dernière glycémie tapée à la main (capteur déclaré défaillant : elle vaut 15 min pour une dose).
    @State private var manualGlucoseAt: Date?
    /// Heure d'une mesure manuelle effacée parce qu'elle avait plus de 15 min, pour le dire.
    @State private var expiredManualGlucoseAt: Date?
    @State private var cuttingBasal = false
    /// La glycémie tapée est déjà dans l'historique (bouton « Enregistrer cette mesure ») : pas de doublon au repas.
    @State private var manualGlucoseLogged = false
    @State private var basalCutMessage: String?
    /// Repas plus petit que ce que Loop a envoyé (04/12/2026) : choix fait (« Couper la basale » ou « Ne rien
    /// couper »), et message.
    @State private var excessMessage: String?
    @State private var handlingExcess = false
    /// Rappel du repère de taille, avant d'ouvrir l'appareil photo.
    @State private var remindingPhotoReference = false
    @State private var showingSaved = false
    @State private var moment = MealMoment.suggested(for: .now)
    /// Vrai quand le moment a été choisi à la main : il ne suit plus l'heure jusqu'au prochain repas.
    @State private var momentIsManual = false
    /// Les glucides servent à se resucrer : aucun bolus n'est proposé.
    @State private var resugar = false
    @Environment(\.loopBridge) private var loop
    /// Insuline encore active (selon Loop, ou estimée d'après les repas), retirée du bolus calculé.
    @State private var insulinOnBoard: Double?
    /// Bolus réellement fait sur la pompe (sans pompe connectée). Vide : le bolus proposé.
    @State private var doneBolus: Double?
    /// Avec une pompe configurée : bolus envoyé par Loop, ou injecté au stylo (pompe en panne).
    @State private var bolusRoute = BolusRoute.pump
    @State private var loopError = false
    /// Repas enregistré, mais Loop a refusé de noter sa dose : elle repartira au prochain passage.
    @State private var doseNotLogged: Double?
    /// Envoi à Loop en cours : le bouton est désactivé, pour ne rien noter deux fois.
    @State private var sending = false
    @State private var showingHypoAlert = false
    /// Dernier repas enregistré, pour pouvoir le corriger tout de suite.
    @State private var savedMeal: Meal?
    @State private var editingMeal: Meal?
    /// La glycémie a été tapée à la main : le capteur ne la remplace plus jusqu'au prochain repas.
    @State private var glucoseIsManual = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var savedMoment = MealMoment.breakfast
    @State private var namingTemplate = false
    /// Brouillon de l'onglet Préparer repris ici : effacé quand le repas est enregistré.
    @State private var pendingDraftID: UUID?
    /// Le repas préparé chargé ici a été enregistré ailleurs (bouton « J'ai injecté » de l'alerte).
    @State private var preparedAlreadyRecorded = false
    /// Repas préparé arrivé alors qu'un repas est déjà en cours de saisie : remplacer ou non.
    @State private var replacingWith: PendingMeal?
    @State private var templateName = ""
    @State private var templateSaved = false
    @FocusState private var keyboardFocused: Bool

    private var mealItems: [MealItem] { items.map(\.item) }
    private var totalCarbs: Double { mealItems.reduce(0) { $0 + $1.carbs } }
    private var totalProtein: Double { mealItems.reduce(0) { $0 + $1.protein } }
    private var totalFat: Double { mealItems.reduce(0) { $0 + ($1.fat ?? 0) } }
    private var totalSalt: Double { mealItems.reduce(0) { $0 + $1.salt } }
    private var totalKcal: Double { mealItems.reduce(0) { $0 + ($1.kcal ?? 0) } }
    private var kcalText: String {
        "\(mealItems.contains { $0.kcal == nil } ? "au moins " : "")\(totalKcal.fr(0)) kcal"
    }

    /// Hypo vue par le capteur (Loop ou LibreLinkUp) il y a moins de 15 min, même si le champ Glycémie est vide.
    private var sensorShowsLow: Bool {
        guard sensorFaultySince == nil, let reading = store.glucoseReadings.last(where: { $0.source.isSensor }) ?? libre.current?.reading,
              Date.now.timeIntervalSince(reading.date) < 15 * 60 else { return false }
        return reading.value(in: store.settings.glucoseUnit) < store.settings.glucoseUnit.hypoThreshold
    }

    private var result: BolusResult {
        BolusCalculator.compute(
            carbs: totalCarbs,
            glucose: glucose,
            settings: store.settings,
            at: .now,
            resugar: resugar || (glucose == nil && sensorShowsLow),
            insulinOnBoard: insulinOnBoard ?? 0,
            carbsOnBoard: GlucoseModel.carbsOnBoard(meals: store.insulinMeals, at: .now),
            carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: store.insulinMeals, at: .now, settings: store.settings)
        )
    }

    /// Délai idéal avant de manger et effet attendu du bolus, si un bolus est prévu.
    private var bolusTiming: BolusTiming? {
        guard store.settings.tracksGlucose, let glucose, !result.isWithheld, !items.isEmpty else { return nil }
        let forecast = GlucoseForecast.make(readings: store.glucoseReadings, meals: store.insulinMeals, settings: store.settings)
        return BolusTiming.make(
            glucose: glucose, trend: forecast?.trend, unexplained: forecast?.unexplainedTrend ?? 0,
            meals: store.insulinMeals, carbs: totalCarbs, bolus: usesPump ? result.total : injectedBolus,
            settings: store.settings
        )
    }

    var body: some View {
        NavigationStack {
            lifecycleSecond(lifecycle(sheetsAndAlerts(mainForm)))
        }
    }

    // Corps découpé en trois étapes : une seule chaîne de modificateurs était trop longue pour le compilateur de Xcode 26.6.
    private var mainForm: some View {
        Form {
            // Alerte de prévision encore dans le bandeau du haut : pas une seconde fois ici.
            let banner = Set(monitor.displayed(at: .now).map { "forecast.\($0.kind.rawValue)" })
            AlertInboxBanner(messages: inboxMessages.filter { $0.group.map { !banner.contains($0) } ?? true })
            UnmatchedInsulinBanner()
            AlcoholBanner()
            PenBasalBanner()
            if store.settings.tracksGlucose && !store.settings.isConfigured {
                Section {
                    Label(
                        "Renseigne d'abord ton ratio, ta cible et ta sensibilité dans la Configuration.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            }

            // Onglet Principal (15/11/2026), de haut en bas : glycémie épinglée (bandeau du haut), bolus et
            // suspension renvoyés vers Loop, insuline active, prévision sur 6 h de l'algorithme qui pilote, repas.
            if store.settings.tracksGlucose {
                loopActionsSection
                PilotForecastSection()
                Section {
                    NavigationLink {
                        ForecastAIView()
                    } label: {
                        Label("Prévision IA à 6 h : exporter, demander à une IA, importer la réponse", systemImage: "sparkles")
                    }
                }
                glucoseSection
            }

            Section {
                // Pastilles des moments : celle du moment choisi reste visible.
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(MealMoment.allCases) { choice in
                                Button(choice.label) {
                                    moment = choice
                                    momentIsManual = true
                                }
                                .buttonStyle(ChipButtonStyle(selected: choice == moment))
                                .id(choice)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .onAppear { proxy.scrollTo(moment, anchor: .center) }
                    .onChange(of: moment) { withAnimation { proxy.scrollTo(moment, anchor: .center) } }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
            } header: {
                Text("Constitution du repas")
            } footer: {
                if momentIsManual {
                    Button("Revenir au moment selon l'heure") {
                        momentIsManual = false
                        moment = .suggested(for: .now)
                    }
                    .font(.footnote)
                } else {
                    Text("Choisi automatiquement selon l'heure.")
                }
            }

            // Repas déjà préparés : regroupés ici, dans la partie Repas (plus tout en haut de l'écran).
            if pendingDraftID == nil {
                PreparedMealBanner(moment: moment, insulinOnBoard: insulinOnBoard)
            }
            if !store.favorites.isEmpty {
                favoritesSection
            }
            itemsSection
            if !items.isEmpty {
                nutrientsSection
            }
            // Fiche aliment incohérente : alerte rouge avant le calcul du bolus.
            if !doubtfulItems.isEmpty {
                doubtfulSection
            }
            // Dès qu'une glycémie est connue : bolus repas, correction seule ou démarche d'hypo.
            if store.settings.tracksGlucose && (!items.isEmpty || glucose != nil) {
                bolusSection
            }
            // Toujours visible, même vide, pour qu'on sache où enregistrer.
            saveSection

            TodaySummary(currentCarbs: totalCarbs, currentProtein: totalProtein, currentKcal: totalKcal, currentMoment: moment)
        }
        .themedList()
        .alertInboxUpdates($inboxMessages)
        .safeAreaInset(edge: .top, spacing: 0) {
            // Glycémie épinglée : toujours visible, même en faisant défiler la page.
            if store.settings.tracksGlucose {
                StickyGlucoseBar(sensorFaulty: sensorFaultySince != nil, manualGlucose: glucoseFromSensor ? nil : glucose,
                                 manualAt: manualGlucoseAt)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: glucoseCardVisible)
        .navigationTitle("Principal")
        // Titre toujours dans la barre : le grand titre laissait une bande vide au-dessus de la glycémie.
        .navigationBarTitleDisplayMode(.inline)
        .menuButton()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if !items.isEmpty || hasManualGlucose {
                    Button("Effacer", role: .destructive, action: reset)
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("OK") { keyboardFocused = false }
            }
        }
    }

    private func sheetsAndAlerts<Content: View>(_ content: Content) -> some View {
        content
        .sheet(item: $editingMeal) { meal in
            MealEditor(meal: meal)
        }
        .alert("Repas favori", isPresented: $namingTemplate) {
            TextField("Nom", text: $templateName)
            Button("Annuler", role: .cancel) {}
            Button("Enregistrer", action: saveTemplate)
        } message: {
            Text("Donne un nom à ce repas pour le retrouver d'une touche.")
        }
        .alert("Repas favori enregistré", isPresented: $templateSaved) {
            Button("OK") {}
        } message: {
            Text("Il apparaît dans l'onglet Préparer.")
        }
        .alert("Remplacer le repas en cours ?", isPresented: Binding(get: { replacingWith != nil }, set: { if !$0 { replacingWith = nil } })) {
            Button("Remplacer") {
                if let pending = replacingWith {
                    items = []
                    // La dose tapée et le resucrage du repas remplacé ne valent pas pour celui-ci.
                    doneBolus = nil
                    resugar = false
                    load(pending)
                }
                replacingWith = nil
            }
            Button("Annuler", role: .cancel) { replacingWith = nil }
        } message: {
            Text("Les aliments déjà saisis sont remplacés par ceux du repas préparé.")
        }
        .sheet(isPresented: $showingPicker) {
            FoodPicker { food, quantity, mode in
                items.append(DraftItem(food: food, quantity: quantity, mode: mode))
            }
        }
        .fullScreenCover(isPresented: $takingPlatePhoto) {
            CameraPicker { image in
                takingPlatePhoto = false
                guard let image else { return }
                // Laisse l'appareil photo se refermer avant d'ouvrir l'analyse.
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    platePhoto = PlatePhoto(image: image)
                }
            }
            .ignoresSafeArea()
        }
        .alert("Capteur défaillant ?", isPresented: $confirmingSensorFault) {
            Button("Passer en boucle ouverte", role: .destructive) {
                loop?.setSensorFaulty(true)
                sensorFaultySince = loop?.sensorFaultySince
                // Une valeur reprise du capteur ne sert plus : la glycémie se saisit au doigt.
                if glucoseFromSensor {
                    glucose = nil
                    glucoseFromSensor = false
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Loop passe en boucle ouverte : plus aucun bolus ni basale automatique, et les valeurs du capteur ne servent plus (ni alarme d'hypo, ni calcul). Tu saisis ta glycémie au doigt ; elle sert 15 min pour calculer une dose. Rien ne revient tout seul : touche « Le capteur remarche » quand c'est réglé, et la boucle d'avant reprend.")
        }
        .task {
            sensorFaultySince = loop?.sensorFaultySince
            // Capteur déclaré défaillant : une mesure manuelle de plus de 15 min est effacée, pour qu'aucune dose
            // ne soit calculée dessus.
            while !Task.isCancelled {
                expireManualGlucoseIfNeeded()
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .alert("Basale", isPresented: Binding(get: { basalCutMessage != nil }, set: { if !$0 { basalCutMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(basalCutMessage ?? "")
        }
        .alert("Repère de taille", isPresented: $remindingPhotoReference) {
            Button("Prendre la photo") { takingPlatePhoto = true }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("À la maison : ta vaisselle enregistrée suffit. Au restaurant : pose une carte bancaire à côté du plat. Prends la photo du dessus ; tu pourras ajouter une vue de côté et les autres plats ensuite.")
        }
        .sheet(item: $platePhoto) { photo in
            PlateAnalysisView(image: photo.image, model: store.settings.plateModel) { added in
                items += added.map { DraftItem(food: $0.food, quantity: $0.quantity, mode: $0.mode) }
            }
        }
    }

    private func lifecycle<Content: View>(_ content: Content) -> some View {
        content
        // Plat validé dans l'onglet Conseils : ajouté au repas en cours, avec son moment.
        .onChange(of: navigation.pendingMeal, initial: true, takePendingMeal)
        // Tous les aliments du repas préparé retirés à la main : ce n'est plus lui, son brouillon reste.
        .onChange(of: items.isEmpty) { _, empty in if empty { pendingDraftID = nil } }
        // Repas préparé enregistré depuis la notification pendant qu'il était chargé ici : l'écran se vide.
        .onChange(of: store.drafts) {
            if let pendingDraftID, !sending, !store.isLiveDraft(pendingDraftID) {
                reset()
                preparedAlreadyRecorded = true
            }
        }
        .alert("Repas déjà enregistré", isPresented: $preparedAlreadyRecorded) {
            Button("OK") {}
        } message: {
            Text("Ce repas préparé a été enregistré depuis la notification « J'ai injecté ». Rien n'a été ajouté une deuxième fois : retrouve-le dans Journée.")
        }
        // Le moment suit l'heure : au retour dans l'app et chaque minute.
    }

    private func lifecycleSecond<Content: View>(_ content: Content) -> some View {
        content
        .onAppear {
            refreshMoment()
            refreshInsulinOnBoard()
            fillGlucoseFromSensor()
        }
        .onChange(of: freshSensorReading?.date) {
            fillGlucoseFromSensor()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshMoment()
                refreshInsulinOnBoard()
                sensorFaultySince = loop?.sensorFaultySince
                fillGlucoseFromSensor()
            }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            refreshMoment()
            refreshInsulinOnBoard()
            // Une mesure du capteur trop ancienne n'est plus proposée.
            if glucoseFromSensor && freshSensorReading == nil {
                glucose = nil
                glucoseFromSensor = false
            }
            // Mesure du capteur affichée en haut et champ vide : elle est reprise (sauf pendant la frappe).
            if glucose == nil, !keyboardFocused { fillGlucoseFromSensor() }
        }
        // Champ vidé puis clavier fermé : la mesure du capteur revient, le bolus ne reste jamais sans glycémie
        // alors que le capteur en affiche une.
        .onChange(of: keyboardFocused) { _, focused in
            if !focused, glucose == nil { fillGlucoseFromSensor() }
        }
        .onChange(of: result.isLowGlucose) { _, isLow in
            if isLow { showingHypoAlert = true }
        }
        .alert("Hypoglycémie", isPresented: $showingHypoAlert) {
            Button("J'ai compris") {}
        } message: {
            Text("Ta glycémie est sous \(store.settings.formatGlucose(store.settings.glucoseUnit.hypoThreshold)). Resucre-toi tout de suite avec 15 g de sucre rapide, par exemple \(QuickSugar.examples(15)). Pas de bolus. La démarche complète est affichée dans la section Bolus.")
        }
        .alert("Loop n'a pas enregistré le repas", isPresented: $loopError) {
            Button("OK") {}
        } message: {
            Text("Les glucides n'ont pas pu être envoyés à Loop. Le repas n'est pas enregistré : réessaie.")
        }
        .alert("Loop n'a pas noté la dose", isPresented: Binding(
            get: { doseNotLogged != nil },
            set: { if !$0 { doseNotLogged = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text("Le repas est enregistré dans Gluciprote, mais Loop n'a pas noté les \((doseNotLogged ?? 0).fr(2)) U. Gluciprote les lui renverra dans quelques minutes : vérifie l'insuline active de Loop avant un autre bolus.")
        }
        .alert("Repas enregistré", isPresented: $showingSaved) {
            if let savedMeal {
                Button("Modifier") { editingMeal = savedMeal }
            }
            Button("OK") {}
        } message: {
            Text(savedGlucoseOnly
                 ? "Glycémie ajoutée au graphique de l'onglet Suivi."
                 : "Ajouté à « \(savedMoment.label) » dans l'onglet Journée. Tu pourras le modifier plus tard en le touchant dans cet onglet.")
        }
    }

    /// Bolus et suspension : faits dans Loop (redirection, pas de doublon). Insuline active en dessous.
    private var loopActionsSection: some View {
        Section {
            if let loop {
                HStack(spacing: 10) {
                    Button {
                        loop.presentCorrectionBolus()
                    } label: {
                        Label("Faire un bolus", systemImage: "syringe").frame(maxWidth: .infinity)
                    }
                    Button {
                        navigation.tab = .loop
                    } label: {
                        Label("Suspension", systemImage: "pause.circle").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .font(.subheadline)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            }
            if let loop {
                if let since = sensorFaultySince {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Capteur déclaré défaillant depuis \(since.formatted(date: .omitted, time: .shortened)) · boucle ouverte", systemImage: "sensor.tag.radiowaves.forward.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        Text("Aucun bolus ni basale automatique, capteur ignoré. Saisis ta glycémie au doigt : elle sert 15 min pour calculer une dose. Quand le capteur remarche, la boucle « \(loop.modeAfterSensorFault) » reprend.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        manualGlucoseEntry
                        Button("Le capteur remarche") {
                            loop.setSensorFaulty(false)
                            sensorFaultySince = loop.sensorFaultySince
                            expiredManualGlucoseAt = nil
                            // Retour au capteur : sa mesure reprend la place de la saisie au doigt.
                            glucoseIsManual = false
                            fillGlucoseFromSensor()
                        }
                        .buttonStyle(SoftButtonStyle(filled: true))
                    }
                } else {
                    Button {
                        confirmingSensorFault = true
                    } label: {
                        Label("Capteur défaillant", systemImage: "sensor.tag.radiowaves.forward")
                    }
                    .foregroundStyle(.orange)
                }
            }
            LabeledContent("Insuline active") {
                Text(insulinOnBoard.map { "\($0.fr(2)) U" } ?? "—")
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
            }
        } footer: {
            if loop != nil {
                Text("Le bolus et la suspension se font dans Loop : ces boutons y renvoient.")
            }
        }
    }

    private var itemsSection: some View {
        Section {
            ForEach($items) { $draft in
                let item = draft.item
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(draft.food.name)
                            .font(.headline)
                        if draft.food.potassiumRich {
                            PotassiumBadge()
                        }
                        if draft.food.plausibilityIssue != nil {
                            DoubtfulBadge()
                        }
                        Spacer()
                        TextField("0", value: $draft.quantity.displayed(for: draft.food, mode: draft.mode), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                            .focused($keyboardFocused)
                        ModeMenu(food: draft.food, quantity: $draft.quantity, mode: $draft.mode)
                    }
                    MacroPills(
                        carbs: item.carbs,
                        protein: item.protein,
                        kcal: item.kcal,
                        note: draft.mode == .units ? "≈ \(draft.food.amountText(grams: item.grams, digits: 0))" : nil
                    )
                }
                .padding(.vertical, 2)
            }
            .onDelete { items.remove(atOffsets: $0) }

            HStack(spacing: 10) {
                Button {
                    showingPicker = true
                } label: {
                    Label("Ajouter", systemImage: "plus")
                }
                .buttonStyle(SoftButtonStyle())
                Button {
                    // Rappel du repère de taille avant chaque photo.
                    remindingPhotoReference = true
                } label: {
                    Label("Photo assiette", systemImage: "camera.fill")
                }
                .buttonStyle(SoftButtonStyle(filled: true))
                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            }
            .padding(.vertical, 4)
        } header: {
            Text("Aliments")
        } footer: {
            if !items.isEmpty {
                Text("Total du repas : \(totalCarbs.fr()) g glucides · \(totalProtein.fr()) g protéines · \(totalFat.fr()) g lipides")
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
            }
        }
    }

    /// Aliments du repas dont la fiche est incohérente, avec le premier problème de chacune.
    private var doubtfulItems: [DoubtfulFood] {
        var seen = Set<UUID>()
        return items.compactMap { draft in
            guard let issue = draft.food.plausibilityIssue, seen.insert(draft.food.id).inserted else { return nil }
            return DoubtfulFood(id: draft.food.id, name: draft.food.name, issue: issue)
        }
    }

    /// Alerte rouge, juste au-dessus du bolus : rien n'est corrigé ni bloqué, il faut vérifier.
    private var doubtfulSection: some View {
        Section {
            ForEach(doubtfulItems) { doubtful in
                VStack(alignment: .leading, spacing: 4) {
                    Label(doubtful.name, systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                    Text(doubtful.issue.mealWarning)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Theme.danger)
            }
            .listRowBackground(Theme.dangerSoft)
        } footer: {
            Text("Le bolus ci-dessous compte les valeurs de la fiche telles quelles. Corrige-la dans Aliments, ou remplace l'aliment par sa version fraîche (Ciqual) dans la recherche.")
        }
    }

    private var favoritesSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.favorites) { food in
                        Button {
                            addWithDefaultQuantity(food)
                        } label: {
                            VStack(spacing: 2) {
                                Text(food.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(food.defaultQuantityText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                            .background(Theme.neutralSoft, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Label("Favoris", systemImage: "star.fill")
        } footer: {
            Text("Touche un favori pour l'ajouter avec ta quantité habituelle. Tu peux la modifier ensuite dans la liste.")
        }
    }

    private func addWithDefaultQuantity(_ food: Food) {
        let mode = food.defaultMode
        items.append(DraftItem(food: food, quantity: food.defaultQuantity(mode), mode: mode))
    }

    private func itemSummary(_ item: MealItem, mode: QuantityMode) -> String {
        var text = "\(item.carbs.fr()) g glucides · \(item.protein.fr()) g protéines"
        if let kcal = item.kcal {
            text += " · \(kcal.fr(0)) kcal"
        }
        if mode == .units {
            text += " · ≈ \(item.grams.fr(0)) g"
        }
        return text
    }

    /// Une glycémie a été tapée : elle peut être enregistrée seule.
    private var hasManualGlucose: Bool { glucose != nil && !glucoseFromSensor }

    /// Dernière mesure du capteur (Loop ou LibreLinkUp) de moins de 15 min.
    private var freshSensorReading: GlucoseReading? {
        // Capteur déclaré défaillant : ses valeurs ne sont ni proposées ni reprises.
        guard sensorFaultySince == nil else { return nil }
        return BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading)
    }

    /// Reprend la mesure du capteur, sauf si une glycémie saisie à la main est encore dans le champ. Champ vide : le
    /// capteur est toujours repris (16/11/2026 : une saisie effacée bloquait la reprise, et donc le bolus).
    private func fillGlucoseFromSensor(force: Bool = false) {
        guard store.settings.tracksGlucose, force || !glucoseIsManual || glucose == nil,
              let reading = freshSensorReading else { return }
        glucose = BolusPreview.roundedGlucose(reading, unit: store.settings.glucoseUnit)
        glucoseFromSensor = true
        glucoseIsManual = false
    }

    /// Capteur déclaré défaillant : une glycémie manuelle de plus de 15 min est effacée (aucune dose calculée dessus).
    private func expireManualGlucoseIfNeeded() {
        guard sensorFaultySince != nil, glucose != nil else { return }
        let age = manualGlucoseAt.map { Date.now.timeIntervalSince($0) } ?? .infinity
        guard age > 15 * 60 else { return }
        expiredManualGlucoseAt = manualGlucoseAt
        glucose = nil
        manualGlucoseAt = nil
        manualGlucoseLogged = false
        glucoseFromSensor = false
        glucoseIsManual = false
    }

    /// Repas plus petit que ce que Loop a déjà envoyé (validé par Caroline le 01/12/2026) : aucun bolus, alerte avec
    /// le choix de couper la basale ou non (repas long, d'autres plats peuvent arriver). Sans réponse, Loop garde son
    /// pilotage habituel (coupure si la prévision baisse).
    @ViewBuilder
    private func excessCard(_ excess: Double) -> some View {
        let carbs = (excess * store.settings.carbRatio(at: .now)).rounded(.up)
        VStack(alignment: .leading, spacing: 8) {
            Label("\(excess.fr(1)) U de trop pour ce repas : prévois \(carbs.fr(0)) g de glucides si ta glycémie baisse.",
                  systemImage: "exclamationmark.octagon.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.danger)
            if let excessMessage {
                Text(excessMessage).font(.footnote)
            } else {
                Button {
                    guard let loop, !handlingExcess else { return }
                    handlingExcess = true
                    Task {
                        excessMessage = await loop.suspendBasalForExcess(units: excess)
                        handlingExcess = false
                    }
                } label: {
                    Label(handlingExcess ? "Coupure en cours…" : "Couper la basale", systemImage: "pause.circle.fill")
                }
                .disabled(handlingExcess)
                Button {
                    MealFollowUpReminder.schedule()
                    excessMessage = "Rien n'est coupé. Rappel dans 30 min pour saisir la suite du repas."
                } label: {
                    Label("Ne rien couper, d'autres plats arrivent", systemImage: "fork.knife")
                }
                Text("Sans réponse, Loop garde son pilotage habituel : il baisse ou coupe la basale si la glycémie prévue descend.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Coupure de basale demandée après une glycémie basse saisie à la main (capteur déclaré défaillant).
    private func cutBasalForLowGlucose() {
        guard let loop, !cuttingBasal else { return }
        cuttingBasal = true
        Task {
            let error = await loop.setTempBasal(unitsPerHour: 0, duration: 30 * 60)
            cuttingBasal = false
            basalCutMessage = error.map { "La basale n'a pas été coupée : \($0)" }
                ?? "Basale coupée pour 30 min. Resucre-toi et refais une mesure au doigt dans 15 min."
        }
    }

    /// Glycémie tapée à la main : même valeur dans la carte Glycémie et dans la carte « Capteur défaillant ».
    private var manualGlucoseBinding: Binding<Double?> {
        Binding(
            get: { glucose },
            set: {
                glucose = $0
                glucoseFromSensor = false
                glucoseIsManual = $0 != nil
                manualGlucoseAt = $0 == nil ? nil : .now
                manualGlucoseLogged = false
                expiredManualGlucoseAt = nil
            }
        )
    }

    /// Saisie de la glycémie au doigt, en haut de Principal, tant que le capteur est déclaré défaillant.
    private var manualGlucoseEntry: some View {
        let unit = store.settings.glucoseUnit
        return VStack(alignment: .leading, spacing: 6) {
            Text("Glycémie au doigt")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("Saisir", value: manualGlucoseBinding, format: .number)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 40, weight: .heavy, design: .rounded))
                    .focused($keyboardFocused)
                    .frame(maxWidth: 150)
                Text(unit.label)
                    .font(.headline)
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                if let glucose {
                    GlucoseStatusPill(value: glucose, settings: store.settings)
                }
            }
            if let expired = expiredManualGlucoseAt {
                Label("La mesure de \(expired.formatted(date: .omitted, time: .shortened)) a plus de 15 min : refais-en une.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let at = manualGlucoseAt, glucose != nil {
                Text(manualGlucoseLogged ? "Mesure de \(at.formatted(date: .omitted, time: .shortened)) enregistrée, valable 15 min pour une dose."
                                         : "Mesure de \(at.formatted(date: .omitted, time: .shortened)), valable 15 min pour une dose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let glucose, !manualGlucoseLogged {
                Button("Enregistrer cette mesure") {
                    store.addManualReading(glucose, unit: unit, at: manualGlucoseAt ?? .now)
                    manualGlucoseLogged = true
                    keyboardFocused = false
                }
                .buttonStyle(SoftButtonStyle())
            }
            if result.isLowGlucose, loop?.pilotsRealPump == true {
                Button {
                    cutBasalForLowGlucose()
                } label: {
                    Label(cuttingBasal ? "Coupure en cours…" : "Couper la basale 30 min", systemImage: "pause.circle.fill")
                }
                .foregroundStyle(.red)
                .disabled(cuttingBasal)
            }
        }
    }

    private var glucoseSection: some View {
        let unit = store.settings.glucoseUnit
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                OverlineText("Glycémie")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("—", value: manualGlucoseBinding, format: .number)
                        .keyboardType(.decimalPad)
                        .font(.system(size: 52, weight: .heavy, design: .rounded))
                        .fixedSize()
                        .focused($keyboardFocused)
                    Text(unit.label)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    if let glucose {
                        GlucoseStatusPill(value: glucose, settings: store.settings)
                    }
                }
                // Le grand chiffre passé sous le titre : la barre du haut prend le relais tout de suite.
                .modifier(ScrollVisibility(visible: $glucoseCardVisible))
                if let glucose {
                    GlucoseGauge(value: glucose, settings: store.settings)
                }
            }
            .padding(.vertical, 6)
            .onAppear { glucoseCardVisible = true }
            .onDisappear { glucoseCardVisible = false }

            if let reading = freshSensorReading {
                let minutes = Int(Date.now.timeIntervalSince(reading.date) / 60)
                let arrow = libre.current.map { abs($0.reading.date.timeIntervalSince(reading.date)) < 120 ? " \($0.trendArrow)" : "" } ?? ""
                Button {
                    fillGlucoseFromSensor(force: true)
                } label: {
                    HStack {
                        Label(
                            "Capteur : \(store.settings.formatGlucose(reading.value(in: unit)))\(arrow)",
                            systemImage: glucoseFromSensor ? "checkmark.circle.fill" : "sensor.tag.radiowaves.forward"
                        )
                        Spacer()
                        Text(minutes < 1 ? "à l'instant" : "il y a \(minutes) min")
                            .font(.caption)
                            .foregroundStyle(minutes > 10 ? .orange : .secondary)
                    }
                }
                .disabled(glucoseFromSensor)
            } else if sensorFaultySince != nil {
                if let expired = expiredManualGlucoseAt {
                    Label("La mesure de \(expired.formatted(date: .omitted, time: .shortened)) a plus de 15 min : refais une mesure au doigt avant de calculer une dose.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if let at = manualGlucoseAt, glucose != nil {
                    Label("Mesure au doigt de \(at.formatted(date: .omitted, time: .shortened)), valable 15 min pour une dose.", systemImage: "hand.point.up.left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Capteur déclaré défaillant : saisis ta glycémie mesurée au doigt.", systemImage: "hand.point.up.left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("Pas de mesure récente du capteur : saisis ta glycémie.", systemImage: "sensor.tag.radiowaves.forward")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                // Rappel de la basale au stylo : sans objet avec une pompe.
                let basal = store.settings.basalReminder.trimmingCharacters(in: .whitespaces)
                if !pumpConnected {
                    // Profil de basale de la pompe s'il est saisi ; sinon le rappel écrit à la main.
                    if !store.settings.basalProfile.isEmpty {
                        Text("Basale : \(BasalSchedule.dailyTotal(store.settings.basalProfile).fr(1)) U / 24 h (profil de la pompe)")
                            .font(.caption)
                    } else if let items = loop?.therapy().basal, !items.isEmpty {
                        // Basale réglée dans Loop.
                        let segments = items.map { BasalSegment(startMinutes: $0.startMinutes, unitsPerHour: $0.unitsPerHour) }
                        Text("Basale : \(BasalSchedule.dailyTotal(segments).fr(1)) U / 24 h (réglée dans Loop)")
                            .font(.caption)
                    } else {
                        Text(basal.isEmpty ? "Basale : à indiquer dans Configuration" : "Basale : \(basal)")
                            .font(.caption)
                    }
                }
                Text(glucoseIsManual
                     ? "Glycémie saisie à la main : elle est ajoutée au graphique de l'onglet Suivi. Touche la ligne Capteur pour reprendre sa mesure."
                     : "Reprise automatiquement du capteur. Tape une valeur pour la saisir à la main (glycémie capillaire, par exemple).")
                    .font(.caption2)
            }
        }
    }

    private var nutrientsSection: some View {
        Section("Glucides, protéines et calories") {
            HStack(spacing: 8) {
                StatTile(title: "Glucides", value: "\(totalCarbs.fr()) g", foreground: Theme.carbs, background: Theme.carbsSoft)
                StatTile(title: "Protéines", value: "\(totalProtein.fr()) g", foreground: Theme.protein, background: Theme.proteinSoft)
                StatTile(
                    title: "Calories",
                    value: totalKcal.fr(0),
                    detail: mealItems.contains { $0.kcal == nil } ? "au moins" : "kcal",
                    foreground: Theme.kcal,
                    background: Theme.kcalSoft,
                    icon: .eaten
                )
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            LabeledContent("Sel", value: "\(totalSalt.fr(2)) g")
        }
    }

    /// Une pompe est connectée dans Loop : Loop calcule et envoie le bolus.
    private var pumpConnected: Bool { loop?.isPumpConfigured ?? false }
    /// Le bolus part à la pompe via Loop. Au stylo, il n'y va jamais : il est seulement noté dans Loop.
    private var usesPump: Bool { bolusAction(route: bolusRoute, pumpConfigured: pumpConnected) == .presentPump }
    private var usesPen: Bool { pumpConnected && bolusRoute == .pen }

    private var bolusSection: some View {
        let settings = store.settings
        let digits = settings.bolusDigits
        // Carte sombre pour le bolus ; en hypo ou en resucrage, la carte reste claire pour la démarche.
        let hero = glucose != nil && !(result.isLowGlucose || resugar)
        return Section {
            Group {
            if let glucose {
                if result.isLowGlucose || resugar {
                    ResugarPrediction(
                        glucose: glucose,
                        carbs: totalCarbs,
                        insulinOnBoard: insulinOnBoard,
                        isHypo: result.isLowGlucose
                    )
                    // Le sucre ou la collation s'ajoutent d'ici, sans remonter à la liste des aliments.
                    Button {
                        showingPicker = true
                    } label: {
                        Label(items.isEmpty ? "Ajouter le sucre ou la collation" : "Ajouter un aliment", systemImage: "plus")
                    }
                    .buttonStyle(SoftButtonStyle())
                    if resugar && !result.isLowGlucose {
                        Button {
                            resugar = false
                        } label: {
                            Label("Annuler le resucrage", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    OverlineText("Bolus à faire")
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(result.total.fr(digits))
                            .font(.system(size: 56, weight: .heavy, design: .rounded))
                            .foregroundStyle(result.isWithheld ? Theme.danger : Color.primary)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text("U")
                            .font(.title2.bold())
                            .foregroundStyle(hero ? Theme.heroMuted : Theme.muted)
                    }
                }
                .padding(.vertical, 6)

                if result.isBelowSuspendThreshold, let threshold = settings.suspendThreshold {
                    Label("Glycémie sous ton seuil de sécurité (\(settings.formatGlucose(threshold))) : pas de bolus, comme dans Loop. Attends qu'elle remonte.", systemImage: "hand.raised.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                }
                LabeledContent("Bolus repas (\(totalCarbs.fr()) g ÷ \(settings.carbRatioText(at: .now)))", value: "\(result.mealBolus.fr(2)) U")
                LabeledContent(
                    "Correction (\(glucose.fr(settings.glucoseUnit.fractionDigits)) → cible \(settings.targetGlucose.fr(settings.glucoseUnit.fractionDigits)))",
                    value: "\(result.correction >= 0 ? "+" : "")\(result.correction.fr(2)) U"
                )
                if let insulinOnBoard {
                    LabeledContent(pumpConnected ? "Insuline active (Loop)" : "Insuline active (bolus enregistrés)", value: "−\(result.deductedInsulin.fr(2)) U")
                    if result.carbsOnBoard >= 1 && insulinOnBoard > result.deductedInsulin + 0.05 {
                        Text("\(insulinOnBoard.fr(2)) U encore actives, dont \((insulinOnBoard - result.deductedInsulin).fr(2)) U couvrent les \(result.carbsOnBoard.fr(0)) g du repas précédent encore en absorption : elles ne sont pas déduites.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Label("Insuline active inconnue : un bolus récent n'est pas déduit.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                if !result.isWithheld, !items.isEmpty,
                   let predicted = BolusCalculator.predictedGlucose(
                       from: glucose, carbs: totalCarbs, bolus: result.total,
                       insulinOnBoard: insulinOnBoard ?? 0, settings: settings, at: .now) {
                    LabeledContent("Glycémie estimée après le repas") {
                        Text(settings.formatGlucose(max(0, predicted)))
                            .bold()
                            .foregroundStyle(hero ? Theme.heroAccent : Color.secondary)
                    }
                    .font(.subheadline)
                }

                if let timing = bolusTiming {
                    BolusTimingView(timing: timing, settings: settings, hero: hero)
                }

                if pumpConnected && !result.isWithheld {
                    Picker("Bolus", selection: $bolusRoute) {
                        Text("Pompe").tag(BolusRoute.pump)
                        Text("Stylo").tag(BolusRoute.pen)
                    }
                    .pickerStyle(.segmented)
                }

                if !result.isWithheld && (!usesPump || !items.isEmpty) {
                    // Prérempli avec le calcul, modifiable : sans pompe, c'est la dose réellement injectée
                    // qui est enregistrée ; avec pompe, celle qui est préremplie dans Loop avant l'envoi.
                    HStack {
                        Text(usesPump ? "Bolus à envoyer" : "Bolus injecté")
                            .font(.headline)
                        Spacer()
                        TextField("0", value: Binding(
                            get: { doneBolus ?? result.total },
                            set: { doneBolus = $0 }
                        ), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.title3.bold())
                            .frame(width: 80)
                            .focused($keyboardFocused)
                        Text("U").foregroundStyle(.secondary)
                    }
                    if result.isCapped, let maximum = settings.maxBolus {
                        Label("Calcul ramené au bolus maximal (\(maximum.fr(2)) U), comme dans Loop.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if let doneBolus, let maximum = settings.maxBolus, doneBolus > maximum + 0.001 {
                        Label(usesPump
                              ? "Au-dessus du bolus maximal (\(maximum.fr(2)) U) : Loop le refusera."
                              : "Au-dessus du bolus maximal (\(maximum.fr(2)) U) : vérifie la dose avant d'injecter.",
                              systemImage: "exclamationmark.octagon.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                    if let doneBolus, abs(doneBolus - result.total) > 0.001 {
                        Button("Reprendre le bolus calculé (\(result.total.fr(digits)) U)") {
                            self.doneBolus = nil
                        }
                        .font(.footnote)
                    }
                }

                // Visible aussi pendant le resucrage, pour le couper. En hypo, pas de choix : jamais de bolus.
                if !result.isLowGlucose {
                    Toggle("Resucrage (pas de bolus)", isOn: $resugar)
                }
            } else {
                Label("Saisis ta glycémie en haut de l'écran (ou attends la mesure du capteur) : le bolus se calcule toujours à partir de ta glycémie actuelle.", systemImage: "drop.triangle")
                    .foregroundStyle(.orange)
            }
            }
            .heroRows(hero)
            if usesPump, let sent = loop?.recentAutomaticMealUnits, sent > 0 {
                Label("Loop a déjà envoyé \(sent.fr(2)) U pour ce repas (repas automatique), comptés dans l'insuline active. Au-dessus du calcul, Loop demandera une confirmation.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                if !items.isEmpty, !result.isWithheld {
                    // Détail du complément (04/12/2026) : sans lui, il ressemblait à la dose du repas entier.
                    Text("Complément : \(result.breakdown).")
                        .font(.footnote.monospacedDigit())
                }
                if items.isEmpty {
                    // Repas pas encore défini (04/12/2026) : le reste part sur une estimation, corrigée ensuite ici.
                    Button {
                        loop?.presentAutoMealRemainder()
                    } label: {
                        Label("Repas pas encore défini ? Envoyer le reste", systemImage: "paperplane.fill")
                    }
                }
                if usesPump, !items.isEmpty, let excess = result.excessUnits {
                    excessCard(excess)
                }
            }
        } header: {
            Text("Bolus")
        } footer: {
            let basal = settings.basalReminder.trimmingCharacters(in: .whitespaces)
            Text("Bolus = glucides ÷ ratio + (glycémie − cible) ÷ sensibilité − insuline active, arrondi à \(settings.bolusStep.fr(3)) U inférieur.\(basal.isEmpty ? "" : "\nBasale en cours : \(basal).")\n\(loop == nil ? "" : "Réglages : roue dentée en haut.\n")"
                 + (usesPen
                    ? "Stylo : « Bolus injecté » est seulement noté dans Loop (avec les glucides), jamais envoyé à la pompe.\nSi la pompe tourne encore, suspends sa basale."
                    : pumpConnected
                    ? "Pompe connectée : « Faire le bolus avec Loop » ouvre Loop avec « Bolus à envoyer » prérempli.\nLoop affiche aussi sa propre recommandation ; la dose part à la pompe après ta confirmation."
                    : loop == nil
                        ? "« Bolus injecté » reprend le calcul : corrige-le si tu injectes une autre dose.\nC'est lui qui est enregistré, affiché dans Suivi et compté dans l'insuline active."
                        : "« Bolus injecté » reprend le calcul : corrige-le si tu injectes une autre dose.\nC'est lui qui est enregistré, affiché dans Suivi, compté dans l'insuline active et noté dans Loop."))
        }
    }

    private var saveSection: some View {
        Section {
            Button(action: save) {
                Label(saveTitle, systemImage: usesPump && !items.isEmpty && !result.isWithheld ? "drop.fill" : "square.and.arrow.down")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(sending || (items.isEmpty && !hasManualGlucose && injectedBolus == 0) || (!items.isEmpty && glucose == nil && store.settings.tracksGlucose))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if items.isEmpty && !hasManualGlucose && injectedBolus == 0 {
                Text("Ajoute un aliment pour enregistrer le repas.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            } else if !items.isEmpty && glucose == nil && store.settings.tracksGlucose {
                Text("Indique ta glycémie pour calculer le bolus et enregistrer le repas.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .listRowBackground(Color.clear)
            }

            if !items.isEmpty {
                Button {
                    templateName = moment.label
                    namingTemplate = true
                } label: {
                    Label("Garder comme favori", systemImage: "star")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SoftButtonStyle())
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
            }
        }
    }

    /// Dose choisie : celle saisie dans « Bolus injecté » ou « Bolus à envoyer », sinon le calcul ; 0 en hypo ou resucrage.
    private var chosenBolus: Double {
        guard glucose != nil, !result.isWithheld else { return 0 }
        return max(0, doneBolus ?? result.total)
    }

    /// Dose injectée au stylo ou directement sur la pompe, enregistrée telle quelle. Avec pompe, c'est Loop qui l'envoie.
    private var injectedBolus: Double {
        usesPump ? 0 : chosenBolus
    }

    private var saveTitle: String {
        if items.isEmpty && injectedBolus > 0 { return "Enregistrer le bolus de correction" }
        if items.isEmpty && !hasManualGlucose { return "Enregistrer le repas" }
        if items.isEmpty { return "Enregistrer la glycémie" }
        if usesPump && !result.isWithheld { return "Faire le bolus avec Loop" }
        return "Enregistrer le repas"
    }

    private func save() {
        // Capteur déclaré défaillant : pas de dose de repas sur une mesure au doigt de plus de 15 min.
        expireManualGlucoseIfNeeded()
        if sensorFaultySince != nil, store.settings.tracksGlucose, !items.isEmpty, glucose == nil { return }
        // Repas préparé : réservé pour cet enregistrement. Déjà enregistré (« J'ai injecté » de l'alerte) ou en
        // cours de l'être : rien n'est envoyé une deuxième fois.
        if let draftID = pendingDraftID, !store.claimDraft(draftID) {
            reset()
            preparedAlreadyRecorded = true
            return
        }
        // Profil non diabétique : ni bolus ni Loop, le repas est seulement gardé.
        guard store.settings.tracksGlucose else {
            saveMeal(bolus: 0)
            return
        }
        guard !items.isEmpty, let loop else {
            let bolus = injectedBolus
            guard items.isEmpty, bolus > 0, let loop else {
                saveMeal(bolus: bolus)
                return
            }
            // Bolus de correction : noté dans Loop, à la même heure que dans Gluciprote.
            let date = Date.now
            sending = true
            Task {
                let manualDose = await loop.logBolus(units: bolus, date: date)
                saveMeal(bolus: bolus, date: date, manualDose: manualDose)
                if !LoopMealLog.isLogged(bolus: bolus, manualDose: manualDose) { showDoseNotLogged(bolus) }
            }
            return
        }
        let carbs = totalCarbs
        let foodType = moment.emoji
        // Même heure dans Loop et dans Gluciprote, même si l'écran de bolus reste ouvert longtemps.
        let date = Date.now
        sending = true
        if usesPump && !result.isWithheld {
            // Loop enregistre les glucides et le bolus ; le repas n'est gardé que si Loop a validé.
            let detail = (loop.recentAutomaticMealUnits ?? 0) > 0 ? result.breakdown : nil
            loop.presentBolus(carbs: carbs, bolus: chosenBolus, date: date, foodType: foodType, detail: detail) { bolus, carbEntryID in
                if let bolus {
                    saveMeal(bolus: bolus, date: date, loopCarbEntry: carbEntryID)
                } else {
                    sending = false
                    if let pendingDraftID { store.releaseDraft(pendingDraftID) }
                }
            }
        } else {
            let bolus = injectedBolus
            Task {
                let result = await loop.addCarbs(carbs, date: date, foodType: foodType)
                guard result.saved else {
                    sending = false
                    loopError = true
                    if let pendingDraftID { store.releaseDraft(pendingDraftID) }
                    return
                }
                let manualDose = bolus > 0 ? await loop.logBolus(units: bolus, date: date) : nil
                saveMeal(bolus: bolus, date: date, loopCarbEntry: result.carbEntryID, manualDose: manualDose)
                if !LoopMealLog.isLogged(bolus: bolus, manualDose: manualDose) { showDoseNotLogged(bolus) }
            }
        }
    }

    /// `loopCarbEntry` : l'entrée de glucides créée dans Loop pour ce repas, liée à lui (`LoopMealLog`).
    /// `manualDose` : la dose notée à la main dans Loop pour le bolus (`logBolus`), liée elle aussi.
    private func saveMeal(bolus: Double, date: Date = .now, loopCarbEntry: UUID? = nil, manualDose: String? = nil) {
        sending = false
        // Ce qui était affiché au moment d'agir, avant que le repas ne compte dans les glucides actifs.
        let advice = result
        let forecastContext = ForecastJournal.MealContext(insulinOnBoard: insulinOnBoard, carbsOnBoard: advice.carbsOnBoard,
                                                          advisedBolus: advice.total, resugar: advice.isLowGlucose || resugar)
        if let glucose, !glucoseFromSensor, !manualGlucoseLogged {
            store.addManualReading(glucose, unit: store.settings.glucoseUnit)
        }
        manualGlucoseLogged = false
        // Un bolus de correction sans aliment est gardé comme un « repas » vide, pour la journée et le suivi.
        savedGlucoseOnly = items.isEmpty && bolus == 0
        savedMeal = nil
        // Le bolus est considéré comme fait à l'enregistrement : le contrôle Z part de maintenant.
        let delay = Double(bolusTiming?.delayMinutes ?? 0)
        if !items.isEmpty || bolus > 0 {
            let meal = Meal(date: date, items: mealItems, glucose: glucose, bolus: bolus, moment: moment, byPen: usesPen && bolus > 0 ? true : nil)
            store.commitMeal(meal, inLoop: loop != nil, loopCarbEntry: loopCarbEntry, manualDose: manualDose,
                             forecastContext: forecastContext, delay: delay, monitor: monitor,
                             quantities: items.map { (foodID: $0.food.id, quantity: $0.quantity, mode: $0.mode) },
                             draftID: pendingDraftID)
            savedMeal = meal
            // Semi-fermée et fermée : la dose du repas est proposée à valider dans Loop, même si une dose a déjà été
            // notée avec le repas (choix de Caroline du 19/11/2026) ; elle est alors rappelée dans le motif.
            // 28/11/2026 : seulement si aucun bolus n'a été fait avec le repas (sinon risque de double dose).
            if !items.isEmpty, bolus <= 0, advice.total > 0, !advice.isWithheld {
                let digits = store.settings.bolusDigits
                var reason = "Repas saisi à \(date.hourMinuteText) : \(advice.carbs.fr()) g, dose calculée \(advice.total.fr(digits)) U."
                if bolus > 0 { reason += " Attention : \(bolus.fr(digits)) U déjà notés avec ce repas." }
                loop?.proposeMealBolus(units: advice.total, reason: reason)
            }
        }
        if let pendingDraftID { store.releaseDraft(pendingDraftID) }
        savedMoment = moment
        reset()
        refreshInsulinOnBoard()
        showingSaved = true
    }

    /// Remplace l'alerte « Repas enregistré » : la dose manquante dans Loop doit être vue.
    private func showDoseNotLogged(_ units: Double) {
        showingSaved = false
        doseNotLogged = units
    }

    private func refreshInsulinOnBoard() {
        guard let loop else {
            insulinOnBoard = ActiveInsulin.estimate(store: store)
            return
        }
        Task { insulinOnBoard = await ActiveInsulin.current(store: store, loop: loop) }
    }

    private func saveTemplate() {
        let name = templateName.trimmingCharacters(in: .whitespaces)
        let template = MealTemplate(
            name: name.isEmpty ? moment.label : name,
            moment: moment,
            entries: items.map { MealTemplate.Entry(foodID: $0.food.id, quantity: $0.quantity, mode: $0.mode) },
            kind: .favorite
        )
        store.templates.append(template)
        templateSaved = true
    }

    private func takePendingMeal() {
        guard let pending = navigation.pendingMeal else { return }
        navigation.pendingMeal = nil
        // Brouillon déjà validé et enregistré (ou effacé) : jamais deux fois le même repas.
        if let draftID = pending.draftID, !store.isLiveDraft(draftID) { return }
        // Repas préparé (onglet Préparer) sur un repas en cours : on demande, jamais d'addition sans le dire.
        // Un plat de Conseils s'ajoute, comme avant.
        if pending.draftID != nil && !items.isEmpty {
            replacingWith = pending
        } else {
            load(pending)
        }
    }

    private func load(_ pending: PendingMeal) {
        items += pending.lines.map { DraftItem(food: $0.food, quantity: $0.quantity, mode: $0.mode) }
        moment = pending.moment
        momentIsManual = true
        if let draftID = pending.draftID {
            pendingDraftID = draftID
            doneBolus = nil
            resugar = false
        }
    }

    private func reset() {
        keyboardFocused = false
        items = []
        pendingDraftID = nil
        glucose = nil
        glucoseFromSensor = false
        glucoseIsManual = false
        resugar = false
        doneBolus = nil
        bolusRoute = bolusRoute.afterSave
        moment = .suggested(for: .now)
        momentIsManual = false
        fillGlucoseFromSensor()
    }

    /// Recale le moment sur l'heure, sauf s'il a été choisi à la main ou si un repas
    /// est en cours de saisie (il ne doit pas changer sous les yeux).
    private func refreshMoment() {
        guard !momentIsManual, items.isEmpty else { return }
        let suggested = MealMoment.suggested(for: .now)
        if moment != suggested { moment = suggested }
    }
}

/// Totaux du jour en haut de l'écran Repas : journée, repas déjà pris et repas en cours.
private struct TodaySummary: View {
    @Environment(Store.self) private var store
    @Environment(AppNavigation.self) private var navigation
    let currentCarbs: Double
    let currentProtein: Double
    let currentKcal: Double
    let currentMoment: MealMoment

    var body: some View {
        let meals = store.meals(on: .now)
        let day = DayTotals(meals: meals)
        let goal = store.settings.proteinGoal
        let hasCurrent = currentCarbs > 0 || currentProtein > 0
        let carbs = day.carbs + currentCarbs
        let protein = day.protein + currentProtein
        let status = ProteinStatus(protein: protein, goal: goal)
        let kcal = day.kcal + currentKcal
        let kcalGoal = store.settings.energyNeeds?.goal

        Section {
            HStack(alignment: .top) {
                RingStat(value: "\(carbs.fr()) g", caption: "Glucides", progress: nil, color: Theme.carbs, track: Theme.carbsSoft)
                RingStat(
                    value: "\(protein.fr(0)) g",
                    caption: "sur \(goal.fr(0)) g",
                    progress: goal > 0 ? protein / goal : nil,
                    color: status.isAboveGoal ? Theme.warning : Theme.protein,
                    track: Theme.proteinSoft
                )
                RingStat(
                    value: kcal.fr(0),
                    caption: kcalGoal.map { "sur \($0.fr(0)) kcal" } ?? "kcal",
                    progress: kcalGoal.map { kcal / $0 },
                    color: kcalGoal.map { kcal > $0 ? Theme.warning : Theme.kcal } ?? Theme.kcal,
                    track: Theme.kcalSoft,
                    icon: .eaten
                )
            }
            .padding(.vertical, 8)

            ForEach(MealMoment.allCases) { moment in
                let momentMeals = meals.filter { $0.resolvedMoment == moment }
                if let first = momentMeals.first {
                    let totals = DayTotals(meals: momentMeals)
                    // Touché : ouvre Journée sur ce moment pour modifier les repas.
                    Button {
                        navigation.showInDay(first)
                    } label: {
                        HStack {
                            MomentLine(
                                title: moment.title,
                                carbs: totals.carbs,
                                protein: totals.protein,
                                highlighted: false
                            )
                            Image(systemName: "chevron.right")
                                .font(.footnote.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(.primary)
                }
            }

            if hasCurrent {
                MomentLine(
                    title: "\(currentMoment.emoji) Ce repas (en cours)",
                    carbs: currentCarbs,
                    protein: currentProtein,
                    highlighted: true
                )
            } else if meals.isEmpty {
                Text("Aucun repas enregistré aujourd'hui.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Aujourd'hui")
        } footer: {
            if hasCurrent {
                Text("Les totaux incluent le repas en cours, pas encore enregistré.")
            }
        }
    }
}

private struct TotalTile: View {
    let title: String
    let value: String
    let detail: String?
    let color: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title.bold())
                .monospacedDigit()
                .foregroundStyle(color)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Ligne « ☕️ Petit-déjeuner   45 g glucides · 12 g protéines ».
private struct MomentLine: View {
    let title: String
    let carbs: Double
    let protein: Double
    let highlighted: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(highlighted ? Font.subheadline.bold() : Font.subheadline)
            Spacer()
            Text("\(carbs.fr()) g gluc. · \(protein.fr(0)) g prot.")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(highlighted ? Color.accentColor : Color.secondary)
        }
    }
}

extension Binding where Value == Double {
    /// Quantité enregistrée (grammes ou nombre) telle qu'elle se saisit : en cl pour une boisson.
    func displayed(for food: Food, mode: QuantityMode) -> Binding<Double> {
        Binding(get: { food.displayQuantity(wrappedValue, mode) },
                set: { wrappedValue = food.storedQuantity($0, mode) })
    }
}

extension Binding where Value == Double? {
    /// Poids facultatif (portion, poids d'une unité) tel qu'il se saisit : en cl pour une boisson.
    func displayed(for food: Food) -> Binding<Double?> {
        Binding(get: { wrappedValue.map { food.displayQuantity($0, .grams) } },
                set: { wrappedValue = $0.map { food.storedQuantity($0, .grams) } })
    }
}

/// Choix « g » (« cl » pour une boisson) ou unité (« pièce », « verre »…) ; convertit la quantité au changement.
struct ModeMenu: View {
    let food: Food
    @Binding var quantity: Double
    @Binding var mode: QuantityMode

    var body: some View {
        if food.canCount, let unit = food.unit {
            Picker("Unité", selection: Binding(
                get: { mode },
                set: { newMode in
                    quantity = food.convert(quantity, from: mode, to: newMode)
                    mode = newMode
                }
            )) {
                Text(food.displayUnit(.grams)).tag(QuantityMode.grams)
                Text(unit.pluralized(for: quantity)).tag(QuantityMode.units)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        } else {
            Text(food.displayUnit(.grams))
                .foregroundStyle(.secondary)
        }
    }
}

struct PotassiumBadge: View {
    var body: some View {
        Text("K+")
            .font(.caption2.bold())
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(.white)
            .background(.orange, in: Capsule())
            .accessibilityLabel("Très riche en potassium")
    }
}

/// Choix d'un aliment par catégorie (ou par recherche), puis de la quantité.
struct FoodPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var creating = false
    @State private var scanning = false
    @State private var photographing = false
    @State private var searchingWeb = false
    /// Produit tout juste scanné : on enchaîne directement sur sa quantité.
    @State private var scanned: Food?
    @State private var path = NavigationPath()
    let onPick: (Food, Double, QuantityMode) -> Void

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if search.isEmpty {
                    Section {
                        Button {
                            scanning = true
                        } label: {
                            Label("Scanner un produit", systemImage: "barcode.viewfinder")
                        }
                        Button {
                            photographing = true
                        } label: {
                            Label("Photographier un aliment ou un plat", systemImage: "camera.fill")
                        }
                        .disabled(!FoodPhotoView.available(store.settings))
                        Button {
                            searchingWeb = true
                        } label: {
                            Label("Chercher sur Internet", systemImage: "globe")
                        }
                    }
                    if !store.favorites.isEmpty {
                        Section {
                            ForEach(store.favorites) { food in
                                FoodLink(food: food)
                            }
                        } header: {
                            Label("Favoris", systemImage: "star.fill")
                        }
                    }
                    Section("Catégories") {
                        ForEach(store.foodsByCategory(matching: "")) { group in
                            NavigationLink(value: group.category) {
                                HStack {
                                    Text(group.category.emoji)
                                    Text(group.category.label)
                                    Spacer()
                                    Text("\(group.foods.count)")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    let results = store.searchResults(search)
                    let groups = results.groups
                    // Aliments frais (table Ciqual) avant les produits scannés ou saisis.
                    if !results.fresh.isEmpty {
                        Section {
                            ForEach(results.fresh) { food in
                                FoodLink(food: food)
                            }
                        } header: {
                            Label("Frais (Ciqual)", systemImage: "leaf.fill")
                        } footer: {
                            Text("Valeurs de la table officielle \(FreshFoods.shortSource) pour 100 g. Choisis la forme mangée (crue, cuite à l'eau, vapeur…).")
                        }
                    }
                    ForEach(groups) { group in
                        Section(group.category.label) {
                            ForEach(group.foods) { food in
                                FoodLink(food: food)
                            }
                        }
                    }
                    Section {
                        Button {
                            searchingWeb = true
                        } label: {
                            Label("Chercher « \(search) » sur Internet", systemImage: "globe")
                        }
                    } footer: {
                        if groups.isEmpty && results.fresh.isEmpty {
                            Text("Pas dans tes aliments : l'app peut trouver ses valeurs sur Internet et l'enregistrer.")
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Rechercher un aliment")
            .navigationTitle("Ajouter un aliment")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: FoodCategory.self) { category in
                List {
                    ForEach(store.foodsByCategory(matching: "").first { $0.category == category }?.foods ?? []) { food in
                        FoodLink(food: food)
                    }
                }
                .navigationTitle(category.label)
                .navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(for: Food.self) { food in
                QuantityEntry(food: food) { quantity, mode in
                    store.keepFreshFood(food)
                    onPick(food, quantity, mode)
                    dismiss()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        creating = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $creating) {
                FoodEditor(food: Food(name: search, carbs: 0, protein: 0))
            }
            .sheet(isPresented: $scanning, onDismiss: {
                if let scanned {
                    path.append(scanned)
                    self.scanned = nil
                }
            }) {
                ProductScanView { scanned = $0 }
            }
            .sheet(isPresented: $photographing, onDismiss: {
                if let scanned {
                    path.append(scanned)
                    self.scanned = nil
                }
            }) {
                FoodPhotoView { scanned = $0 }
            }
            .sheet(isPresented: $searchingWeb, onDismiss: {
                if let scanned {
                    path.append(scanned)
                    self.scanned = nil
                }
            }) {
                FoodWebSearchView(query: search) { scanned = $0 }
            }
        }
    }
}

private struct FoodLink: View {
    let food: Food

    var body: some View {
        NavigationLink(value: food) {
            FoodRow(food: food)
        }
        .swipeActions(edge: .leading) {
            FavoriteButton(food: food)
        }
    }
}

/// Ajoute ou retire un aliment des favoris (action de balayage).
struct FavoriteButton: View {
    @Environment(Store.self) private var store
    let food: Food

    var body: some View {
        let favorite = store.isFavorite(food)
        Button {
            store.toggleFavorite(food)
        } label: {
            Label(favorite ? "Retirer des favoris" : "Favori", systemImage: favorite ? "star.slash" : "star.fill")
        }
        .tint(.yellow)
    }
}

/// Saisie de la quantité d'un aliment, en grammes ou en nombre.
struct QuantityEntry: View {
    @Environment(Store.self) private var store
    let food: Food
    let onAdd: (Double, QuantityMode) -> Void
    @State private var quantity: Double
    @State private var mode: QuantityMode
    @FocusState private var focused: Bool

    init(food: Food, onAdd: @escaping (Double, QuantityMode) -> Void) {
        self.food = food
        self.onAdd = onAdd
        _mode = State(initialValue: food.defaultMode)
        _quantity = State(initialValue: food.defaultQuantity(food.defaultMode))
    }

    private var item: MealItem { food.item(quantity: quantity, mode: mode) }

    var body: some View {
        Form {
            Section {
                if food.canCount, let unit = food.unit {
                    Picker("Saisie", selection: Binding(
                        get: { mode },
                        set: { newMode in
                            quantity = food.convert(quantity, from: mode, to: newMode)
                            mode = newMode
                        }
                    )) {
                        Text("En nombre").tag(QuantityMode.units)
                        Text(food.isDrink ? "En cl" : "En grammes").tag(QuantityMode.grams)
                    }
                    .pickerStyle(.segmented)

                    if mode == .units {
                        Stepper(value: $quantity, in: 0...100, step: 1) {
                            HStack {
                                TextField("0", value: $quantity, format: .number)
                                    .keyboardType(.decimalPad)
                                    .frame(width: 60)
                                    .focused($focused)
                                Text(unit.pluralized(for: quantity))
                            }
                        }
                    }
                }
                if mode == .grams {
                    HStack {
                        Text(food.isDrink ? "Volume" : "Poids")
                        Spacer()
                        TextField("0", value: $quantity.displayed(for: food, mode: mode), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .focused($focused)
                        Text(food.displayUnit(.grams))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                if mode == .units, let unitGrams = food.unitGrams, let unit = food.unit {
                    Text("1 \(unit) ≈ \(food.amountText(grams: unitGrams, digits: 0)), soit ≈ \(food.amountText(grams: item.grams, digits: 0)) au total.")
                }
            }

            Section("Apport") {
                LabeledContent("Glucides", value: "\(item.carbs.fr()) g")
                LabeledContent("Protéines", value: "\(item.protein.fr()) g")
                LabeledContent("Sel", value: "\(item.salt.fr(2)) g")
                LabeledContent("Calories", value: item.kcal.map { "\($0.fr(0)) kcal" } ?? "inconnues")
                if food.potassiumRich {
                    Label("Très riche en potassium : à consommer avec modération.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    onAdd(quantity, mode)
                } label: {
                    Label("Ajouter au repas", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(quantity <= 0)
            }
        }
        .navigationTitle(food.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                let favorite = store.isFavorite(food)
                Button {
                    store.toggleFavorite(food)
                } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(.yellow)
                }
                .accessibilityLabel(favorite ? "Retirer des favoris" : "Ajouter aux favoris")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("OK") { focused = false }
            }
        }
    }
}

/// « Dans la plage », « Haute »… à côté de la glycémie.
private struct GlucoseStatusPill: View {
    let value: Double
    let settings: Settings

    var body: some View {
        let (text, foreground, background): (String, Color, Color) =
            value < settings.glucoseUnit.hypoThreshold ? ("Hypo", Theme.danger, Theme.dangerSoft)
            : value < settings.rangeLow ? ("Basse", Theme.warning, Theme.warningSoft)
            : value <= settings.rangeHigh ? ("Dans la plage", Theme.good, Theme.goodSoft)
            : ("Haute", Theme.warning, Theme.warningSoft)
        Pill(text: text, foreground: foreground, background: background)
    }
}

/// Barre qui situe la glycémie : sous la plage, dans la plage cible, au-dessus.
private struct GlucoseGauge: View {
    let value: Double
    let settings: Settings

    var body: some View {
        let low = settings.rangeLow, high = settings.rangeHigh
        let digits = settings.glucoseUnit.fractionDigits

        VStack(spacing: 4) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        Theme.dangerSoft.frame(width: width * fraction(low))
                        Theme.goodSoft.frame(width: width * (fraction(high) - fraction(low)))
                        Theme.warningSoft
                    }
                    .clipShape(Capsule())
                    .frame(height: 8)
                    Circle()
                        .fill(Color.primary)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 3))
                        .frame(width: 18, height: 18)
                        .offset(x: width * fraction(value) - 9)
                }
                .frame(height: 18)
            }
            .frame(height: 18)
            HStack {
                Text(low.fr(digits))
                Spacer()
                Text("Cible \(settings.targetGlucose.fr(digits))")
                Spacer()
                Text(high.fr(digits))
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Glycémie \(value.fr(digits)), plage \(low.fr(digits)) à \(high.fr(digits))")
    }

    /// Position sur la barre, de 0 à 1. Échelle : de la moitié du seuil bas à la plage haute
    /// augmentée de 60 % de la largeur de la plage.
    private func fraction(_ x: Double) -> Double {
        let low = settings.rangeLow, high = settings.rangeHigh
        let minimum = low / 2, maximum = high + (high - low) * 0.6
        return min(max((x - minimum) / (maximum - minimum), 0), 1)
    }
}

/// Suit si la vue est visible dans la liste qui défile (iOS 18 et plus). Avant, seule l'apparition de la ligne entière
/// compte (onAppear / onDisappear de la ligne).
private struct ScrollVisibility: ViewModifier {
    @Binding var visible: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
        } else {
            content
        }
    }
}

/// Glycémie du capteur, gardée en haut de l'écran Repas quand la carte Glycémie sort par le défilement. Suit chaque
/// nouvelle mesure ; même mesure que la ligne Capteur de la carte (la plus récente, de moins de 15 min) : au-delà,
/// aucune valeur n'est affichée. L'âge passe en orange au-delà de 10 min.
private struct StickyGlucoseBar: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    /// Capteur déclaré défaillant : la barre montre la dernière mesure au doigt, jamais le capteur.
    var sensorFaulty = false
    var manualGlucose: Double?
    var manualAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let settings = store.settings
            Group {
                if sensorFaulty {
                    if let manualGlucose, let manualAt {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Au doigt")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(manualGlucose.fr(settings.glucoseUnit.fractionDigits))
                                .font(.system(size: 28, weight: .heavy, design: .rounded))
                            Text(settings.glucoseUnit.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.muted)
                            Spacer(minLength: 8)
                            Text(manualAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            GlucoseStatusPill(value: manualGlucose, settings: settings)
                        }
                    } else {
                        Label("Capteur déclaré défaillant : saisis ta glycémie au doigt ci-dessous", systemImage: "hand.point.up.left")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading,
                                                           now: context.date) {
                    let value = reading.value(in: settings.glucoseUnit)
                    let minutes = Int(context.date.timeIntervalSince(reading.date) / 60)
                    // Flèche de tendance : celle du capteur si elle est connue, sinon calculée sur les 10 à 20 dernières minutes.
                    let sensorArrow = libre.current.map { abs($0.reading.date.timeIntervalSince(reading.date)) < 120 ? $0.trendArrow : "" } ?? ""
                    let arrow = sensorArrow.isEmpty ? GlucoseTrendArrow.arrow(for: reading, in: store.glucoseReadings) : sensorArrow
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Capteur")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(value.fr(settings.glucoseUnit.fractionDigits))
                            .font(.system(size: 28, weight: .heavy, design: .rounded))
                        Text(settings.glucoseUnit.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.muted)
                        if !arrow.isEmpty {
                            Text(arrow)
                                .font(.system(size: 26, weight: .heavy, design: .rounded))
                                .accessibilityLabel(GlucoseTrendArrow.spoken(arrow))
                        }
                        Spacer(minLength: 8)
                        Text(minutes < 1 ? "à l'instant" : "il y a \(minutes) min")
                            .font(.caption)
                            .foregroundStyle(minutes > 10 ? .orange : .secondary)
                        GlucoseStatusPill(value: value, settings: settings)
                    }
                } else {
                    Label("Capteur : pas de mesure récente", systemImage: "sensor.tag.radiowaves.forward")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Flèche de tendance calculée d'après les mesures : pente entre la mesure affichée et une mesure du capteur prise
/// 8 à 20 min plus tôt. Mêmes seuils que les capteurs : 1 mg/dL par minute, 2 pour une variation rapide.
enum GlucoseTrendArrow {
    static func arrow(for reading: GlucoseReading, in readings: [GlucoseReading]) -> String {
        let earlier = readings.filter { $0.source.isSensor }
            .filter { (480...1200).contains(reading.date.timeIntervalSince($0.date)) }
            .min { abs(reading.date.timeIntervalSince($0.date) - 600) < abs(reading.date.timeIntervalSince($1.date) - 600) }
        guard let earlier else { return "" }
        let minutes = reading.date.timeIntervalSince(earlier.date) / 60
        let rate = (reading.value(in: .mgdl) - earlier.value(in: .mgdl)) / minutes
        guard rate.isFinite else { return "" }
        switch rate {
        case 2...: return "↑"
        case 1..<2: return "↗"
        case ..<(-2): return "↓"
        case (-2)...(-1): return "↘"
        default: return "→"
        }
    }

    static func spoken(_ arrow: String) -> String {
        switch arrow {
        case "↑": "en hausse rapide"
        case "↗": "en hausse"
        case "↓": "en baisse rapide"
        case "↘": "en baisse"
        default: "stable"
        }
    }
}

/// « Ne rien couper, d'autres plats arrivent » (04/12/2026) : rappel 30 min plus tard pour saisir la suite du repas.
enum MealFollowUpReminder {
    static let identifier = "glucoprot.mealFollowUp"

    static func schedule(after delay: TimeInterval = 30 * 60) {
        let content = UNMutableNotificationContent()
        content.title = "Suite du repas"
        content.body = "Saisis la suite de ton repas dans Gluciprote : la dose sera recalculée avec ce que Loop a déjà envoyé."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }
}
