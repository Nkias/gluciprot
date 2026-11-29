import Foundation

// Types d'échange du fantôme : ce que Loop lui fournit (GhostInput) et ce qu'il décide (GhostDecision).
// Aucune de ces valeurs ne part vers la pompe.

/// Une mesure de glycémie.
public struct GlucosePoint: Codable, Equatable, Sendable {
    public var date: Date
    public var mgdl: Double

    public init(date: Date, mgdl: Double) {
        self.date = date
        self.mgdl = mgdl
    }
}

/// Moment de la journée d'un repas : valeurs brutes identiques à Gluciprote.
public enum MealMoment: String, Codable, Equatable, Sendable, CaseIterable {
    case breakfast, morningSnack, lunch, afternoonSnack, dinner, eveningSnack
}

/// Un repas passé, pour apprendre les habitudes.
public struct MealRecord: Codable, Equatable, Sendable {
    public var date: Date
    public var carbs: Double
    public var moment: MealMoment
    /// Identifiant de la saisie (UUID du repas dans Gluciprote) ; absent des anciennes données.
    /// Sert à reconnaître un repas dont l'heure a été corrigée, ou qui a été supprimé.
    public var id: String?

    public init(date: Date, carbs: Double, moment: MealMoment, id: String? = nil) {
        self.date = date
        self.carbs = carbs
        self.moment = moment
        self.id = id
    }
}

/// Réglages thérapeutiques en vigueur.
public struct TherapyValues: Codable, Equatable, Sendable {
    /// Sensibilité, en mg/dL par unité.
    public var sensitivity: Double
    /// Ratio glucides, en g par unité.
    public var carbRatio: Double
    public var target: Double
    public var suspendThreshold: Double
    public var maxBolus: Double

    public init(sensitivity: Double, carbRatio: Double, target: Double, suspendThreshold: Double, maxBolus: Double) {
        self.sensitivity = sensitivity
        self.carbRatio = carbRatio
        self.target = target
        self.suspendThreshold = suspendThreshold
        self.maxBolus = maxBolus
    }
}

/// Photo de la situation à chaque boucle de Loop.
public struct GhostInput: Codable, Equatable, Sendable {
    public var date: Date
    public var timeZone: TimeZone
    /// Les 3 dernières heures.
    public var glucose: [GlucosePoint]
    /// Prévision de Loop, 6 h.
    public var predicted: [GlucosePoint]
    public var insulinOnBoard: Double
    /// Correction complète calculée par Loop.
    public var loopCorrectionUnits: Double
    public var sensorReliable: Bool
    public var pumpReachable: Bool
    public var reservoir: Double?
    public var bolusInProgress: Bool
    public var activityActive: Bool
    public var lastAlcohol: Date?
    /// Les 90 derniers jours.
    public var meals: [MealRecord]
    public var therapy: TherapyValues
    /// Unités réellement délivrées depuis la boucle précédente.
    public var realBolusUnits: Double
    /// Prévision de Loop depuis la glycémie actuelle, effet de l'insuline seul (sans glucides, sans inertie,
    /// sans correction rétrospective) : le scénario sans repas de la garantie anti-hypo (§ 4 bis).
    public var predictedInsulinOnly: [GlucosePoint]
    /// Remarques du connecteur sur la façon dont l'entrée a été construite (« pompe simulée », repas
    /// illisibles…) : recopiées à la fin de la raison de la décision. Facultatif : absent des anciennes entrées.
    public var notes: [String]?
    /// Prévision sur mesure (Gluciprote) sur 4 h, avec glucides et recalage : base des décisions du moteur v4-2,
    /// la prévision de Loop servant de garde-fou (`ForecastGuard`). nil : absente (entrée d'avant la v4-2,
    /// reconstitution) → Loop seule ; vide : calcul impossible → aucune dose automatique.
    public var customPredicted: [GlucosePoint]?
    /// Même prévision sans glucides ni recalage : scénario « il ne mange pas » de la garantie anti-hypo.
    public var customPredictedInsulinOnly: [GlucosePoint]?
    /// Courbes d'insuline datées, du réglage de Loop (durée d'action, modèle). nil : entrée enregistrée avant la v4-2.
    public var insulinCurves: InsulinCurveHistory?

