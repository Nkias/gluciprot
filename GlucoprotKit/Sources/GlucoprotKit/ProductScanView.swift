import SwiftUI
import Vision
import VisionKit

/// Ajout d'un produit transformé : scan du code-barres (Open Food Facts), ou photo du
/// tableau nutritionnel en secours. Ouvre ensuite la fiche aliment pré-remplie à vérifier.
struct ProductScanView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Appelé avec le produit enregistré.
    var onSave: ((Food) -> Void)?

    private enum Step {
        case scanning
        case searching
        /// Code-barres lu mais produit absent d'Open Food Facts, ou recherche impossible.
        case notFound(message: String)
        case reading
    }

    @State private var step = Step.scanning
    /// Dernier code-barres lu, gardé sur la fiche pour reconnaître le produit plus tard.
    @State private var barcode: String?
    @State private var takingPhoto = false
    /// Fiche à vérifier, avec l'origine de ses valeurs.
    @State private var draft: (food: Food, note: String)?

    private var scannerAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        if let draft {
            FoodEditor(food: draft.food, note: draft.note, onSave: onSave)
        } else {
            NavigationStack {
                content
                    .navigationTitle("Scanner un produit")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Annuler") { dismiss() }
                        }
                    }
            }
            .fullScreenCover(isPresented: $takingPhoto) {
                CameraPicker { image in
                    takingPhoto = false
                    if let image { readLabel(image) }
                }
                .ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .scanning:
            VStack(spacing: 0) {
                if scannerAvailable {
                    BarcodeScanner(onScan: lookUp)
                        .ignoresSafeArea(edges: .horizontal)
                } else {
                    ContentUnavailableView(
                        "Appareil photo indisponible",
                        systemImage: "camera.fill",
                        description: Text("Autorise l'appareil photo pour Gluciprote dans Réglages › Confidentialité › Appareil photo.")
                    )
                }
                fallbackButtons(intro: "Vise le code-barres du produit.")
            }
        case .searching, .reading:
            VStack(spacing: 12) {
                ProgressView()
                Text(isReading ? "Lecture du tableau nutritionnel…" : "Recherche du produit…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notFound(let message):
            VStack(spacing: 0) {
                ContentUnavailableView(
                    "Produit introuvable",
                    systemImage: "barcode.viewfinder",
                    description: Text(message)
                )
                fallbackButtons(intro: nil, rescan: true)
            }
        }
    }

    private var isReading: Bool {
        if case .reading = step { return true }
        return false
    }

    private func fallbackButtons(intro: String?, rescan: Bool = false) -> some View {
        VStack(spacing: 10) {
            if let intro {
                Text(intro).foregroundStyle(.secondary)
            }
            Button {
                takingPhoto = true
            } label: {
                Label("Photographier le tableau nutritionnel", systemImage: "camera")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            Button("Saisir les valeurs à la main") {
                draft = (newProduct(), "Recopie les valeurs pour 100 g du tableau nutritionnel.")
            }
            if rescan {
                Button("Scanner à nouveau") { step = .scanning }
            }
        }
        .padding()
        .background(.bar)
    }

    private func newProduct(name: String = "", carbs: Double = 0, protein: Double = 0, salt: Double = 0, kcal: Double? = nil) -> Food {
        Food(name: name, category: .transformes, carbs: carbs, protein: protein, salt: salt, kcal: kcal, barcode: barcode)
    }

    // MARK: - Code-barres

    private func lookUp(_ code: String) {
        barcode = code
        if let existing = store.food(withBarcode: code) {
            draft = (existing, "Ce produit est déjà dans tes aliments. Tu peux modifier sa fiche.")
            return
        }
        step = .searching
        Task {
            do {
                if let product = try await OpenFoodFacts.product(barcode: code) {
                    draft = (food(from: product), "Valeurs trouvées dans Open Food Facts. Vérifie-les avec l'emballage avant d'enregistrer.")
                } else {
                    step = .notFound(message: "Ce code-barres n'est pas dans Open Food Facts. Photographie le tableau nutritionnel ou saisis les valeurs.")
                }
            } catch {
                step = .notFound(message: "La recherche n'a pas abouti (pas de connexion ?). Photographie le tableau nutritionnel ou saisis les valeurs.")
            }
        }
    }

    private func food(from product: OpenFoodFacts.Product) -> Food {
        var food = product.food
        food.barcode = barcode
        return food
    }

    // MARK: - Tableau nutritionnel

    private func readLabel(_ image: UIImage) {
        step = .reading
        Task {
            let values = await NutritionLabelReader.read(image)
            let found = [values.carbs, values.protein, values.salt, values.kcal].compactMap { $0 }.count
            let note = found == 0
                ? "Le tableau n'a pas pu être lu. Recopie les valeurs pour 100 g."
                : "Valeurs lues sur la photo (\(found) sur 4). Vérifie-les avec l'emballage et donne un nom au produit."
            draft = (newProduct(carbs: values.carbs ?? 0, protein: values.protein ?? 0, salt: values.salt ?? 0, kcal: values.kcal), note)
        }
    }
}

// MARK: - Open Food Facts

/// Base collaborative gratuite de produits alimentaires, sans clé d'accès.
enum OpenFoodFacts {
    struct Product: Identifiable {
        var id = UUID()
        /// Code-barres, quand la base le donne.
        var code: String?
        var name: String
        var carbs: Double?
        var protein: Double?
        var salt: Double?
        var kcal: Double?
        var fat: Double?
        var satFat: Double?
        var fiber: Double?
        var servingGrams: Double?
        /// Alcool pour 100 g, quand la base le donne.
        var alcohol: Double?
        /// Catégories de la base (`categories_tags`, avec leurs parents : « en:cheeses »…).
        var categories: [String] = []
    }

    /// Produit correspondant au code-barres, ou nil s'il n'est pas dans la base.
    static func product(barcode: String) async throws -> Product? {
        let fields = "product_name,product_name_fr,brands,nutriments,serving_quantity,categories_tags"
        guard let url = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(barcode).json?fields=\(fields)") else {
            return nil
        }
        let (data, response) = try await URLSession.shared.data(for: request(url))
        if (response as? HTTPURLResponse)?.statusCode == 404 { return nil }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["status"] as? Int) == 1,
              let product = json["product"] as? [String: Any] else {
            return nil
        }
        return Self.product(from: product)
    }

    /// Produits dont le nom correspond à la recherche, avec au moins glucides et protéines connus.
    static func search(_ query: String) async throws -> [Product] {
        var components = URLComponents(string: "https://search.openfoodfacts.org/search")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "langs", value: "fr"),
            URLQueryItem(name: "page_size", value: "30"),
            URLQueryItem(name: "fields", value: "code,product_name,product_name_fr,brands,nutriments,serving_quantity,categories_tags"),
        ]
        guard let url = components.url else { return [] }
        let (data, _) = try await URLSession.shared.data(for: request(url))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = json["hits"] as? [[String: Any]] else {
            return []
        }
        return hits.map(product(from:)).filter { !$0.name.isEmpty && $0.carbs != nil && $0.protein != nil }
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        // Open Food Facts demande d'identifier l'application.
        request.setValue("Glucoprot/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func product(from product: [String: Any]) -> Product {
        let nutriments = product["nutriments"] as? [String: Any] ?? [:]

        let name = [product["product_name_fr"], product["product_name"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        // Première marque qui n'est pas déjà dans le nom (« Nutella, Ferrero » → Ferrero).
        // La recherche donne les marques en liste, la fiche produit en texte.
        let brands = (product["brands"] as? [String]) ?? (product["brands"] as? String)?.split(separator: ",").map(String.init) ?? []
        let brand = brands
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !name.localizedCaseInsensitiveContains($0) }
        let fullName = [name, brand ?? ""].filter { !$0.isEmpty }.joined(separator: " – ")

        var salt = number(nutriments["salt_100g"])
        if salt == nil, let sodium = number(nutriments["sodium_100g"]) {
            salt = sodium * 2.5
        }
        return Product(
            code: product["code"] as? String,
            name: fullName,
            carbs: number(nutriments["carbohydrates_100g"]),
            protein: number(nutriments["proteins_100g"]),
            salt: salt,
            // L'énergie est parfois donnée seulement en kJ (1 kcal = 4,184 kJ).
            kcal: number(nutriments["energy-kcal_100g"]) ?? number(nutriments["energy_100g"]).map { $0 / 4.184 },
            fat: number(nutriments["fat_100g"]),
            satFat: number(nutriments["saturated-fat_100g"]),
            fiber: number(nutriments["fiber_100g"]),
            servingGrams: number(product["serving_quantity"]),
            alcohol: number(nutriments["alcohol_100g"]).flatMap { $0 > 0 ? $0 : nil },
            categories: product["categories_tags"] as? [String] ?? []
        )
    }

    /// Les valeurs arrivent tantôt en nombre, tantôt en texte.
    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? String { return Double(value.replacingOccurrences(of: ",", with: ".")) }
        return nil
    }
}

