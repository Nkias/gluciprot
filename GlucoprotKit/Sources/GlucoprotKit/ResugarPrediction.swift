import SwiftUI

/// Repères concrets pour le sucre rapide, pour une personne qui débute : des grammes ne parlent pas,
/// des morceaux de sucre et des verres de jus, si.
enum QuickSugar {
    /// Ce qu'est un sucre rapide, en une phrase.
    static let definition = "Un sucre rapide passe très vite dans le sang : sucre, jus de fruits, soda classique, miel."

    /// « 3 morceaux de sucre, ou 1 petit verre (15 cl) de jus… » pour la quantité donnée.
    static func examples(_ grams: Double) -> String {
        // Morceau de sucre n° 4 : 5 g. Jus d'orange ou soda classique : environ 10 g pour 10 cl.
        let cubes = max(1, Int((grams / 5).rounded()))
        let centiliters = max(5, Int((grams / 5).rounded()) * 5)
        var text = "\(cubes) morceau\(cubes > 1 ? "x" : "") de sucre, ou \(centiliters) cl de jus de fruits ou de soda classique (un petit verre fait 15 cl ; pas de « light » ni de « zéro », ils n'ont pas de sucre)"
        // Une cuillère à soupe de miel : environ 15 g de sucre.
        let spoons = (grams / 15).rounded()
        if spoons >= 1 && abs(grams - spoons * 15) < 3 {
            text += ", ou \(Int(spoons)) cuillère\(spoons > 1 ? "s" : "") à soupe de miel"
        }
        return text
    }

    /// Ce qui ne remonte pas assez vite, à ne pas prendre pour se resucrer.
    static let avoid = "Évite chocolat, biscuits, gâteaux ou un fruit entier : le gras et les fibres ralentissent la remontée."
}

/// Hypo ou resucrage : démarche à suivre et glycémie attendue avec ce qui est en train d'être mangé.
struct ResugarPrediction: View {
    @Environment(Store.self) private var store
    let glucose: Double
    /// Glucides des aliments saisis (le resucrage).
    let carbs: Double
    let insulinOnBoard: Double?
    let isHypo: Bool

    var body: some View {
        let settings = store.settings
        let unit = settings.glucoseUnit
        let severe = glucose < 54 * unit.fromMgdl
        let iob = insulinOnBoard ?? 0
        let (goal, needed, suggested) = Self.advice(glucose: glucose, insulinOnBoard: iob, settings: settings, at: .now)

        VStack(alignment: .leading, spacing: 8) {
            if isHypo {
                Label(severe ? "Hypoglycémie sévère" : "Hypoglycémie", systemImage: "exclamationmark.octagon.fill")
                    .font(.headline)
                    .foregroundStyle(.red)

                VStack(alignment: .leading, spacing: 4) {
                    step(1, "Arrête ce que tu fais et resucre-toi tout de suite avec \(suggested.fr(0)) g de sucre rapide, par exemple : \(QuickSugar.examples(suggested)). \(QuickSugar.avoid)")
                    step(2, "Pas de bolus, même pour ce que tu manges pour te resucrer.")
                    step(3, "Recontrôle ta glycémie 15 minutes après. Encore sous \(settings.formatGlucose(unit.hypoThreshold)) : reprends 15 g (\(QuickSugar.examples(15))) et recontrôle.")
                    step(4, "Une fois remontée, si ton prochain repas est dans plus d'une heure, prends un féculent pour tenir : par exemple une tranche de pain, 2 biscottes ou une compote avec un yaourt.")
                    if severe {
                        step(5, "Sous \(settings.formatGlucose(54 * unit.fromMgdl)), préviens quelqu'un et ne reste pas sans personne près de toi. En cas de malaise ou de confusion, ton entourage appelle le 15 (glucagon si tu ne peux pas avaler).")
                            .foregroundStyle(.red)
                    }
                }
                .font(.footnote)
            } else {
                Label("Resucrage : pas de bolus", systemImage: "cube.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
            }

            Divider()

            if iob > 0 {
                Text("Insuline encore active : \(iob.fr(2)) U, elle va encore faire baisser ta glycémie d'environ \(settings.formatGlucose(iob * settings.sensitivity)).")
                    .font(.footnote)
            }

            if carbs > 0, let predicted = BolusCalculator.predictedGlucose(from: glucose, carbs: carbs, bolus: 0, insulinOnBoard: iob, settings: settings, at: .now) {
                let stillLow = predicted < settings.rangeLow
                let tooHigh = predicted > settings.rangeHigh
                LabeledContent("Avec \(carbs.fr()) g de glucides, dans 30 à 60 min", value: "≈ \(settings.formatGlucose(max(0, predicted)))")
                    .font(.subheadline.bold())
                    .foregroundStyle(stillLow ? .red : tooHigh ? .orange : .green)
                if stillLow {
                    let more = max(0, needed - carbs)
                    Text("Pas assez pour remonter : ajoute environ \(more.fr(0)) g de sucre rapide, par exemple \(QuickSugar.examples(more)).")
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else if tooHigh {
                    Text("Tu risques de dépasser \(settings.formatGlucose(settings.rangeHigh)) : \(needed.fr(0)) g suffiraient.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Pour remonter vers \(settings.formatGlucose(goal)), il faut environ \(needed.fr(0)) g de glucides. Ajoute ce que tu manges pour voir la glycémie attendue.")
                    .font(.footnote)
            }

            Text("Estimation à partir de ta sensibilité et de ton ratio : 1 g de glucides fait monter d'environ \(settings.formatGlucose(settings.carbRatio(at: .now) > 0 ? settings.sensitivity / settings.carbRatio(at: .now) : 0)). \(QuickSugar.definition) Un aliment gras ou riche en protéines (pain au lait, chocolat) remonte plus lentement. Applique en priorité le protocole de ton équipe médicale.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    /// Objectif du resucrage (revenir dans la plage, sans viser plus haut que la cible), glucides nécessaires
    /// et sucre rapide conseillé (15 g au moins, par 5 g). Aussi noté dans le journal des prévisions.
    static func advice(glucose: Double, insulinOnBoard: Double, settings: Settings, at date: Date) -> (goal: Double, needed: Double, suggested: Double) {
        let unit = settings.glucoseUnit
        let goal = min(settings.targetGlucose, max(settings.rangeLow + 20 * unit.fromMgdl, settings.rangeLow))
        let needed = BolusCalculator.carbsNeeded(from: glucose, to: goal, insulinOnBoard: insulinOnBoard, settings: settings, at: date)
        return (goal, needed, max(15, (needed / 5).rounded(.up) * 5))
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(number).").bold()
            Text(text)
        }
    }
}
