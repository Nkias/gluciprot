import Foundation

// Réglages de l'algorithme que le débrief du soir peut corriger (spec § 11 bis), chacun dans des bornes fixes.
// Les sécurités ne sont PAS ici et ne peuvent pas l'être : verrous V1 à V10, nuit 0 h – 6 h, plancher anti-hypo
// de 100 mg/dL sans repas, plafonds (1 U et 3 U/h pour la correction, 2 U par dose et 6 U/h pour le repas,
// 2 U par boucle), validation au-delà de 5 U, maximum de 80 %, règle des 30 repas, réglages de traitement du
// diabétologue. Elles restent des constantes `static let` de leurs fichiers : aucun nom de paramètre ne les
// désigne, donc `applying` rejette toute proposition qui les vise.

/// Proposition de correction d'un réglage (venue de Claude ou de l'écran) : ancienne et nouvelle valeur.
public struct SettingChange: Codable, Equatable, Sendable {
    public var parameter: String
    public var from: Double
    public var to: Double
    public var reason: String

    public init(parameter: String, from: Double, to: Double, reason: String) {
        self.parameter = parameter
        self.from = from
        self.to = to
        self.reason = reason
    }
}

/// Réglages de l'algorithme, numérotés (retour arrière possible en gardant les versions précédentes).
/// Toujours dans les bornes : propriétés en lecture seule, initialiseur et décodage qui bornent chaque valeur,
/// `applying` qui refuse toute valeur hors bornes. Le moteur ne peut donc recevoir qu'une valeur validée.
public struct AlgorithmSettings: Codable, Equatable, Sendable {
    /// Numéro de version, augmenté à chaque correction acceptée.
    public private(set) var version: Int
    /// Pente de montée hors fenêtre habituelle, mg/dL/min sur 15 min.
    public private(set) var riseSlope: Double
    /// Pente de montée dans la fenêtre habituelle, mg/dL/min sur 15 min.
    public private(set) var riseSlopeInWindow: Double
    /// Avance du pré-bolus sur l'heure habituelle, en min.
    public private(set) var preBolusLead: Double
    /// Part du bolus estimé donnée en pré-bolus.
    public private(set) var preBolusShare: Double
    /// Part totale du bolus estimé (pré-bolus compris) ; jamais au-delà de 80 % (borne haute).
    public private(set) var totalShare: Double
    /// Centile de l'estimation basse des glucides.
    public private(set) var carbPercentile: Double
    /// Décalage des heures habituelles par moment (clé = valeur brute de `MealMoment`), en min.
    public private(set) var usualStartOffsets: [String: Double]

    /// Valeurs par défaut = spec § 4 et § 4 bis (version 1). Valeur hors bornes → ramenée à la borne ;
    /// valeur non finie → défaut ; décalage d'un moment inconnu ou non fini → ignoré.
    public init(version: Int = 1, riseSlope: Double = 2.0, riseSlopeInWindow: Double = 1.5,
                preBolusLead: Double = 15, preBolusShare: Double = 0.3, totalShare: Double = 0.8,
                carbPercentile: Double = 0.25, usualStartOffsets: [String: Double] = [:]) {
        self.version = version
        self.riseSlope = Self.bounded("riseSlope", riseSlope, fallback: 2.0)
        self.riseSlopeInWindow = Self.bounded("riseSlopeInWindow", riseSlopeInWindow, fallback: 1.5)
        self.preBolusLead = Self.bounded("preBolusLead", preBolusLead, fallback: 15)
        self.preBolusShare = Self.bounded("preBolusShare", preBolusShare, fallback: 0.3)
        self.totalShare = Self.bounded("totalShare", totalShare, fallback: 0.8)
        self.carbPercentile = Self.bounded("carbPercentile", carbPercentile, fallback: 0.25)
        var offsets: [String: Double] = [:]
        for (moment, value) in usualStartOffsets where Self.bounds[Self.offsetPrefix + moment] != nil && value.isFinite {
            offsets[moment] = Self.bounded(Self.offsetPrefix + moment, value, fallback: 0)
        }
        self.usualStartOffsets = offsets
    }

    /// Valeurs de la spec § 4 et § 4 bis (version 1).
    public static let `default` = AlgorithmSettings()