extension OpenFoodFacts.Product {
    /// Fiche aliment pré-remplie, à vérifier avant d'enregistrer. Une portion connue devient
    /// l'unité de comptage, pour saisir « 1 portion » dans les repas. Le repère de la diététicienne
    /// est proposé d'après les catégories de la base (sa portion remplace celle de l'étiquette).
    var food: Food {
        var food = Food(name: name, category: .transformes, carbs: carbs ?? 0, protein: protein ?? 0, salt: salt ?? 0, kcal: kcal, barcode: code)
        food.fat = fat
        food.satFat = satFat
        food.fiber = fiber
        food.alcohol = alcohol
        if let servingGrams, servingGrams > 0 {
            food.unit = "portion"
            food.unitGrams = servingGrams
            food.servingGrams = servingGrams
        }
        return DietGuide.applying(DietGuide.suggestion(tags: categories, carbs: food.carbs), to: food)
    }
}

// MARK: - Lecture du tableau nutritionnel

/// Lit glucides, protéines et sel (pour 100 g) sur la photo d'un tableau nutritionnel,
/// directement sur le téléphone. La lecture peut se tromper : la fiche reste à vérifier.
enum NutritionLabelReader {
    struct Values {
        var carbs: Double?
        var protein: Double?
        var salt: Double?
        var kcal: Double?
    }

