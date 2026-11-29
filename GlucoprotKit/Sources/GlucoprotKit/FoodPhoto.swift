import PhotosUI
import SwiftUI
import UIKit

/// Fiche d'aliment estimée par Claude à partir d'une photo (plat maison, fruit, produit…).
struct FoodPhotoEstimate: Decodable {
    var name: String
    var category: String
    var carbsPer100g: Double
    var proteinPer100g: Double
    var kcalPer100g: Double
    var saltPer100g: Double
    /// Absent des réponses d'avant la 3.13.
    var fatPer100g: Double?
    var satFatPer100g: Double
    var fiberPer100g: Double
    /// Portion habituelle en grammes.
    var servingGrams: Double
    /// Unité de comptage (« pièce », « bol »…) et son poids, ou nil si l'aliment se pèse.
    var unit: String?
    var unitGrams: Double?
    var confidence: String
    var notes: String

    enum CodingKeys: String, CodingKey {
        case name, category, unit, confidence, notes
        case carbsPer100g = "carbs_per_100g"
        case proteinPer100g = "protein_per_100g"
        case kcalPer100g = "kcal_per_100g"
        case saltPer100g = "salt_per_100g"
        case fatPer100g = "fat_per_100g"
        case satFatPer100g = "sat_fat_per_100g"
        case fiberPer100g = "fiber_per_100g"
        case servingGrams = "serving_grams"
        case unitGrams = "unit_grams"
    }
}

extension FoodPhotoEstimate {
    /// Fiche aliment tirée de l'estimation, valeurs bornées à des plages plausibles.
    var food: Food {
        let estimate = self
        func per100(_ value: Double) -> Double { (min(max(0, value), 100) * 10).rounded() / 10 }
        var food = Food(
            name: estimate.name,
            category: FoodCategory(rawValue: estimate.category) ?? .platsMaison,
            carbs: per100(estimate.carbsPer100g),
            protein: per100(estimate.proteinPer100g),
            salt: (min(max(0, estimate.saltPer100g), 100) * 100).rounded() / 100,
            kcal: min(max(0, estimate.kcalPer100g), 900).rounded()
        )
        food.fat = estimate.fatPer100g.map(per100)
        food.satFat = per100(estimate.satFatPer100g)
        food.fiber = per100(estimate.fiberPer100g)
        if estimate.servingGrams > 0 {
            food.servingGrams = min(estimate.servingGrams, 2000).rounded()
        }
        if let unit = estimate.unit?.trimmingCharacters(in: .whitespaces), !unit.isEmpty,
           let grams = estimate.unitGrams, grams > 0 {
            food.unit = unit
            food.unitGrams = min(grams, 2000).rounded()
        }
        // Repère de la diététicienne proposé d'après la catégorie trouvée, modifiable dans la fiche.
        return DietGuide.applying(DietGuide.suggestion(category: food.category, name: food.name, carbs: food.carbs), to: food)
    }
}

/// Envoi de la photo d'un aliment à Claude, qui estime ses valeurs pour 100 g.
enum FoodPhotoAnalyzer {
    static func analyze(_ image: UIImage, details: String, config: AIConfig) async -> Result<FoodPhotoEstimate, AIError> {
        var texts = ["Voici la photo d'un aliment à enregistrer dans mes aliments. Estime ses valeurs pour 100 g tel qu'il se mange."]
        let details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        if !details.isEmpty {
            texts.append("Mes précisions (ingrédients, recette, quantités) : \(String(details.prefix(1000)))")
        }
        let result = await PlateAnalyzer.send(image: image, texts: texts, system: systemPrompt, schema: schema, config: config)
        return result.flatMap { text in
            guard let estimate = try? JSONDecoder().decode(FoodPhotoEstimate.self, from: Data(text.utf8)) else {
                return .failure(.message("Réponse de \(config.provider.shortName) illisible."))
            }
            return .success(estimate)
        }
    }

    private static let systemPrompt = """
        Tu aides une personne diabétique à créer la fiche d'un aliment à partir d'une photo, \
        pour la réutiliser dans ses repas. Elle vérifiera la fiche avant de l'enregistrer : sois honnête sur l'incertitude.

        La photo montre un seul aliment ou un seul plat (plat maison, soupe, fruit, gâteau, produit emballé…). \
        Si plusieurs aliments sont visibles, décris le plat dans son ensemble.
        - name : nom court en français. Pour un féculent ou un aliment qui ne se mange que cuit, précise « cuit » (« Riz cuit »).
        - category : une valeur de la liste fournie dans le schéma. platsMaison pour un plat cuisiné à la maison.
        - Valeurs pour 100 g de l'aliment tel qu'il se mange (cuit, prêt à servir), d'après la table Ciqual si possible. \
        Si un tableau nutritionnel est lisible sur la photo, utilise-le ; s'il donne des valeurs crues (pâtes, riz, semoule), \
        convertis-les en valeurs cuites et dis-le dans notes.
        - Tiens compte des précisions de la personne (ingrédients, recette) : elles priment sur ce que montre la photo.
        - serving_grams : portion habituelle d'une personne adulte, en grammes (un bol de soupe ≈ 300 g).
        - unit et unit_grams : si l'aliment se compte (pièce, part, bol, pot), l'unité et son poids ; sinon null.
        - confidence : haute, moyenne ou faible.
        - notes : une ou deux phrases sur ce qui peut fausser l'estimation (ingrédients cachés, quantité de matière grasse, \
        féculents dans une soupe, sucre ajouté). Si la photo ne montre pas d'aliment, dis-le ici et mets les valeurs à 0.
        """

