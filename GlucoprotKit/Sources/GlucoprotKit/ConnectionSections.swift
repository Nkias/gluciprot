import SwiftUI

/// Configuration › LibreLinkUp : identifiants du compte qui suit le capteur.
struct LibreSection: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    @State private var email = Keychain.get(LibreService.emailKey) ?? ""
    @State private var password = Keychain.get(LibreService.passwordKey) ?? ""
    @State private var showsPassword = false

    var body: some View {
        Section {
            TextField("E-mail", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                Group {
                    if showsPassword {
                        TextField("Mot de passe", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("Mot de passe", text: $password)
                    }
                }
                .textContentType(.password)
                Button {
                    showsPassword.toggle()
                } label: {
                    Image(systemName: showsPassword ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(showsPassword ? "Masquer le mot de passe" : "Afficher le mot de passe")
            }

            Button {
                // Espaces ajoutés par le clavier ou un copier-coller : retirés, LibreLinkUp refuserait le mot de passe.
                email = email.trimmingCharacters(in: .whitespacesAndNewlines)
                password = LibreSession.cleaned(password: password)
                showsPassword = false
                Keychain.set(email, for: LibreService.emailKey)
                Keychain.set(password, for: LibreService.passwordKey)
                libre.reset()
                Task { await libre.sync(into: store, force: true) }
            } label: {
                Label("Enregistrer et se connecter", systemImage: "antenna.radiowaves.left.and.right")
            }
            .disabled(email.isEmpty || password.isEmpty || libre.status == .syncing)

            statusRow

            if libre.isConfigured {
                Button("Se déconnecter", role: .destructive) {
                    Keychain.set("", for: LibreService.emailKey)
                    Keychain.set("", for: LibreService.passwordKey)
                    email = ""
                    password = ""
                    libre.reset()
                }
            }
        } header: {
            Text("Capteur FreeStyle Libre (LibreLinkUp)")
        } footer: {
            Text("Utilise un compte LibreLinkUp invité à suivre tes glycémies depuis l'app FreeStyle Libre. Les identifiants restent dans le trousseau de l'iPhone et ne sont envoyés qu'aux serveurs d'Abbott. Gluciprote lit les 12 dernières heures à chaque ouverture, une fois par minute au plus. La connexion est gardée d'un lancement à l'autre : le mot de passe n'est redonné à Abbott que si elle expire. Si le mot de passe est refusé, plus aucun essai tant qu'il n'est pas ressaisi ici (LibreLinkUp verrouille le compte après 3 échecs). Dans Loop, le CGM « Gluciprote (LibreLinkUp) » lit le capteur avec ces mêmes identifiants.")
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch libre.status {
        case .notConfigured:
            Label("Non connecté", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
        case .idle:
            Label("En attente de synchronisation", systemImage: "clock")
                .foregroundStyle(.secondary)
        case .syncing:
            HStack {
                ProgressView()
                Text("Connexion…").foregroundStyle(.secondary)
            }
        case .connected(let date):
            VStack(alignment: .leading, spacing: 2) {
                Label("Connecté\(libre.patientName.map { " (\($0))" } ?? "")", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Dernière synchronisation à \(date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

/// Configuration › Intelligence artificielle : fournisseur, clé d'API et modèle.
struct AISection: View {
    @Environment(Store.self) private var store
    @State private var key = Keychain.get(AIProvider.keychainKey) ?? ""
    @State private var testing = false
    @State private var testResult: Result<Void, AIError>?

    var body: some View {
        @Bindable var store = store
        Section {
            Picker("Fournisseur", selection: $store.settings.aiProvider) {
                ForEach(AIProvider.allCases) { Text($0.label).tag($0) }
            }
            SecureField(store.settings.aiProvider.keyPlaceholder, text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: key) { _, value in
                    Keychain.set(value.trimmingCharacters(in: .whitespacesAndNewlines), for: AIProvider.keychainKey)
                    testResult = nil
                }
            Picker("Niveau du modèle", selection: $store.settings.plateModel) {
                ForEach(PlateModel.allCases) { Text("\($0.label) : \($0.name(for: store.settings.aiProvider))").tag($0) }
            }

            Button {
                testing = true
                let provider = store.settings.aiProvider
                let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    testResult = await provider.test(key: key)
                    testing = false
                }
            } label: {
                HStack {
                    Label("Tester la clé", systemImage: "checkmark.shield")
                    if testing {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(key.isEmpty || testing)

            switch testResult {
            case .success:
                Label("Clé valide", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failure(let error):
                Label(error.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case nil:
                EmptyView()
            }
        } header: {
            Text("Intelligence artificielle")
        } footer: {
            Text("\(store.settings.aiProvider.keyHelp) Un abonnement Claude, ChatGPT ou Codex ne donne pas de clé d'API : l'API se paie à part, à l'usage, sur le compte du fournisseur. La clé reste dans le trousseau de l'iPhone et n'est pas incluse dans les sauvegardes. Le test ne consomme aucun crédit ; chaque demande à l'IA (photo, recherche, analyse) en consomme un peu.")
        }
        .onChange(of: store.settings.aiProvider) { testResult = nil }
    }
}

/// Configuration › Apnée du sommeil (myAir) : essai de lecture du compte ResMed, nuit par nuit.
struct MyAirSection: View {
    @Environment(Store.self) private var store
    @Bindable private var myAir = MyAirService.shared
    @State private var email = Keychain.get(MyAirService.emailKey) ?? ""
    @State private var password = Keychain.get(MyAirService.passwordKey) ?? ""
    @State private var code = ""
    @State private var authServer = Keychain.get(MyAir.authServerKey) ?? ""
    @State private var clientID = Keychain.get(MyAir.clientIDKey) ?? ""
    @State private var emailFactor = Keychain.get(MyAir.emailFactorKey) ?? ""
    @State private var apiKey = Keychain.get(MyAir.apiKeyKey) ?? ""

    /// Réglages techniques complets : sans eux, la connexion n'est pas proposée.
    private var technicalReady: Bool { ![authServer, clientID, apiKey].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        Section {
            Toggle("Connecter myAir", isOn: $myAir.isEnabled)
                .onChange(of: myAir.isEnabled) { _, enabled in
                    // Désactivé : le service a déjà retiré les identifiants du trousseau.
                    if !enabled {
                        email = ""
                        password = ""
                        code = ""
                    }
                }
        } footer: {
            Text("Accès non officiel à myAir (ResMed), en lecture seule, réglé pour ce téléphone. L'e-mail et le mot de passe restent dans le trousseau de l'iPhone et ne sont envoyés qu'aux serveurs de ResMed. Les nuits lues sont gardées dans Gluciprote, même après une déconnexion, et s'affichent dans Suivi › Sommeil.")
        }

        if myAir.isEnabled {
            technicalSection
            accountSection
            if myAir.awaitingCode { codeSection }
            if myAir.report != nil || isFailed || isWorking { statusSection }
            keptSection
            // Sans lecture depuis l'ouverture : les dernières nuits gardées, de la plus récente à la plus ancienne.
            if let nights = myAir.report?.nights ?? Optional(Array(store.sleepNights.reversed().prefix(30))), !nights.isEmpty {
                Section("Nuits des 30 derniers jours") {
                    ForEach(nights) { NightRow(night: $0) }
                }
            }
        }
    }


    private var isWorking: Bool { if case .working = myAir.status { true } else { false } }
    private var isFailed: Bool { if case .failed = myAir.status { true } else { false } }

    /// Valeurs de l'app web myAir, à saisir une fois : elles ne sont pas fournies avec Gluciprote.
    private var technicalSection: some View {
        Section {
            technicalField("Serveur d'autorisation", text: $authServer, key: MyAir.authServerKey)
            technicalField("Identifiant client", text: $clientID, key: MyAir.clientIDKey)
            technicalField("Clé d'API", text: $apiKey, key: MyAir.apiKeyKey)
            technicalField("Facteur e-mail (facultatif)", text: $emailFactor, key: MyAir.emailFactorKey)
        } header: {
            Text("Réglages techniques")
        } footer: {
            Text(technicalReady
                 ? "Réglages enregistrés dans le trousseau de l'iPhone."
                 : "Ces valeurs viennent de l'app web myAir et ne sont pas fournies avec Gluciprote. Tant que les trois premières manquent, la connexion n'est pas possible.")
        }
    }

    private func technicalField(_ title: String, text: Binding<String>, key: String) -> some View {
        SecureField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: text.wrappedValue) { _, value in
                Keychain.set(value.trimmingCharacters(in: .whitespacesAndNewlines), for: key)
            }
    }

    private var accountSection: some View {
        Section {
            TextField("E-mail", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Mot de passe", text: $password)
                .textContentType(.password)
            Button {
                code = ""
                Task { await myAir.connect(email: email, password: password) }
            } label: {
                Label("Se connecter", systemImage: "person.badge.key")
            }
            .disabled(email.isEmpty || password.isEmpty || isWorking || !technicalReady)
        } header: {
            Text("Compte myAir")
        }
    }

    private var codeSection: some View {
        Section {
            TextField("Code reçu par e-mail", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
            Button {
                Task { await myAir.verify(code: code) }
            } label: {
                Label("Valider", systemImage: "checkmark.shield")
            }
            .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            Button {
                code = ""
                Task { await myAir.resendCode() }
            } label: {
                Label("Renvoyer un code", systemImage: "envelope.arrow.triangle.branch")
            }
            .disabled(isWorking)
        } header: {
            Text("Code de vérification")
        } footer: {
            Text("myAir vient d'envoyer un code à ton adresse e-mail. Tu peux corriger le code et valider à nouveau ; « Renvoyer un code » invalide le précédent. Une fois validé, cet iPhone est reconnu et le code n'est plus demandé.")
        }
    }

    /// Nuits enregistrées dans Gluciprote (historique de Suivi › Sommeil), pour vérifier qu'elles sont gardées.
    private var keptSection: some View {
        Section {
            if let first = store.sleepNights.first, let last = store.sleepNights.last {
                LabeledContent("Nuits gardées", value: "\(store.sleepNights.count)")
                LabeledContent("Du", value: first.day(.current)?.formatted(date: .abbreviated, time: .omitted) ?? first.startDate)
                LabeledContent("Au", value: last.day(.current)?.formatted(date: .abbreviated, time: .omitted) ?? last.startDate)
            } else {
                LabeledContent("Nuits gardées", value: "aucune")
            }
            if let date = Store.fileDate {
                LabeledContent("Données enregistrées le", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            if let error = store.saveError {
                Label("Enregistrement impossible : \(error)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
        } header: {
            Text("Historique")
        }
    }

    private var statusSection: some View {
        Section {
            switch myAir.status {
            case .working(let step):
                HStack {
                    ProgressView()
                    Text(step).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            case .connected(let date):
                Label("Connecté", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.good)
                LabeledContent("Lu à", value: date.formatted(date: .omitted, time: .shortened))
            case .notConnected, .needsCode:
                EmptyView()
            }
            if let device = myAir.report?.devices.first {
                LabeledContent("Appareil", value: device.localizedName ?? "Sans nom")
                LabeledContent("Dernières données", value: MyAir.reportDate(device.lastSleepDataReportTime)
                    .map { $0.formatted(date: .abbreviated, time: .shortened) } ?? device.lastSleepDataReportTime ?? "—")
            }
            if myAir.report != nil {
                Button {
                    Task { await myAir.refresh() }
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
                .disabled(isWorking)
            }
        } header: {
            Text("État")
        }
    }
}

/// Une nuit myAir : date et score, puis masque, IAH, fuites et poses.
private struct NightRow: View {
    let night: MyAirNight

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(night.date?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? night.startDate)
                    .font(.body.weight(.semibold))
                Spacer()
                Text(night.sleepScore.map { "Score \($0.fr(0))" } ?? "Score —")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
            Text(details)
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        let poses = night.maskPairCount.map { "\($0.fr(0)) pose\($0 >= 2 ? "s" : "")" } ?? "— pose"
        return [
            "Masque \(MyAir.usageText(minutes: night.totalUsage))",
            "IAH \(night.ahi.map { $0.fr(1) } ?? "—")",
            "Fuites \(night.leakPercentile.map { "\($0.fr(0)) %" } ?? "—")",
            poses,
        ].joined(separator: " · ")
    }
}