    private struct Line {
        var text: String
        var box: CGRect
    }

    static func read(_ image: UIImage) async -> Values {
        guard let cgImage = image.cgImage else { return Values() }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        let lines: [Line] = await withCheckedContinuation { continuation in
            let request = VNRecognizeTextRequest { request, _ in
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                continuation.resume(returning: observations.compactMap { observation in
                    observation.topCandidates(1).first.map { Line(text: $0.string, box: observation.boundingBox) }
                })
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["fr-FR", "en-US"]
            request.usesLanguageCorrection = false
            DispatchQueue.global(qos: .userInitiated).async {
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation)
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: [])
                }
            }
        }

        var values = Values()
        values.carbs = value(in: lines) { $0.contains("glucides") || $0.contains("carbohydrate") }
        values.protein = value(in: lines) { $0.contains("proteines") || $0.contains("protein") }
        values.salt = value(in: lines) { $0.range(of: #"\b(sel|salt)\b"#, options: .regularExpression) != nil }
        if values.salt == nil, let sodium = value(in: lines, matching: { $0.contains("sodium") }) {
            values.salt = sodium * 2.5
        }
        values.kcal = kcal(in: lines)
        return values
    }

    /// « 1650 kJ / 393 kcal » : le nombre juste avant « kcal » (première colonne = pour 100 g).
    private static func kcal(in lines: [Line]) -> Double? {
        let ordered = lines.sorted { $0.box.midY == $1.box.midY ? $0.box.minX < $1.box.minX : $0.box.midY > $1.box.midY }
        for line in ordered {
            let text = fold(line.text)
            guard let range = text.range(of: #"\d+([.,]\d+)?\s*kcal"#, options: .regularExpression) else { continue }
            let number = text[range].replacingOccurrences(of: "kcal", with: "")
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: ",", with: ".")
            if let value = Double(number), value <= 900 { return value }
        }
        return nil
    }

    /// Nombre qui suit le libellé : dans la même ligne, sinon dans le texte le plus proche
    /// à droite sur la même rangée (première colonne = pour 100 g).
    private static func value(in lines: [Line], matching isLabel: (String) -> Bool) -> Double? {
        for label in lines {
            let text = fold(label.text)
            // « dont sucres » et « dont saturés » ne sont pas les totaux recherchés.
            guard isLabel(text), !text.contains("dont"), !text.contains("sucres") else { continue }
            if let number = firstNumber(in: text) { return number }
            let sameRow = lines
                .filter { $0.box.minX > label.box.minX && abs($0.box.midY - label.box.midY) < label.box.height * 0.7 }
                .sorted { $0.box.minX < $1.box.minX }
            if let number = sameRow.lazy.compactMap({ firstNumber(in: fold($0.text)) }).first {
                return number
            }
        }
        return nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    private static func firstNumber(in text: String) -> Double? {
        guard let range = text.range(of: #"\d+(?:[.,]\d+)?"#, options: .regularExpression) else { return nil }
        return Double(text[range].replacingOccurrences(of: ",", with: "."))
    }
}

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

// MARK: - Appareil photo

/// Scanner de code-barres en direct (VisionKit).
private struct BarcodeScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        /// Un seul code par scan : le scanner signale le même code plusieurs fois.
        private var done = false

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard !done, case .barcode(let barcode) = item, let code = barcode.payloadStringValue else { continue }
                done = true
                dataScanner.stopScanning()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onScan(code)
            }
        }
    }
}

/// Prise d'une photo avec l'appareil photo.
struct CameraPicker: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void

        init(onFinish: @escaping (UIImage?) -> Void) {
            self.onFinish = onFinish
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onFinish(nil)
        }
    }
}
