import Foundation

/// Connexion à une IA, construite depuis les réglages : fournisseur, clé du trousseau, niveau de modèle.
struct AIConfig {
    var provider: AIProvider
    var key: String
    var tier: PlateModel

    /// Nil si aucune clé n'est enregistrée.
    static func current(_ settings: Settings, tier: PlateModel? = nil) -> AIConfig? {
        guard let key = Keychain.get(AIProvider.keychainKey), !key.isEmpty else { return nil }
        return AIConfig(provider: settings.aiProvider, key: key, tier: tier ?? settings.plateModel)
    }

    /// Même connexion, sur un autre niveau de modèle.
    func with(tier: PlateModel) -> AIConfig {
        var copy = self
        copy.tier = tier
        return copy
    }

    var modelName: String { tier.name(for: provider) }

    static let missingKeyMessage = "Ajoute ta clé d'API (Claude ou OpenAI) dans Configuration › Intelligence artificielle."
}

/// Demande neutre : le même contenu part vers Claude ou vers OpenAI.
struct AIRequest {
    enum Part {
        case text(String)
        case jpeg(Data)
    }

    enum Effort: String {
        case low, medium
    }

    var system: String
    var parts: [Part]
    /// Schéma JSON de la réponse (sortie structurée). Ignoré avec `webSearch`.
    var schema: [String: Any]?
    /// Recherche web côté serveur. La réponse finit alors par un objet JSON écrit dans le texte.
    var webSearch = false
    var effort = Effort.medium
    var maxTokens = 8000
    /// Réponse reçue au fil de l'eau (Claude) : une longue rédaction ne bute pas sur le délai d'attente.
    var stream = false
    var timeout: TimeInterval = 120
}

struct AIReply {
    var text: String
    /// La réponse a été coupée par la limite de longueur.
    var truncated: Bool
    /// Adresses des pages citées (recherche web).
    var sources: [String]
}

/// Seul point d'accès aux IA : les écrans ne parlent qu'à cette couche.
enum AIClient {
    static func send(_ request: AIRequest, config: AIConfig) async -> Result<AIReply, AIError> {
        if let problem = config.provider.keyProblem(config.key) { return .failure(.message(problem)) }
        switch config.provider {
        case .claude: return await sendClaude(request, config: config)
        case .openAI: return await sendOpenAI(request, config: config)
        }
    }

    private static func unreachable(_ provider: AIProvider) -> AIError {
        .message("Pas de réponse de \(provider.shortName) (pas de connexion ?).")
    }

    private static func unreadable(_ provider: AIProvider) -> AIError {
        .message("Réponse de \(provider.shortName) illisible.")
    }

    private static func httpFailure(_ provider: AIProvider, code: Int, data: Data) -> AIError {
        let detail = AIProvider.errorMessage(in: data).map { " Message : « \($0) »" } ?? ""
        return .message("\(provider.shortName) n'a pas pu répondre (code \(code)).\(detail)")
    }

    // MARK: - Claude (API Messages)

