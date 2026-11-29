import SwiftUI

/// Choix du jour dans un modèle féculent · viande · légume : un aliment par case, quantité habituelle
/// déjà remplie. « Préparer » en fait un brouillon, à ajuster ensuite.
struct MealModelPickSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Les aliments choisis ici hors de la liste de la case y sont ajoutés, et le modèle enregistré.
    @State var model: MealModel
    /// Brouillon créé, ouvert ensuite dans son éditeur.
    let onPrepared: (MealDraft) -> Void
    @State private var choice: [MealModel.Slot.Kind: Int?] = [:]
    @State private var moment = MealMoment.suggested(for: .now)
    /// Case dont on choisit l'aliment dans toute la liste des aliments.
    @State private var pickingFor: MealModel.Slot.Kind?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Moment", selection: $moment) {
                        ForEach(MealMoment.allCases) { Text($0.title).tag($0) }
                    }
                }
                ForEach(model.slots, id: \.kind) { slot in
                    Section {
                        if !slot.options.isEmpty {
                            Picker(slot.kind.title, selection: Binding(get: { choice[slot.kind] ?? nil }, set: { choice[slot.kind] = $0 })) {
                                Text("Aucun").tag(Int?.none)
                                ForEach(slot.options.indices, id: \.self) { index in
                                    Text(label(slot.options[index])).tag(Int?.some(index))
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                        Button {
                            pickingFor = slot.kind
                        } label: {
                            Label(slot.options.isEmpty ? "Choisir \(slot.kind.withArticle)" : "Autre \(slot.kind.title.lowercased())…",
                                  systemImage: "plus.circle")
                        }
                    } header: {
                        Text("\(slot.kind.emoji) \(slot.kind.title)")
                    } footer: {
                        if slot.options.isEmpty {
                            Text("L'aliment choisi est gardé dans le modèle, avec sa quantité, pour la prochaine fois.")
                        }
                    }
                }
                if !model.extras.isEmpty {
                    Section("Toujours ajoutés") {
                        ForEach(model.extras, id: \.self) { Text(label($0)) }
                    }
                }
                Section {
                    let entries = model.entries(choosing: choice)
                    Text("\(store.carbs(of: entries).fr()) g glucides")
                        .font(.headline)
                }
            }
            .themedList()
            .navigationTitle(model.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Préparer") {
                        let draft = store.addDraft(moment: moment, entries: model.entries(choosing: choice))
                        dismiss()
                        onPrepared(draft)
                    }
                    .disabled(model.entries(choosing: choice).isEmpty)
                }
            }
            .onAppear {
                choice = model.defaultChoice
                if let moment = model.moment { self.moment = moment }
            }
            .sheet(isPresented: Binding(get: { pickingFor != nil }, set: { if !$0 { pickingFor = nil } })) {
                FoodPicker { food, quantity, mode in
                    guard let kind = pickingFor else { return }
                    choose(MealTemplate.Entry(foodID: food.id, quantity: quantity, mode: mode), for: kind)
                }
            }
        }
    }

    /// Coché pour aujourd'hui et gardé dans le modèle enregistré.
    private func choose(_ entry: MealTemplate.Entry, for kind: MealModel.Slot.Kind) {
        guard let index = model.add(entry, to: kind) else { return }
        choice[kind] = index
        if let stored = store.mealModels.firstIndex(where: { $0.id == model.id }) {
            store.mealModels[stored] = model
        }
    }

    private func label(_ entry: MealTemplate.Entry) -> String {
        guard let food = store.foods.first(where: { $0.id == entry.foodID }) else { return "Aliment supprimé" }
        let item = food.item(quantity: entry.quantity, mode: entry.mode)
        return "\(food.name) · \(item.quantityText) · \(item.carbs.fr()) g"
    }
}