    /// Courbes à utiliser : celles de Loop, ou pour une entrée d'avant la v4-2, le réglage de l'époque.
    public var curves: InsulinCurveHistory { insulinCurves ?? .recordedBeforeV42 }
    /// Périodes de vacances (petit-déjeuner manuel). Facultatif : absent des anciennes entrées.
    public var vacations: [VacationPeriod]?
    /// Repas sautés ou différés par l'utilisateur (aujourd'hui et après). Facultatif : absent des anciennes entrées.
    public var mealChanges: [MealDayChange]?

    public init(date: Date, timeZone: TimeZone, glucose: [GlucosePoint], predicted: [GlucosePoint],
                insulinOnBoard: Double, loopCorrectionUnits: Double, sensorReliable: Bool,
                pumpReachable: Bool, reservoir: Double?, bolusInProgress: Bool, activityActive: Bool,
                lastAlcohol: Date?, meals: [MealRecord], therapy: TherapyValues, realBolusUnits: Double,
                predictedInsulinOnly: [GlucosePoint] = [], notes: [String]? = nil,
                vacations: [VacationPeriod]? = nil, customPredicted: [GlucosePoint]? = nil,
                customPredictedInsulinOnly: [GlucosePoint]? = nil, insulinCurves: InsulinCurveHistory? = nil,
                mealChanges: [MealDayChange]? = nil) {
        self.mealChanges = mealChanges
        self.date = date
        self.timeZone = timeZone
        self.glucose = glucose
        self.predicted = predicted
        self.insulinOnBoard = insulinOnBoard
        self.loopCorrectionUnits = loopCorrectionUnits
        self.sensorReliable = sensorReliable
        self.pumpReachable = pumpReachable
        self.reservoir = reservoir
        self.bolusInProgress = bolusInProgress
        self.activityActive = activityActive
        self.lastAlcohol = lastAlcohol
        self.meals = meals
        self.therapy = therapy
        self.realBolusUnits = realBolusUnits
        self.predictedInsulinOnly = predictedInsulinOnly
        self.notes = notes
        self.vacations = vacations
        self.customPredicted = customPredicted
        self.customPredictedInsulinOnly = customPredictedInsulinOnly
        self.insulinCurves = insulinCurves
    }
}

/// Mode du moteur.
/// - `ghost` : le fantôme raisonne comme s'il était SEUL (boucle fermée sans André) : l'insuline active des
///   verrous est celle de ses seules doses simulées (pas les bolus réels d'André), et les repas saisis
///   n'annulent ni la détection ni le pré-bolus (en boucle fermée, André ne les saisirait pas) ; ils ne servent
///   qu'à la comparaison, après coup. Tout le reste est inchangé (V1, V10, nuit, autres verrous, plafonds).
/// - `live` : semi-fermé et fermé (plus tard) : insuline active réelle et repas saisis pris en compte.
public enum EngineMode: String, Codable, Equatable, Sendable {
    case ghost, live
}

/// Période de vacances, jours locaux « AAAA-MM-JJ » inclus : petit-déjeuner jamais automatique.
public struct VacationPeriod: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var start: String
    public var end: String
    public var createdAt: Date

    public init(id: UUID = UUID(), start: String, end: String, createdAt: Date = Date()) {
        self.id = id
        self.start = start
        self.end = end
        self.createdAt = createdAt
    }

    /// Le jour « AAAA-MM-JJ » est dans la période (ordre alphabétique = ordre des dates).
    public func contains(day: String) -> Bool { start <= day && day <= end }
}

/// Verrous de sécurité V1 à V10 : un verrou actif bloque ou réduit la décision.
public enum SafetyLock: String, Codable, Equatable, Sendable, CaseIterable {
    case lowGlucose = "V1"
    case lowPrediction = "V2"
    case falling = "V3"
    case highIOB = "V4"
    case staleGlucose = "V5"
    case unreliableSensor = "V6"
    case pumpUncertain = "V7"
    case activity = "V8"
    case night = "V9"
    case alcohol = "V10"
}