    private static func sendClaude(_ request: AIRequest, config: AIConfig) async -> Result<AIReply, AIError> {
        var content: [[String: Any]] = []
        for part in request.parts {
            switch part {
            case .text(let text):
                content.append(["type": "text", "text": text])
            case .jpeg(let data):
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]])
            }
        }
        var messages: [[String: Any]] = [["role": "user", "content": content]]
        var output: [String: Any] = ["effort": request.effort.rawValue]
        if let schema = request.schema, !request.webSearch {
            output["format"] = ["type": "json_schema", "schema": schema]
        }

        var urlRequest = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue(config.key, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.timeoutInterval = request.timeout

        func makeBody() -> [String: Any] {
            var body: [String: Any] = [
                "model": config.tier.apiID(for: .claude),
                "max_tokens": request.maxTokens,
                "output_config": output,
                "system": request.system,
                "messages": messages,
            ]
            if request.webSearch {
                body["tools"] = [["type": "web_search_20260209", "name": "web_search", "max_uses": 4]]
            }
            if request.stream { body["stream"] = true }
            if config.tier == .sonnet {
                // Si le modèle précis refuse la demande, l'API la relance sur un autre modèle dans le même appel.
                body["fallbacks"] = "default"
            }
            return body
        }
        if config.tier == .sonnet {
            urlRequest.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }

        do {
            if request.stream {
                // Clés triées : l'ordre des champs du schéma reste fixe d'un lancement à l'autre.
                urlRequest.httpBody = try JSONSerialization.data(withJSONObject: makeBody(), options: [.sortedKeys])
                let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count > 20_000 { break }
                    }
                    return .failure(httpFailure(.claude, code: code, data: data))
                }
                var stream = ClaudeStream()
                for try await line in bytes.lines { stream.read(line) }
                return stream.result
            }

            // La recherche web tourne côté serveur ; si elle s'interrompt (pause_turn), on relance
            // la même demande avec la réponse partielle pour qu'elle reprenne.
            for _ in 0..<3 {
                urlRequest.httpBody = try JSONSerialization.data(withJSONObject: makeBody(), options: [.sortedKeys])
                let (data, response) = try await URLSession.shared.data(for: urlRequest)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { return .failure(httpFailure(.claude, code: code, data: data)) }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let blocks = json["content"] as? [[String: Any]] else {
                    return .failure(unreadable(.claude))
                }
                let stop = json["stop_reason"] as? String
                if stop == "pause_turn" {
                    messages.append(["role": "assistant", "content": blocks])
                    continue
                }
                if stop == "refusal" { return .failure(.message("Claude a refusé de répondre à cette demande.")) }
                return .success(claudeReply(blocks, truncated: stop == "max_tokens", webSearch: request.webSearch))
            }
            return .failure(.message("La recherche de Claude a pris trop de temps : réessaie."))
        } catch {
            return .failure(unreachable(.claude))
        }
    }

    /// Le texte vient des blocs « text ». Avec une recherche web, seul le texte qui suit le dernier outil compte
    /// (le JSON final, parfois découpé en plusieurs blocs à cause des citations).
    private static func claudeReply(_ blocks: [[String: Any]], truncated: Bool, webSearch: Bool) -> AIReply {
        var slice = blocks[...]
        if webSearch, let lastTool = blocks.lastIndex(where: { ($0["type"] as? String) != "text" }) {
            slice = blocks[(lastTool + 1)...]
        }
        let textBlocks = slice.filter { ($0["type"] as? String) == "text" }
        let text = textBlocks.compactMap { $0["text"] as? String }.joined(separator: webSearch ? "" : "\n")
        var sources: [String] = []
        for block in textBlocks {
            for citation in (block["citations"] as? [[String: Any]]) ?? [] {
                if let url = citation["url"] as? String, !sources.contains(url) { sources.append(url) }
            }
        }
        return AIReply(text: text, truncated: truncated, sources: sources)
    }

    // MARK: - OpenAI (API Responses)

    private static func sendOpenAI(_ request: AIRequest, config: AIConfig) async -> Result<AIReply, AIError> {
        var content: [[String: Any]] = []
        for part in request.parts {
            switch part {
            case .text(let text):
                content.append(["type": "input_text", "text": text])
            case .jpeg(let data):
                content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(data.base64EncodedString())", "detail": "high"])
            }
        }
        var body: [String: Any] = [
            "model": config.tier.apiID(for: .openAI),
            "instructions": request.system,
            "input": [["role": "user", "content": content]],
            "max_output_tokens": request.maxTokens,
            "reasoning": ["effort": request.effort.rawValue],
            // Données de santé : rien n'est conservé chez OpenAI.
            "store": false,
        ]
        if request.webSearch {
            // Pas de format JSON avec la recherche web : le JSON est lu dans le texte final.
            body["tools"] = [["type": "web_search"]]
            body["include"] = ["web_search_call.action.sources"]
        } else if let schema = request.schema {
            // Mode non strict : les schémas écrits pour Claude n'ont pas tous « additionalProperties: false ».
            body["text"] = ["format": ["type": "json_schema", "name": "reponse", "schema": schema, "strict": false]]
        }

        var urlRequest = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(config.key)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        // Sans flux, le délai porte sur toute la réponse : une longue rédaction ou une recherche web en demande plus.
        urlRequest.timeoutInterval = max(request.timeout, request.stream ? 600 : request.timeout)
        do {
            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { return .failure(httpFailure(.openAI, code: code, data: data)) }
            return openAIReply(data, webSearch: request.webSearch)
        } catch {
            return .failure(unreachable(.openAI))
        }
    }

    /// Lecture de `output` : messages (`output_text` ou `refusal`), citations et sources des recherches web.
    static func openAIReply(_ data: Data, webSearch: Bool) -> Result<AIReply, AIError> {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = json["output"] as? [[String: Any]] else {
            return .failure(unreadable(.openAI))
        }
        let status = json["status"] as? String
        let reason = (json["incomplete_details"] as? [String: Any])?["reason"] as? String
        let truncated = status == "incomplete" && reason == "max_output_tokens"
        if status == "failed" {
            let message = (json["error"] as? [String: Any])?["message"] as? String
            return .failure(.message("OpenAI n'a pas pu répondre." + (message.map { " Message : « \($0) »" } ?? "")))
        }

        var messages: [String] = []
        var sources: [String] = []
        func addSource(_ url: String?) {
            if let url, !sources.contains(url) { sources.append(url) }
        }
        for item in output {
            switch item["type"] as? String {
            case "message":
                var pieces: [String] = []
                for part in (item["content"] as? [[String: Any]]) ?? [] {
                    switch part["type"] as? String {
                    case "output_text":
                        pieces.append(part["text"] as? String ?? "")
                        for note in (part["annotations"] as? [[String: Any]]) ?? [] where (note["type"] as? String) == "url_citation" {
                            addSource(note["url"] as? String)
                        }
                    case "refusal":
                        return .failure(.message("OpenAI a refusé de répondre à cette demande."))
                    default:
                        break
                    }
                }
                messages.append(pieces.joined())
            case "web_search_call":
                let action = item["action"] as? [String: Any]
                for source in (action?["sources"] as? [[String: Any]]) ?? [] { addSource(source["url"] as? String) }
            default:
                break
            }
        }
        // Avec une recherche web, le JSON est dans le dernier message ; sinon on garde tout le texte.
        let text = webSearch ? (messages.last ?? "") : messages.joined(separator: "\n")
        return .success(AIReply(text: text, truncated: truncated, sources: sources))
    }

    // MARK: - Flux Claude

    /// Lecture des événements du flux (lignes « data: {…} ») : le texte, la raison de l'arrêt, une erreur.
    struct ClaudeStream {
        private(set) var text = ""
        private(set) var stopReason: String?
        private(set) var error: String?

        mutating func read(_ line: String) {
            guard line.hasPrefix("data:") else { return }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            switch event["type"] as? String {
            case "content_block_delta":
                let delta = event["delta"] as? [String: Any]
                if delta?["type"] as? String == "text_delta", let piece = delta?["text"] as? String { text += piece }
            case "message_delta":
                if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
            case "error":
                error = ((event["error"] as? [String: Any])?["message"] as? String) ?? "erreur inconnue"
            default:
                break
            }
        }

        var result: Result<AIReply, AIError> {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let error {
                return .failure(.message("Claude s'est interrompu : « \(error) »." + (trimmed.isEmpty ? "" : " Réessaie dans un instant.")))
            }
            if stopReason == "refusal" {
                return .failure(.message("Claude a refusé de répondre à cette demande."))
            }
            guard stopReason != nil else {
                return .failure(.message("La réponse de Claude s'est arrêtée en route (connexion coupée ?). Réessaie."))
            }
            return .success(AIReply(text: trimmed, truncated: stopReason == "max_tokens", sources: []))
        }
    }
}

extension AIReply {
    /// Texte entier attendu : une réponse coupée ou vide est une erreur.
    func completeText(_ provider: AIProvider) -> Result<String, AIError> {
        if truncated { return .failure(.message("Réponse de \(provider.shortName) incomplète : réessaie, ou saisis les valeurs à la main.")) }
        guard !text.isEmpty else { return .failure(.message("Réponse de \(provider.shortName) vide.")) }
        return .success(text)
    }

    /// Texte libre : une réponse coupée mais non vide est rendue avec une mention.
    func proseText(_ provider: AIProvider) -> Result<String, AIError> {
        if truncated {
            return text.isEmpty
                ? .failure(.message("\(provider.shortName) a atteint sa limite de longueur avant d'écrire (réflexion trop longue). Réessaie, ou choisis une période plus courte."))
                : .success(text + "\n\n(Réponse coupée : trop longue.)")
        }
        guard !text.isEmpty else { return .failure(.message("Réponse de \(provider.shortName) vide.")) }
        return .success(text)
    }
}
