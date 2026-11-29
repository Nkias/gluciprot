import SwiftUI

/// Recherche d'un aliment sur Internet par son nom : Open Food Facts (gratuit, sans clé) pour
/// les produits, et en option Claude, qui cherche sur le web les valeurs d'un plat introuvable.
/// Le résultat choisi ouvre la fiche aliment pré-remplie, à vérifier avant d'enregistrer.
struct FoodWebSearchView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Appelé avec l'aliment enregistré.
    var onSave: ((Food) -> Void)?

    @State private var query: String

    init(query: String = "", onSave: ((Food) -> Void)? = nil) {
        self.onSave = onSave
        _query = State(initialValue: query)
    }
    /// Recherche dont les résultats sont affichés.
    @State private var searchedQuery: String?
    @State private var results: [OpenFoodFacts.Product] = []
    @State private var searching = false
    @State private var askingClaude = false
    @State private var error: String?
    /// Fiche à vérifier, avec l'origine de ses valeurs.
    @State private var draft: (food: Food, note: String)?

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if let draft {
            FoodEditor(food: draft.food, note: draft.note, onSave: onSave)
        } else {
            NavigationStack {
                form
                    .themedList()
                    .navigationTitle("Chercher sur Internet")
                    .task {
                        if searchedQuery == nil && !trimmedQuery.isEmpty { await search() }
                    }
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Annuler") { dismiss() }
                        }
                    }
            }
        }
    }

    private var form: some View {
        List {
            Section {
                TextField("Ex. bun bao, yaourt grec, wrap poulet…", text: $query)
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                Button {
                    Task { await search() }
                } label: {
                    Label("Chercher", systemImage: "magnifyingglass")
                }
                .disabled(trimmedQuery.isEmpty || searching || askingClaude)
            } header: {
                Text("Aliment ou plat")
            } footer: {
                Text("Recherche dans Open Food Facts, une base gratuite de produits alimentaires du monde entier, alimentée par ses utilisateurs.")
            }

            if searching {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Recherche sur Internet…").foregroundStyle(.secondary)
                    }
                }
            } else if let searchedQuery {
                if results.isEmpty {
                    Section {
                        Text("Rien trouvé pour « \(searchedQuery) ». Essaie un autre nom (en anglais aussi : « bao bun »).")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(results) { product in
                            Button {
                                draft = (product.food, "Valeurs trouvées sur Internet dans Open Food Facts, pour « \(product.name) ». Vérifie-les, puis ajuste le nom, la catégorie ou la portion avant d'enregistrer.")
                            } label: {
                                ProductResultRow(product: product)
                            }
                            .tint(.primary)
                        }
                    } header: {
                        Text("Résultats · Open Food Facts")
                    } footer: {
                        Text("Touche un résultat : sa fiche s'ouvre pré-remplie et tu peux tout modifier avant de l'enregistrer dans tes aliments.")
                    }
                }
            }

            if FoodPhotoView.available(store.settings) {
                Section {
                    Button {
                        Task { await askClaude() }
                    } label: {
                        if askingClaude {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("L'IA cherche sur le web…")
                            }
                        } else {
                            Label("Demander à l'IA de chercher sur le web", systemImage: "sparkles")
                        }
                    }
                    .disabled(trimmedQuery.isEmpty || searching || askingClaude)
                } header: {
                    Text("Pas trouvé ?")
                } footer: {
                    Text("Facultatif. Pour un plat absent de la base (plat de restaurant, spécialité) : L'IA lit plusieurs sites et en tire une estimation. Quelques centimes avec ta clé, environ 30 secondes.")
                }
            }

            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func search() async {
        let text = trimmedQuery
        guard !text.isEmpty else { return }
        searching = true
        error = nil
        defer { searching = false }
        do {
            results = try await OpenFoodFacts.search(text)
            searchedQuery = text
        } catch {
            self.error = "La recherche n'a pas abouti (pas de connexion ?)."
        }
    }

    private func askClaude() async {
        let text = trimmedQuery
        guard !text.isEmpty else { return }
        guard let config = AIConfig.current(store.settings, tier: .sonnet) else {
            error = AIConfig.missingKeyMessage
            return
        }
        askingClaude = true
        error = nil
        let result = await FoodWebSearch.ask(text, config: config)
        askingClaude = false
        switch result {
        case .success(let found):
            ClaudeHistory.shared.add(.food(found.estimate, details: "Recherche sur le web : \(text)", model: .sonnet, provider: config.provider))
            var note = "Valeurs trouvées sur le web par l'IA (confiance \(found.estimate.confidence)). Vérifie-les avant d'enregistrer."
            if !found.estimate.notes.isEmpty { note += " \(found.estimate.notes)" }
            let sites = found.sources.compactMap { URL(string: $0)?.host() }
            if !sites.isEmpty { note += " Sources : \(Array(Set(sites)).sorted().joined(separator: ", "))." }
            draft = (found.estimate.food, note)
        case .failure(let failure):
            error = failure.text
        }
    }
}