/// Réglage d'un modèle : les aliments possibles de chaque case avec leur quantité habituelle,
/// celui proposé d'office (étoile), et les extras ajoutés à chaque fois.
struct MealModelEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let modelID: UUID
    @State private var model: MealModel?
    /// Case qui reçoit l'aliment choisi ; nil : les extras.
    @State private var pickingFor: MealModel.Slot.Kind??

    var body: some View {
        Group {
            if let binding = Binding($model) {
                form(binding)
            } else {
                ContentUnavailableView("Modèle introuvable", systemImage: "square.grid.3x1.below.line.grid.1x2")
            }
        }
        .navigationTitle(model?.name ?? "Modèle")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if model == nil { model = store.mealModels.first { $0.id == modelID } } }
        .onDisappear(perform: persist)
        .onChange(of: scenePhase) { _, phase in if phase != .active { persist() } }
    }

    private func form(_ model: Binding<MealModel>) -> some View {
        Form {
            Section {
                TextField("Nom", text: model.name)
                Picker("Moment proposé", selection: model.moment) {
                    Text("Selon l'heure").tag(MealMoment?.none)
                    ForEach(MealMoment.allCases) { Text($0.title).tag(MealMoment?.some($0)) }
                }
            }
            ForEach(model.slots.indices, id: \.self) { index in
                let slot = model.wrappedValue.slots[index]
                Section {
                    ForEach(slot.options.indices, id: \.self) { option in
                        HStack {
                            Button {
                                model.wrappedValue.slots[index].defaultIndex = slot.defaultIndex == option ? nil : option
                            } label: {
                                Image(systemName: slot.defaultIndex == option ? "star.fill" : "star")
                                    .foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Proposé d'office")
                            OptionRow(entry: optionBinding(model, slot: index, option: option))
                        }
                    }
                    .onDelete { offsets in removeOptions(offsets, slot: index, model: model) }
                    Button {
                        pickingFor = .some(slot.kind)
                    } label: {
                        Label("Ajouter \(slot.kind.withArticle)", systemImage: "plus")
                    }
                } header: {
                    Text("\(slot.kind.emoji) \(slot.kind.title)")
                } footer: {
                    Text("L'étoile marque l'aliment proposé d'office. Sans étoile, la case est vide par défaut.")
                }
            }
            Section {
                ForEach(model.extras.indices, id: \.self) { index in
                    OptionRow(entry: extraBinding(model, index: index))
                }
                .onDelete { model.wrappedValue.extras.remove(atOffsets: $0) }
                Button {
                    pickingFor = .some(nil)
                } label: {
                    Label("Ajouter un extra", systemImage: "plus")
                }
            } header: {
                Text("Toujours ajoutés")
            } footer: {
                Text("Pain, sauce, dessert… ajoutés à chaque repas préparé avec ce modèle.")
            }
            Section {
                Button("Supprimer le modèle", role: .destructive) {
                    store.deleteMealModel(modelID)
                    self.model = nil
                    dismiss()
                }
            }
        }
        .themedList()
        .sheet(isPresented: Binding(get: { pickingFor != nil }, set: { if !$0 { pickingFor = nil } })) {
            FoodPicker { food, quantity, mode in
                let entry = MealTemplate.Entry(foodID: food.id, quantity: quantity, mode: mode)
                switch pickingFor {
                case .some(.some(let kind)):
                    if let index = model.wrappedValue.slots.firstIndex(where: { $0.kind == kind }) {
                        model.wrappedValue.slots[index].options.append(entry)
                        // Premier aliment de la case : proposé d'office.
                        if model.wrappedValue.slots[index].defaultIndex == nil && model.wrappedValue.slots[index].options.count == 1 {
                            model.wrappedValue.slots[index].defaultIndex = 0
                        }
                    }
                case .some(.none):
                    model.wrappedValue.extras.append(entry)
                case .none:
                    break
                }
            }
        }
    }

    /// L'étoile suit son aliment quand une ligne au-dessus est retirée.
    private func removeOptions(_ offsets: IndexSet, slot index: Int, model: Binding<MealModel>) {
        var slot = model.wrappedValue.slots[index]
        let starred = slot.defaultIndex.map { slot.options.indices.contains($0) ? slot.options[$0] : nil } ?? nil
        let removedStar = slot.defaultIndex.map { offsets.contains($0) } ?? false
        slot.options.remove(atOffsets: offsets)
        slot.defaultIndex = removedStar ? nil : starred.flatMap { entry in slot.options.firstIndex(of: entry) }
        model.wrappedValue.slots[index] = slot
    }

    /// Gardés contre une ligne supprimée pendant que la vue se redessine (sinon « Index out of range »).
    private static let removedEntry = MealTemplate.Entry(foodID: UUID(), quantity: 0, mode: .grams)

    private func optionBinding(_ model: Binding<MealModel>, slot: Int, option: Int) -> Binding<MealTemplate.Entry> {
        func exists() -> Bool {
            model.wrappedValue.slots.indices.contains(slot) && model.wrappedValue.slots[slot].options.indices.contains(option)
        }
        return Binding(get: { exists() ? model.wrappedValue.slots[slot].options[option] : Self.removedEntry },
                       set: { if exists() { model.wrappedValue.slots[slot].options[option] = $0 } })
    }

    private func extraBinding(_ model: Binding<MealModel>, index: Int) -> Binding<MealTemplate.Entry> {
        Binding(get: { model.wrappedValue.extras.indices.contains(index) ? model.wrappedValue.extras[index] : Self.removedEntry },
                set: { if model.wrappedValue.extras.indices.contains(index) { model.wrappedValue.extras[index] = $0 } })
    }

    private func persist() {
        guard let model, let index = store.mealModels.firstIndex(where: { $0.id == model.id }),
              store.mealModels[index] != model else { return }
        store.mealModels[index] = model
    }
}

/// Aliment d'un modèle avec sa quantité habituelle.
private struct OptionRow: View {
    @Environment(Store.self) private var store
    @Binding var entry: MealTemplate.Entry

    var body: some View {
        if let food = store.foods.first(where: { $0.id == entry.foodID }) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(food.name)
                    Text("\(food.item(quantity: entry.quantity, mode: entry.mode).carbs.fr()) g glucides")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("0", value: $entry.quantity.displayed(for: food, mode: entry.mode), format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 56)
                ModeMenu(food: food, quantity: $entry.quantity, mode: $entry.mode)
            }
        } else {
            Text("Aliment supprimé")
                .foregroundStyle(.secondary)
        }
    }
}
