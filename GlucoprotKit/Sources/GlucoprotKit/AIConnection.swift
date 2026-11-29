import Foundation

/// Fournisseur d'IA auquel l'app se connecte. La clé est dans le trousseau (`Keychain`),
/// le fournisseur et le niveau de modèle dans les réglages.
enum AIProvider: String, Codable, CaseIterable, Identifiable {
    case claude, openAI

    var id: String { rawValue }

    /// Les réglages enregistrent le fournisseur : une valeur inconnue (par exemple « openRouter », retiré)
    /// est relue comme Claude, sinon tout le décodage des réglages échouerait et ils reviendraient aux valeurs par défaut.
    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(AIProvider.init(rawValue:)) ?? .claude
    }

    var label: String {
        switch self {
        case .claude: "Claude (Anthropic)"
        case .openAI: "OpenAI (ChatGPT, Codex)"
        }
    }

    /// Nom court, pour les messages à l'écran.
    var shortName: String {
        switch self {
        case .claude: "Claude"
        case .openAI: "OpenAI"
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .claude: "sk-ant-…"
        case .openAI: "sk-…"
        }
    }

    var keyHelp: String {
        switch self {
        case .claude: "Clé à créer sur console.anthropic.com › API Keys."
        case .openAI: "Clé à créer sur platform.openai.com › API keys."
        }
    }

    static let keychainKey = "ai.apiKey"

    /// Message d'erreur si la clé n'est pas du fournisseur choisi, nil sinon.
    func keyProblem(_ key: String) -> String? {
        let isAnthropic = key.hasPrefix("sk-ant-")
        switch self {
        case .claude:
            if key.hasPrefix("sk-ant-oat") {
                return "Ce n'est pas une clé d'API : c'est un jeton de connexion Claude Code ou claude.ai (sk-ant-oat…). Crée une clé sur console.anthropic.com › API Keys (elle commence par sk-ant-api…)."
            }
            if !isAnthropic && key.hasPrefix("sk-") {
                return "Cette clé ressemble à une clé OpenAI, mais le fournisseur choisi est Claude. Change le fournisseur ou la clé."
            }
        case .openAI:
            if isAnthropic {
                return "Cette clé commence par sk-ant- : c'est une clé Claude (Anthropic), mais le fournisseur choisi est OpenAI. Change le fournisseur ou la clé."
            }
        }
        return nil
    }

    /// Vérifie la clé sans rien consommer : liste des modèles.
    func test(key: String) async -> Result<Void, AIError> {
        if let problem = keyProblem(key) { return .failure(.message(problem)) }
        var request: URLRequest
        switch self {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { return .success(()) }
            // Le message du fournisseur dit pourquoi la demande est refusée.
            let detail = Self.errorMessage(in: data).map { " Message : « \($0) »" } ?? ""
            switch code {
            case 401, 403: return .failure(.message("Clé refusée par \(shortName) (code \(code)).\(detail)"))
            default: return .failure(.message("Réponse inattendue de \(shortName) (code \(code)).\(detail)"))
            }
        } catch {
            return .failure(.message("Pas de réponse de \(shortName) (pas de connexion ?)."))
        }
    }

    /// `error.message` d'une réponse d'erreur JSON (format commun à Anthropic et OpenAI).
    static func errorMessage(in data: Data) -> String? {
        struct Body: Decodable {
            struct Detail: Decodable { let message: String? }
            let error: Detail?
        }
        if let message = (try? JSONDecoder().decode(Body.self, from: data))?.error?.message, !message.isEmpty {
            return message
        }
        // Réponse qui n'est pas du JSON : on en montre le début.
        let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Niveau de modèle. Les valeurs `sonnet` et `haiku` sont enregistrées dans les réglages : elles ne changent pas.
/// `sonnet` = niveau « précis », `haiku` = niveau « rapide ». Chaque fournisseur a son modèle pour chaque niveau.
enum PlateModel: String, Codable, CaseIterable, Identifiable {
    case sonnet, haiku

    var id: String { rawValue }

    /// Niveau, indépendant du fournisseur.
    var label: String {
        switch self {
        case .sonnet: "Précis"
        case .haiku: "Rapide"
        }
    }

    var detail: String {
        switch self {
        case .sonnet: "plus précis sur les quantités"
        case .haiku: "plus rapide, moins cher"
        }
    }

    /// Nom du modèle chez le fournisseur, pour l'historique et l'aide.
    func name(for provider: AIProvider) -> String {
        switch (provider, self) {
        case (.claude, .sonnet): "Claude Sonnet"
        case (.claude, .haiku): "Claude Haiku"
        case (.openAI, .sonnet): "GPT-6.2 Sol"
        case (.openAI, .haiku): "GPT-6.1 Terra"
        }
    }

    /// Identifiant du modèle dans l'API du fournisseur.
    func apiID(for provider: AIProvider) -> String {
        switch (provider, self) {
        case (.claude, .sonnet): "claude-sonnet-5-5"
        case (.claude, .haiku): "claude-haiku-5-5"
        case (.openAI, .sonnet): "gpt-6.2-sol"
        case (.openAI, .haiku): "gpt-6.1-terra"
        }
    }
}

enum AIError: Error {
    case message(String)

    var text: String {
        switch self {
        case .message(let text): text
        }
    }
}
