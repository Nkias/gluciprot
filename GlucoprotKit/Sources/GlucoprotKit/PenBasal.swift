import SwiftUI

/// Injection de basale au stylo, quand la pompe est en panne ou arrêtée.
/// Elle n'est jamais envoyée à Loop : seule Gluciprote la garde (journée, Santé, bandeau).
struct PenBasalInjection: Identifiable, Codable, Hashable {
    var id = UUID()
    var date: Date
    var units: Double
    var insulin: String
}

extension PenBasalInjection {
    /// Durée d'action retenue pour une basale lente : le bandeau reste affiché 24 h.
    static let activeDuration: TimeInterval = 24 * 3600

    /// Insulines lentes proposées ; « Autre » pour le reste.
    static let insulins = ["Tresiba", "Toujeo", "Lantus", "Abasaglar", "Levemir", "Autre"]

    func isActive(at now: Date) -> Bool {
        now >= date && now < date.addingTimeInterval(Self.activeDuration)
    }

    var bannerText: String {
        "Basale au stylo en cours (\(units.fr(1)) U à \(date.formatted(date: .omitted, time: .shortened))) : la prévision de Loop n'en tient pas compte. Si la pompe tourne encore, suspends sa basale pour éviter deux basales."
    }
}

extension Store {
    /// Injections de basale au stylo d'un jour, de la plus ancienne à la plus récente.
    func penBasals(on day: Date) -> [PenBasalInjection] {
        guard let interval = Calendar.current.dateInterval(of: .day, for: day) else { return [] }
        return penBasals.filter { interval.contains($0.date) }.sorted { $0.date < $1.date }
    }

    /// Unités de basale injectées au stylo ce jour-là.
    func penBasalUnits(on day: Date) -> Double {
        penBasals(on: day).reduce(0) { $0 + $1.units }
    }

    func upsert(_ injection: PenBasalInjection) {
        if let index = penBasals.firstIndex(where: { $0.id == injection.id }) {
            penBasals[index] = injection
        } else {
            penBasals.append(injection)
        }
    }
}

/// Voie du bolus quand une pompe est configurée dans Loop.
enum BolusRoute {
    case pump, pen

    /// Après chaque repas enregistré, on revient à la pompe : le stylo se rechoisit à chaque fois.
    var afterSave: BolusRoute { .pump }
}

enum BolusAction: Equatable {
    /// Loop calcule et envoie le bolus à la pompe, après confirmation.
    case presentPump
    /// Dose injectée à la main (stylo ou pompe sans Loop) : seulement notée dans Loop, jamais envoyée.
    case logManual
    case none
}

/// Un bolus au stylo ne doit JAMAIS partir à la pompe : seule la voie « pompe » avec une pompe configurée l'envoie.
func bolusAction(route: BolusRoute, pumpConfigured: Bool) -> BolusAction {
    pumpConfigured && route == .pump ? .presentPump : .logManual
}

// MARK: - Bandeau

/// Rappel affiché en haut de Journée et de Repas tant qu'une basale au stylo est active.
struct PenBasalBanner: View {
    @Environment(Store.self) private var store

    var body: some View {
        if let pen = store.penBasals.filter({ $0.isActive(at: .now) }).max(by: { $0.date < $1.date }) {
            Section {
                Label(pen.bannerText, systemImage: "syringe")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Journée

/// Basale au stylo de la journée : liste et bouton d'ajout (avec ou sans pompe).
struct PenBasalDaySection: View {
    @Environment(Store.self) private var store
    let day: Date

    var body: some View {
        let injections = store.penBasals(on: day)
        Section {
            ForEach(injections) { injection in
                NavigationLink {
                    PenBasalEditor(injection: injection)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("\(injection.units.fr(1)) U · \(injection.insulin)", systemImage: "syringe")
                        Text(injection.date.formatted(date: .omitted, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                let ids = Set(offsets.map { injections[$0].id })
                store.penBasals.removeAll { ids.contains($0.id) }
            }
            NavigationLink {
                PenBasalEditor(injection: nil, defaultDate: Calendar.current.isDateInToday(day) ? .now : day)
            } label: {
                Label("Ajouter une basale au stylo", systemImage: "plus.circle")
            }
        } header: {
            Text("Basale au stylo")
        } footer: {
            Text("Pour les jours où la pompe est en panne ou arrêtée. Cette injection reste dans Gluciprote : elle n'est pas envoyée à Loop.")
        }
    }
}

struct PenBasalEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PenBasalInjection
    private let isNew: Bool

    init(injection: PenBasalInjection?, defaultDate: Date = .now) {
        _draft = State(initialValue: injection ?? PenBasalInjection(date: defaultDate, units: 0, insulin: Self.lastInsulin))
        isNew = injection == nil
    }

    /// Insuline proposée par défaut : Tresiba, la basale habituelle.
    private static let lastInsulin = PenBasalInjection.insulins[0]

    var body: some View {
        Form {
            Section {
                DatePicker("Heure", selection: $draft.date)
                Picker("Insuline", selection: $draft.insulin) {
                    ForEach(PenBasalInjection.insulins, id: \.self) { Text($0).tag($0) }
                }
                NumberRow(title: "Dose", value: $draft.units, unit: "U")
            } footer: {
                Text("La basale au stylo est comptée dans le total d'insuline et dans Santé, jamais envoyée à Loop.")
            }
            if !isNew {
                Section {
                    Button("Supprimer", role: .destructive) {
                        store.penBasals.removeAll { $0.id == draft.id }
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(isNew ? "Basale au stylo" : "Modifier")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Enregistrer") {
                    store.upsert(draft)
                    dismiss()
                }
                .disabled(draft.units <= 0)
            }
        }
    }
}
