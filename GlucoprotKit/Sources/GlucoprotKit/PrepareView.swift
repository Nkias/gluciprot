import SwiftUI

/// Onglet Préparer : composer un repas à l'avance (à 10 h pour midi), voir le bolus prévu avec la glycémie
/// du moment, puis le valider vers l'écran Repas 20 à 30 min avant de manger. Les repas favoris et les
/// modèles féculent · viande · légume y sont rangés, prêts à servir de point de départ.
struct PrepareView: View {
    private enum Route: Hashable {
        case draft(UUID)
        case model(UUID)
    }

    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @Environment(AppNavigation.self) private var navigation
    @State private var path: [Route] = []
    @State private var insulinOnBoard: Double?
    @State private var now = Date.now
    @State private var pickingModel: MealModel?
    @State private var managingTemplates = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                todaySection
                tomorrowSection
                modelsSection
                ForEach([MealTemplate.Kind.favorite, .repeatable]) { kind in
                    let templates = store.templates(firstFor: MealMoment.suggested(for: now), kind: kind)
                    if !templates.isEmpty {
                        templatesSection(kind, templates)
                    }
                }
                if !store.templates.isEmpty {
                    Section {
                        Button {
                            managingTemplates = true
                        } label: {
                            Label("Gérer les repas favoris et types", systemImage: "slider.horizontal.3")
                        }
                    }
                }
            }
            .themedList()
            .navigationTitle("Préparer")
            .menuButton()
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .draft(let id): DraftEditor(draftID: id)
                case .model(let id): MealModelEditor(modelID: id)
                }
            }
            .liveBolusInputs(insulinOnBoard: $insulinOnBoard, now: $now)
            .onAppear { store.purgeExpiredDrafts() }
            .sheet(item: $pickingModel) { model in
                MealModelPickSheet(model: model) { draft in path.append(.draft(draft.id)) }
            }
            .sheet(isPresented: $managingTemplates) {
                TemplatesView()
            }
        }
    }

    private var drafts: [MealDraft] {
        store.liveDrafts(now: now).filter { $0.isFor(now) }
    }

    /// Préparés la veille pour demain.
    private var tomorrowDrafts: [MealDraft] {
        store.liveDrafts(now: now).filter { !$0.isFor(now) }
    }

    @ViewBuilder
    private var tomorrowSection: some View {
        if !tomorrowDrafts.isEmpty {
            Section("Demain") {
                ForEach(tomorrowDrafts) { draft in
                    Button {
                        path.append(.draft(draft.id))
                    } label: {
                        HStack {
                            Text("\(draft.moment.emoji) \(draft.title)")
                            Spacer()
                            Text("\(store.carbs(of: draft.entries).fr()) g")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { offsets in
                    for id in offsets.map({ tomorrowDrafts[$0].id }) { store.deleteDraft(id) }
                }
            }
        }
    }

    private var todaySection: some View {
        Section {
            ForEach(drafts) { draft in
                DraftRow(draft: draft, insulinOnBoard: insulinOnBoard, now: now) {
                    path.append(.draft(draft.id))
                } onValidate: {
                    navigation.sendToMeal(store.pendingMeal(for: draft))
                }
            }
            .onDelete { offsets in
                for id in offsets.map({ drafts[$0].id }) { store.deleteDraft(id) }
            }
            Button {
                let draft = store.addDraft(moment: MealMoment.suggested(for: .now), entries: [])
                path.append(.draft(draft.id))
            } label: {
                Label("Préparer un repas", systemImage: "plus")
            }
            .buttonStyle(SoftButtonStyle(filled: drafts.isEmpty))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        } header: {
            Text("Aujourd'hui")
        } footer: {
            Text("Un repas préparé n'est ni compté ni envoyé à Loop. S'il n'a pas servi, il s'efface à 3 h du matin. Pour préparer celui de demain, choisis « Demain » dans le repas.")
        }
    }

    private var modelsSection: some View {
        Section {
            ForEach(store.mealModels) { model in
                HStack {
                    Button {
                        pickingModel = model
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.name)
                                .font(.headline)
                            Text(model.slots.map { slot in
                                "\(slot.kind.emoji) \(slot.options.count)"
                            }.joined(separator: "  ") + (model.extras.isEmpty ? "" : "  + \(model.extras.count) extra\(model.extras.count > 1 ? "s" : "")"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                    Button {
                        path.append(.model(model.id))
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Modifier le modèle")
                }
            }
            Button {
                let model = MealModel.empty(name: store.mealModels.isEmpty ? "Féculent · viande · légume" : "Nouveau modèle")
                store.mealModels.append(model)
                path.append(.model(model.id))
            } label: {
                Label(store.mealModels.isEmpty ? "Créer mon modèle féculent · viande · légume" : "Nouveau modèle", systemImage: "square.grid.3x1.below.line.grid.1x2")
            }
        } header: {
            Text("Mes modèles")
        } footer: {
            Text("Touche un modèle pour choisir le féculent, la viande et le légume du jour ; le crayon règle les aliments et leurs quantités habituelles.")
        }
    }

    private func templatesSection(_ kind: MealTemplate.Kind, _ templates: [MealTemplate]) -> some View {
        Section {
            ForEach(templates) { template in
                Button {
                    let draft = store.addDraft(moment: template.moment, entries: template.entries, name: template.name)
                    path.append(.draft(draft.id))
                } label: {
                    HStack {
                        Text("\(template.moment.emoji) \(template.name)")
                        Spacer()
                        Text("\(store.carbs(of: template.entries).fr()) g")
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Label(kind.title, systemImage: kind.symbol)
        } footer: {
            Text("Touche un repas pour en faire un brouillon d'aujourd'hui, à ajuster.")
        }
    }
}

/// Brouillon du jour : moment, glucides, bolus prévu avec la glycémie actuelle, bouton Valider.
private struct DraftRow: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    let draft: MealDraft
    let insulinOnBoard: Double?
    let now: Date
    let onOpen: () -> Void
    let onValidate: () -> Void

    var body: some View {
        let carbs = store.carbs(of: draft.entries)
        HStack(spacing: 12) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(draft.moment.emoji) \(draft.title)")
                        .font(.headline)
                    Text(draft.entries.isEmpty ? "Aucun aliment" : "\(draft.entries.count) aliment\(draft.entries.count > 1 ? "s" : "") · \(carbs.fr()) g glucides")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if store.settings.tracksGlucose && !draft.entries.isEmpty {
                        Text(insulinOnBoard == nil ? "Calcul du bolus…" : preview(carbs: carbs).summary(settings: store.settings))
                            .font(.subheadline.bold())
                            .foregroundStyle(Theme.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            Button("Valider", action: onValidate)
                .buttonStyle(.borderedProminent)
                .disabled(draft.entries.isEmpty)
        }
        .padding(.vertical, 4)
    }

    private func preview(carbs: Double) -> BolusPreview {
        let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading, now: now)
        return BolusPreview.make(carbs: carbs, reading: reading, settings: store.settings,
                                 insulinOnBoard: insulinOnBoard ?? 0, meals: store.insulinMeals, now: now)
    }
}

/// En tête de l'écran Repas : le repas préparé du moment, à valider d'une touche ; plusieurs : renvoi vers Préparer.
struct PreparedMealBanner: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @Environment(AppNavigation.self) private var navigation
    let moment: MealMoment
    let insulinOnBoard: Double?

    var body: some View {
        let drafts = Store.draftsForBanner(store.liveDrafts(), moment: moment, now: .now).filter { !$0.entries.isEmpty }
        if let draft = drafts.first {
            Section {
                if drafts.count == 1 {
                    Button {
                        navigation.sendToMeal(store.pendingMeal(for: draft))
                    } label: {
                        HStack {
                            Text("\(draft.moment.emoji) \(draft.title) préparé · \(text(for: draft))")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("Valider")
                                .bold()
                        }
                    }
                } else {
                    Button {
                        navigation.tab = .prepare
                    } label: {
                        HStack {
                            Label("\(drafts.count) repas préparés", systemImage: "list.bullet.clipboard")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("Voir")
                                .bold()
                        }
                    }
                }
            }
            .foregroundStyle(Theme.accent)
            .listRowBackground(Theme.accentSoft)
        }
    }

    /// « 85 g · ≈ 6,5 U » ; sans glycémie récente ou en hypo, les glucides seuls.
    private func text(for draft: MealDraft) -> String {
        let carbs = store.carbs(of: draft.entries)
        guard store.settings.tracksGlucose, let insulinOnBoard else { return "\(carbs.fr()) g" }
        let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading)
        guard case let .result(result, _, _) = BolusPreview.make(carbs: carbs, reading: reading, settings: store.settings,
                                                                 insulinOnBoard: insulinOnBoard, meals: store.insulinMeals),
              !result.isWithheld else { return "\(carbs.fr()) g" }
        return "\(carbs.fr()) g · ≈ \(result.total.fr(store.settings.bolusDigits)) U"
    }
}