    /// Valeur ramenée dans les bornes du paramètre ; non finie → `fallback`.
    static func bounded(_ parameter: String, _ value: Double, fallback: Double) -> Double {
        guard value.isFinite, let range = bounds[parameter] else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    static let offsetPrefix = "usualStartOffset."

    /// Bornes de chaque paramètre réglable. Tout nom absent de cette table est refusé.
    public static let bounds: [String: ClosedRange<Double>] = {
        var b: [String: ClosedRange<Double>] = [
            "riseSlope": 1.0...3.0,
            "riseSlopeInWindow": 1.0...2.5,
            "preBolusLead": 5...30,
            "preBolusShare": 0.1...0.4,
            "totalShare": 0.5...0.8,
            "carbPercentile": 0.15...0.5
        ]
        for moment in MealMoment.allCases { b[offsetPrefix + moment.rawValue] = -60...60 }
        return b
    }()

    /// Noms des paramètres réglables, dans un ordre stable.
    public static let parameterNames: [String] =
        ["riseSlope", "riseSlopeInWindow", "preBolusLead", "preBolusShare", "totalShare", "carbPercentile"]
        + MealMoment.allCases.map { offsetPrefix + $0.rawValue }

    /// Valeur actuelle d'un paramètre réglable ; `nil` pour un nom inconnu (sécurités comprises).
    public func value(of parameter: String) -> Double? {
        switch parameter {
        case "riseSlope": return riseSlope
        case "riseSlopeInWindow": return riseSlopeInWindow
        case "preBolusLead": return preBolusLead
        case "preBolusShare": return preBolusShare
        case "totalShare": return totalShare
        case "carbPercentile": return carbPercentile
        default:
            guard Self.bounds[parameter] != nil, parameter.hasPrefix(Self.offsetPrefix) else { return nil }
            return usualStartOffsets[String(parameter.dropFirst(Self.offsetPrefix.count))] ?? 0
        }
    }

    /// Décalage de l'heure habituelle d'un moment, en min (0 par défaut, hors bornes → 0).
    func usualStartOffset(_ moment: MealMoment) -> Double {
        let value = usualStartOffsets[moment.rawValue] ?? 0
        return value.isFinite && (-60...60).contains(value) ? value : 0
    }

    private mutating func set(_ parameter: String, _ value: Double) {
        switch parameter {
        case "riseSlope": riseSlope = value
        case "riseSlopeInWindow": riseSlopeInWindow = value
        case "preBolusLead": preBolusLead = value
        case "preBolusShare": preBolusShare = value
        case "totalShare": totalShare = value
        case "carbPercentile": carbPercentile = value
        default: usualStartOffsets[String(parameter.dropFirst(Self.offsetPrefix.count))] = value
        }
    }

    /// Applique les corrections une à une. Rejetée : paramètre inconnu (toute sécurité), valeur non finie ou hors
    /// bornes, ancienne valeur différente de la valeur actuelle. Au moins une acceptée → version + 1.
    public static func applying(_ changes: [SettingChange], to settings: AlgorithmSettings)
        -> (AlgorithmSettings, rejected: [SettingChange]) {
        var result = settings
        var rejected: [SettingChange] = []
        var accepted = 0
        for change in changes {
            guard let range = bounds[change.parameter], let current = result.value(of: change.parameter),
                  change.from.isFinite, change.to.isFinite, range.contains(change.to),
                  abs(change.from - current) < 1e-9 else {
                rejected.append(change)
                continue
            }
            result.set(change.parameter, change.to)
            accepted += 1
        }
        if accepted > 0 { result.version += 1 }
        return (result, rejected)
    }

    // MARK: - Décodage tolérant

    private enum CodingKeys: String, CodingKey {
        case version, riseSlope, riseSlopeInWindow, preBolusLead, preBolusShare, totalShare, carbPercentile,
             usualStartOffsets
    }

    /// Champ absent, non fini ou hors bornes dans le fichier : valeur par défaut (jamais une valeur hors bornes).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlgorithmSettings.default
        func read(_ key: CodingKeys, _ fallback: Double) -> Double {
            guard let v = try? c.decodeIfPresent(Double.self, forKey: key), let range = Self.bounds[key.stringValue],
                  v.isFinite, range.contains(v) else { return fallback }
            return v
        }
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? d.version
        riseSlope = read(.riseSlope, d.riseSlope)
        riseSlopeInWindow = read(.riseSlopeInWindow, d.riseSlopeInWindow)
        preBolusLead = read(.preBolusLead, d.preBolusLead)
        preBolusShare = read(.preBolusShare, d.preBolusShare)
        totalShare = read(.totalShare, d.totalShare)
        carbPercentile = read(.carbPercentile, d.carbPercentile)
        let offsets = (try? c.decodeIfPresent([String: Double].self, forKey: .usualStartOffsets)) ?? [:]
        usualStartOffsets = offsets.filter { key, value in
            Self.bounds[Self.offsetPrefix + key]?.contains(value) == true && value.isFinite
        }
    }
}

