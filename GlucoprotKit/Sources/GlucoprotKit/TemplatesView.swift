import SwiftUI

/// Repas favoris (qui reviennent souvent) et repas types (à refaire bientôt), classés par moment.
struct TemplatesView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var kind = MealTemplate.Kind.favorite

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Sorte", selection: $kind) {
                        ForEach(MealTemplate.Kind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    switch kind {
                    case .favorite: Text("Les repas qui reviennent souvent.")
                    case .repeatable: Text("Les repas à remanger bientôt, comme les restes du dîner pour le lendemain midi.")
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                ForEach(MealMoment.allCases) { moment in
                    let templates = store.templates(firstFor: moment, kind: kind).filter { $0.moment == moment }
                    if !templates.isEmpty {
                        Section(moment.title) {
                            ForEach(templates) { template in
                                NavigationLink {
                                    TemplateEditor(templateID: template.id)
                                } label: {
                                    TemplateRow(template: template)
                                }
                            }
                            .onDelete { offsets in
                                let ids = Set(offsets.map { templates[$0].id })
                                store.templates.removeAll { ids.contains($0.id) }
                            }
                        }
                    }
                }
            }
            .overlay {
                if !store.templates.contains(where: { $0.kind == kind }) {
                    ContentUnavailableView(
                        "Aucun \(kind.singular)",
                        systemImage: kind.symbol,
                        description: Text("Compose un repas puis touche « Garder comme favori », dans l'écran Repas, un brouillon de Préparer ou un repas passé de Journée.")
                    )
                }
            }
            .navigationTitle("Repas favoris et types")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }
}

private struct TemplateRow: View {
    @Environment(Store.self) private var store
    let template: MealTemplate

    var body: some View {
        let items = store.items(of: template)
        let carbs = items.reduce(0) { $0 + $1.carbs }
        let protein = items.reduce(0) { $0 + $1.protein }
        VStack(alignment: .leading, spacing: 2) {
            Text(template.name)
            Text("\(carbs.fr()) g glucides · \(protein.fr(0)) g protéines")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(items.map { "\($0.foodName) : \($0.quantityText)" }.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}

/// Modification du nom, du moment, des aliments et des quantités d'un repas favori.
private struct TemplateEditor: View {
    @Environment(Store.self) private var store
    @State private var showingPicker = false
    @FocusState private var keyboardFocused: Bool
    let templateID: UUID

    var body: some View {
        @Bindable var store = store
        if let index = store.templates.firstIndex(where: { $0.id == templateID }) {
            let template = store.templates[index]
            let resolved = store.resolve(template)
            let items = resolved.map(\.item)
            Form {
                Section {
                    TextField("Nom", text: $store.templates[index].name)
                    Picker("Sorte", selection: $store.templates[index].kind) {
                        ForEach(MealTemplate.Kind.allCases) { Text($0 == .favorite ? "Repas favori" : "Repas type").tag($0) }
                    }
                    Picker("Moment", selection: $store.templates[index].moment) {
                        ForEach(MealMoment.allCases) { moment in
                            Text(moment.title).tag(moment)
                        }
                    }
                }

                Section {
                    ForEach(resolved) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(line.food.name)
                                Spacer()
                                TextField("0", value: Binding(
                                    get: { line.food.displayQuantity(store.templates[index].entries[line.index].quantity, line.entry.mode) },
                                    set: { if $0 > 0 { store.templates[index].entries[line.index].quantity = line.food.storedQuantity($0, line.entry.mode) } }
                                ), format: .number)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 70)
                                    .focused($keyboardFocused)
                                Text(line.entry.mode == .units ? line.food.unitLabel(.units).pluralized(for: line.entry.quantity) : line.food.displayUnit(.grams))
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(line.item.carbs.fr()) g glucides · \(line.item.protein.fr()) g protéines")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        let entryIndexes = IndexSet(offsets.map { resolved[$0].index })
                        store.templates[index].entries.remove(atOffsets: entryIndexes)
                    }

                    Button {
                        showingPicker = true
                    } label: {
                        Label("Ajouter un aliment", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Aliments")
                } footer: {
                    Text("Change une quantité, glisse vers la gauche pour retirer un aliment. Au moment du repas, tu peux encore tout ajuster dans l'écran Repas.")
                }

                Section("Totaux") {
                    LabeledContent("Glucides", value: "\(items.reduce(0) { $0 + $1.carbs }.fr()) g")
                    LabeledContent("Protéines", value: "\(items.reduce(0) { $0 + $1.protein }.fr()) g")
                    LabeledContent("Calories", value: "\(items.reduce(0) { $0 + ($1.kcal ?? 0) }.fr(0)) kcal")
                }
            }
            .navigationTitle(template.name)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { keyboardFocused = false }
                }
            }
            .sheet(isPresented: $showingPicker) {
                FoodPicker { food, quantity, mode in
                    store.templates[index].entries.append(MealTemplate.Entry(foodID: food.id, quantity: quantity, mode: mode))
                }
            }
        }
    }
}