/// Repas repéré dans la glycémie, sans saisie de l'utilisateur.
public struct DetectedMeal: Codable, Equatable, Sendable {
    public var start: Date
    public var estimatedCarbs: Double
    public var insufficientHistory: Bool
    public var knownMeals: Int

    public init(start: Date, estimatedCarbs: Double, insufficientHistory: Bool, knownMeals: Int) {
        self.start = start
        self.estimatedCarbs = estimatedCarbs
        self.insufficientHistory = insufficientHistory
        self.knownMeals = knownMeals
    }
}

/// Décision simulée du fantôme à une boucle donnée.
/// Les champs ajoutés après la première version ont une valeur par défaut au décodage : un ancien journal
/// reste lisible.
public struct GhostDecision: Codable, Equatable, Sendable {
    public var date: Date
    public var correctionUnits: Double
    public var mealUnits: Double
    public var locks: [SafetyLock]
    /// Repas repéré à cette boucle : renseigné seulement au début d'un épisode (pré-bolus ou montée).
    /// `start` = heure de la boucle qui l'a repéré.
    public var detectedMeal: DetectedMeal?
    /// Raison en français.
    public var reason: String
    public var realBolusUnits: Double
    public var glucose: Double?
    public var insulinOnBoard: Double
    /// Correction de plus de 5 U : l'utilisateur aurait dû valider.
    public var needsValidation: Bool
    /// Alerte « André mange-t-il ? » levée à cette boucle.
    public var alert: MealAlert?
    /// État de l'épisode de repas après cette boucle (repris à la boucle suivante).
    public var episode: MealEpisode?
    /// Épisode calculé sur moins de 30 repas connus.
    public var insufficientHistory: Bool
    /// Version de l'algorithme qui a pris la décision.
    public var algorithmVersion: String
    /// Repas saisis récents vus à cette boucle (6 dernières heures) : base de la comparaison du jour.
    public var enteredMeals: [MealRecord]
    /// Numéro d'ordre d'ajout dans le journal (attribué par `GhostJournal.append`, croissant).
    public var sequence: Int
    /// Prévision du repas, notée au début d'un épisode (même boucle que `detectedMeal`) : base de l'analyse
    /// repas par repas (§ 11 bis).
    public var mealForecast: MealForecast?
    /// Décision RECONSTITUÉE après coup (« Reconstitution » des 14 jours d'avant l'installation), pas prise en
    /// direct : affichage et analyse seulement, jamais lue par la logique de sécurité en direct (règle des 6 h
    /// des doses de repas, épisode, insuline active du fantôme, propositions). Absente du fichier si fausse.
    public var reconstructed: Bool {
        get { reconstructedMark == true }
        set { reconstructedMark = newValue ? true : nil }
    }
    /// Stockage de `reconstructed` : `nil` (non écrit) pour une décision prise en direct.
    var reconstructedMark: Bool?
    /// Mode de boucle joué par le fantôme à cette boucle (§ 2 bis). Absent : décision d'avant les modes, ou
    /// reconstituée (référence).
    public var loopMode: LoopMode?
    /// Semi-fermée : dose de repas PROPOSÉE à André, pas donnée dans la simulation (jamais comptée dans
    /// `totalUnits`). Absente du fichier si nulle.
    public var proposedMealUnits: Double {
        get { proposedMealStorage ?? 0 }
        set { proposedMealStorage = newValue > 0 && newValue.isFinite ? newValue : nil }
    }
    var proposedMealStorage: Double?
    /// Correction que les verrous ont empêchée : ce que le moteur aurait donné sans eux, en U. Absente si les
    /// verrous n'ont rien bloqué.
    public var blockedCorrectionUnits: Double?
    /// Unités de repas retirées par le plafond de 2 U par boucle. Absente si rien n'a été réduit.
    public var cappedMealUnits: Double?
    /// Correction à valider : la dose que l'utilisateur peut valider (règles ordinaires). Absente sinon.
    public var validationUnits: Double?