/// Courbe d'action d'une insuline : modèle exponentiel de Loop (durée, pic, délai). Sert à l'insuline active du
/// fantôme, au rejeu, à la reconstitution et à la part d'effet déjà produite dans la correction sur mesure
/// (`ForecastGuard.fullCorrection`). Jamais une constante : elle vient du réglage de Loop (`InsulinCurveHistory`).
public struct InsulinCurve: Codable, Equatable, Sendable {
    public var durationMinutes: Double
    public var peakMinutes: Double
    public var delayMinutes: Double

    public init(durationMinutes: Double, peakMinutes: Double, delayMinutes: Double) {
        self.durationMinutes = durationMinutes
        self.peakMinutes = peakMinutes
        self.delayMinutes = delayMinutes
    }

    /// Délai compris.
    public var totalMinutes: Double { durationMinutes + delayMinutes }

    /// Part de l'effet total déjà produite `minutes` après une dose (0 pendant le délai, 1 à la fin), comme
    /// `ExponentialInsulinModel` de LoopKit. Courbe incohérente (durée ≤ 2 × pic) : 0, la dose est comptée entière.
    public func cumulativeEffect(minutes: Double) -> Double {
        let t = minutes - delayMinutes
        let td = durationMinutes, tp = peakMinutes
        guard t.isFinite, t > 0, td.isFinite, tp.isFinite, tp > 0, td > 2 * tp else { return 0 }
        guard t < td else { return 1 }
        let tau = tp * (1 - tp / td) / (1 - 2 * tp / td)
        let a = 2 * tau / td
        let s = 1 / (1 - a + (1 + a) * exp(-td / tau))
        let remaining = 1 - s * (1 - a) * ((pow(t, 2) / (tau * td * (1 - a)) - t / tau - 1) * exp(-t / tau) + 1)
        return min(1, max(0, 1 - remaining))
    }
}

/// Historique des courbes d'insuline, transmis par Loop à chaque boucle (copie de son réglage daté,
/// `InsulinActionHistory` de LoopKit) : chaque dose est calculée avec la courbe en vigueur à son début.
public struct InsulinCurveHistory: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var date: Date
        public var curve: InsulinCurve

        public init(date: Date, curve: InsulinCurve) {
            self.date = date
            self.curve = curve
        }
    }

    /// Triées par date, jamais vide.
    public private(set) var entries: [Entry]

    public init?(entries: [Entry]) {
        let sorted = entries.sorted { $0.date < $1.date }
        guard !sorted.isEmpty else { return nil }
        self.entries = sorted
    }

    private enum CodingKeys: String, CodingKey { case entries }

    /// Un journal abîmé (entrées vides) ne passe pas : `curve(at:)` suppose au moins une entrée.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let history = Self(entries: try container.decode([Entry].self, forKey: .entries)) else {
            throw DecodingError.dataCorruptedError(forKey: .entries, in: container,
                                                   debugDescription: "historique des courbes d'insuline vide")
        }
        self = history
    }

    /// Courbe en vigueur à `date` ; avant la première, la première.
    public func curve(at date: Date) -> InsulinCurve {
        entries.last { $0.date <= date }?.curve ?? entries[0].curve
    }

    /// Plus longue durée (délai compris) : au-delà, aucune dose n'agit plus.
    public var longestMinutes: Double { entries.map(\.curve.totalMinutes).max() ?? 0 }

    /// Entrées enregistrées avant la v4-2 (sans historique) : le réglage de Loop de l'époque, tel qu'il a été
    /// appliqué (6 h jusqu'au passage à 4 h le 03/11/2026 à 21:34:50, rapide adulte : pic 75 min, délai 10 min).
    /// Un fait passé, pas un réglage : les entrées nouvelles portent toujours l'historique de Loop.
    public static let recordedBeforeV42 = InsulinCurveHistory(entries: [
        Entry(date: .distantPast, curve: InsulinCurve(durationMinutes: 360, peakMinutes: 75, delayMinutes: 10)),
        Entry(date: ISO8601DateFormatter().date(from: "2026-11-03T20:34:50Z")!,
              curve: InsulinCurve(durationMinutes: 240, peakMinutes: 75, delayMinutes: 10)),
    ])!
}