/// Produit trouvé : valeurs pour 100 g et, si la portion est connue, pour une portion.
private struct ProductResultRow: View {
    let product: OpenFoodFacts.Product

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(product.name)
            Text("100 g : \(values(per: 100))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let serving = product.servingGrams, serving > 0 {
                Text("1 portion (\(serving.fr(0)) g) : \(values(per: serving))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func values(per grams: Double) -> String {
        var parts = [
            "\(((product.carbs ?? 0) * grams / 100).fr(0)) g glucides",
            "\(((product.protein ?? 0) * grams / 100).fr(0)) g protéines",
        ]
        if let kcal = product.kcal { parts.append("\((kcal * grams / 100).fr(0)) kcal") }
        return parts.joined(separator: " · ")
    }
}

/// Claude cherche sur le web les valeurs nutritionnelles d'un aliment ou d'un plat.
enum FoodWebSearch {
    struct Found {
        var estimate: FoodPhotoEstimate
        var sources: [String]
    }

    static func ask(_ query: String, config: AIConfig) async -> Result<Found, AIError> {
        let request = AIRequest(
            system: systemPrompt,
            parts: [.text("Aliment ou plat à chercher : \(String(query.prefix(200)))")],
            webSearch: true,
            effort: .low,
            maxTokens: 8000,
            timeout: 180
        )
        let provider = config.provider
        switch await AIClient.send(request, config: config.with(tier: .sonnet)) {
        case .failure(let error):
            return .failure(error)
        case .success(let reply):
            if reply.truncated {
                return .failure(.message("Réponse de \(provider.shortName) incomplète : réessaie, ou saisis les valeurs à la main."))
            }
            return parse(reply, provider: provider)
        }
    }

    /// Le JSON final est dans le texte qui suit la dernière recherche : de la première « { » à la dernière « } ».
    private static func parse(_ reply: AIReply, provider: AIProvider) -> Result<Found, AIError> {
        let text = reply.text
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            return .failure(.message("\(provider.shortName) n'a pas trouvé de valeurs pour cet aliment."))
        }
        let jsonData = Data(text[start...end].utf8)
        struct Sources: Decodable { var sources: [String]? }
        guard let estimate = try? JSONDecoder().decode(FoodPhotoEstimate.self, from: jsonData) else {
            return .failure(.message("Réponse de \(provider.shortName) illisible."))
        }
        var sources = (try? JSONDecoder().decode(Sources.self, from: jsonData))?.sources ?? []
        for url in reply.sources where !sources.contains(url) { sources.append(url) }
        return .success(Found(estimate: estimate, sources: sources))
    }

    private static let systemPrompt = """
        Tu aides une personne diabétique à créer la fiche d'un aliment pour la réutiliser dans ses repas. \
        Elle vérifiera la fiche avant de l'enregistrer : sois honnête sur l'incertitude.

        Cherche sur le web les valeurs nutritionnelles de l'aliment ou du plat demandé (tables nutritionnelles, \
        Ciqual, fiches produits, sites de nutrition). Croise au moins deux sources si possible. \
        Valeurs pour 100 g de l'aliment tel qu'il se mange (cuit, prêt à servir).

        Termine ta réponse par un seul objet JSON, sans texte après, avec exactement ces clés :
        - name : nom court en français.
        - category : une valeur parmi \(FoodCategory.allCases.map(\.rawValue).joined(separator: ", ")).
        - carbs_per_100g, protein_per_100g, kcal_per_100g, salt_per_100g, fat_per_100g (lipides totaux), sat_fat_per_100g, fiber_per_100g : nombres (0 si inconnu).
        - serving_grams : poids d'une portion habituelle, en grammes.
        - unit et unit_grams : si l'aliment se compte (pièce, part, bol), l'unité en français et son poids en grammes ; sinon null.
        - confidence : haute, moyenne ou faible.
        - notes : une ou deux phrases sur ce qui fait varier les valeurs (garniture, recette, taille).
        - sources : liste des adresses des pages utilisées.
        """
}