    private static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["name", "category", "carbs_per_100g", "protein_per_100g", "kcal_per_100g", "salt_per_100g",
                     "fat_per_100g", "sat_fat_per_100g", "fiber_per_100g", "serving_grams", "unit", "unit_grams", "confidence", "notes"],
        "properties": [
            "name": ["type": "string"],
            "category": ["type": "string", "enum": FoodCategory.allCases.map(\.rawValue)],
            "carbs_per_100g": ["type": "number"],
            "protein_per_100g": ["type": "number"],
            "kcal_per_100g": ["type": "number"],
            "salt_per_100g": ["type": "number"],
            "fat_per_100g": ["type": "number"],
            "sat_fat_per_100g": ["type": "number"],
            "fiber_per_100g": ["type": "number"],
            "serving_grams": ["type": "number"],
            "unit": ["anyOf": [["type": "string"], ["type": "null"]]],
            "unit_grams": ["anyOf": [["type": "number"], ["type": "null"]]],
            "confidence": ["type": "string", "enum": ["haute", "moyenne", "faible"]],
            "notes": ["type": "string"],
        ],
    ]
}

/// Photo d'un aliment : précisions facultatives, analyse par Claude, puis fiche pré-remplie à vérifier.
struct FoodPhotoView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Appelé avec l'aliment enregistré.
    var onSave: ((Food) -> Void)?

    /// Une IA est disponible (la clé est vérifiée au moment de l'analyse).
    static func available(_ settings: Settings) -> Bool {
        true
    }

    init(image: UIImage? = nil, onSave: ((Food) -> Void)? = nil) {
        self.onSave = onSave
        _image = State(initialValue: image)
    }

    @State private var image: UIImage?
    @State private var takingPhoto = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var details = ""
    @State private var model: PlateModel = .sonnet
    @State private var analyzing = false
    @State private var error: String?
    /// Fiche à vérifier, avec les remarques de Claude.
    @State private var draft: (food: Food, note: String)?

    var body: some View {
        Group {
            if let draft {
                FoodEditor(food: draft.food, note: draft.note, onSave: onSave)
            } else {
                NavigationStack {
                    form
                        .themedList()
                        .navigationTitle("Photo d'un aliment")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Annuler") { dismiss() }
                            }
                        }
                }
            }
        }
        .onAppear { model = store.settings.plateModel }
        .fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker { photo in
                takingPhoto = false
                if let photo {
                    image = photo
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let photo = UIImage(data: data) {
                    image = photo
                    error = nil
                } else {
                    error = "Cette photo n'a pas pu être ouverte."
                }
                libraryItem = nil
            }
        }
    }

    /// Choix de la photo : appareil photo, photothèque, ou photo déjà analysée par Claude.
    private var sourceSection: some View {
        Section {
            Button {
                takingPhoto = true
            } label: {
                Label("Prendre une photo", systemImage: "camera.fill")
            }
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            PhotosPicker(selection: $libraryItem, matching: .images) {
                Label("Choisir dans mes photos", systemImage: "photo.on.rectangle")
            }
            let saved = ClaudeHistory.shared.withImages.prefix(12)
            if !saved.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Photos déjà analysées par l'IA")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(saved)) { entry in
                                if let photo = ClaudeHistory.shared.image(for: entry) {
                                    Button {
                                        image = photo
                                    } label: {
                                        Image(uiImage: photo)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(image == nil ? "1. La photo" : "Changer de photo")
        } footer: {
            Text("Une photo de ton plat, d'un fruit ou d'un emballage. Elle peut venir de ta photothèque ou d'une ancienne analyse.")
        }
    }

    private var form: some View {
        Form {
            if let image {
                Section {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 220)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            if !analyzing {
                sourceSection
            }

            Section {
                TextField("Ex. : soupe poireaux, pommes de terre, un peu de crème", text: $details, axis: .vertical)
                    .lineLimit(2...5)
                    .disabled(analyzing)
            } header: {
                Text("Ingrédients ou précisions (facultatif)")
            } footer: {
                Text("Une photo ne montre pas ce qu'il y a dans une soupe ou une sauce : les ingrédients principaux rendent l'estimation bien plus juste, surtout les féculents (pommes de terre, pâtes, lentilles).")
            }

            Section {
                Picker("Modèle", selection: $model) {
                    ForEach(PlateModel.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(analyzing)
                if analyzing {
                    HStack {
                        ProgressView()
                        Text("Analyse par \(model.name(for: store.settings.aiProvider))…")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        Task { await analyze() }
                    } label: {
                        Label("Estimer les valeurs pour 100 g", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SoftButtonStyle(filled: true))
                    .disabled(image == nil)
                }
            } footer: {
                Text("\(model.name(for: store.settings.aiProvider)) : \(model.detail). La fiche s'ouvre ensuite pré-remplie : vérifie les valeurs avant d'enregistrer.")
            }

            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func analyze() async {
        guard let image else { return }
        guard let config = AIConfig.current(store.settings, tier: model) else {
            error = AIConfig.missingKeyMessage
            return
        }
        analyzing = true
        error = nil
        let result = await FoodPhotoAnalyzer.analyze(image, details: details, config: config)
        analyzing = false
        switch result {
        case .success(let estimate):
            ClaudeHistory.shared.add(.food(estimate, details: details, model: model, provider: config.provider), image: image)
            draft = (estimate.food, note(for: estimate))
        case .failure(let failure):
            error = failure.text
        }
    }

    private func note(for estimate: FoodPhotoEstimate) -> String {
        var text = "Valeurs estimées par l'IA à partir de la photo (confiance \(estimate.confidence)). Vérifie-les avant d'enregistrer."
        if !estimate.notes.isEmpty { text += " \(estimate.notes)" }
        return text
    }
}