    public init(date: Date, correctionUnits: Double, mealUnits: Double, locks: [SafetyLock],
                detectedMeal: DetectedMeal?, reason: String, realBolusUnits: Double,
                glucose: Double?, insulinOnBoard: Double, needsValidation: Bool = false,
                alert: MealAlert? = nil, episode: MealEpisode? = nil, insufficientHistory: Bool = false,
                algorithmVersion: String = GhostEngine.algorithmVersion, enteredMeals: [MealRecord] = [],
                sequence: Int = 0, mealForecast: MealForecast? = nil) {
        self.date = date
        self.correctionUnits = correctionUnits
        self.mealUnits = mealUnits
        self.locks = locks
        self.detectedMeal = detectedMeal
        self.reason = reason
        self.realBolusUnits = realBolusUnits
        self.glucose = glucose
        self.insulinOnBoard = insulinOnBoard
        self.needsValidation = needsValidation
        self.alert = alert
        self.episode = episode
        self.insufficientHistory = insufficientHistory
        self.algorithmVersion = algorithmVersion
        self.enteredMeals = enteredMeals
        self.sequence = sequence
        self.mealForecast = mealForecast
    }

    private enum CodingKeys: String, CodingKey {
        case date, correctionUnits, mealUnits, locks, detectedMeal, reason, realBolusUnits, glucose,
             insulinOnBoard, needsValidation, alert, episode, insufficientHistory, algorithmVersion, enteredMeals,
             sequence, mealForecast, loopMode, blockedCorrectionUnits, cappedMealUnits, validationUnits
        case reconstructedMark = "reconstructed"
        case proposedMealStorage = "proposedMealUnits"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        correctionUnits = try c.decode(Double.self, forKey: .correctionUnits)
        mealUnits = try c.decode(Double.self, forKey: .mealUnits)
        locks = try c.decode([SafetyLock].self, forKey: .locks)
        detectedMeal = try c.decodeIfPresent(DetectedMeal.self, forKey: .detectedMeal)
        reason = try c.decode(String.self, forKey: .reason)
        realBolusUnits = try c.decode(Double.self, forKey: .realBolusUnits)
        glucose = try c.decodeIfPresent(Double.self, forKey: .glucose)
        insulinOnBoard = try c.decode(Double.self, forKey: .insulinOnBoard)
        // Champs ajoutés ensuite : absents d'un ancien journal.
        needsValidation = try c.decodeIfPresent(Bool.self, forKey: .needsValidation) ?? false
        alert = try c.decodeIfPresent(MealAlert.self, forKey: .alert)
        episode = try c.decodeIfPresent(MealEpisode.self, forKey: .episode)
        insufficientHistory = try c.decodeIfPresent(Bool.self, forKey: .insufficientHistory) ?? false
        algorithmVersion = try c.decodeIfPresent(String.self, forKey: .algorithmVersion) ?? "inconnue"
        enteredMeals = try c.decodeIfPresent([MealRecord].self, forKey: .enteredMeals) ?? []
        sequence = try c.decodeIfPresent(Int.self, forKey: .sequence) ?? 0
        mealForecast = try c.decodeIfPresent(MealForecast.self, forKey: .mealForecast)
        reconstructedMark = (try c.decodeIfPresent(Bool.self, forKey: .reconstructedMark)) == true ? true : nil
        // Mode inconnu (version plus récente) : lu comme absent.
        loopMode = (try? c.decodeIfPresent(String.self, forKey: .loopMode)).flatMap { $0.flatMap(LoopMode.init(rawValue:)) }
        proposedMealStorage = try c.decodeIfPresent(Double.self, forKey: .proposedMealStorage)
        blockedCorrectionUnits = try c.decodeIfPresent(Double.self, forKey: .blockedCorrectionUnits)
        cappedMealUnits = try c.decodeIfPresent(Double.self, forKey: .cappedMealUnits)
        validationUnits = try c.decodeIfPresent(Double.self, forKey: .validationUnits)
    }

    /// Total simulé : correction + repas.
    public var totalUnits: Double { correctionUnits + mealUnits }
}
