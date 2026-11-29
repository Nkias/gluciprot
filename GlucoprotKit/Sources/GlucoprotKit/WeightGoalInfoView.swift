import SwiftUI

/// Lignes de la Configuration sous les besoins : déficit, rythme, date estimée et avertissements.
struct WeightGoalSummary: View {
    let needs: EnergyNeeds
    let kgToLose: Double

    var body: some View {
        if needs.targetReached {
            Label("Poids cible atteint : l'objectif sert à garder ton poids.", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        } else if needs.deficit > 0 {
            LabeledContent("Calories en moins", value: "\(needs.deficit.fr(0)) kcal par jour")
            LabeledContent("Rythme estimé", value: "≈ \(needs.weeklyLoss.fr(2)) kg par semaine")
            if kgToLose > 0, let date = needs.estimatedDate {
                LabeledContent("Poids cible vers le", value: date.formatted(.dateTime.day().month(.wide).year()))
            }
        } else if kgToLose > 0 {
            Text("Choisis un rythme de perte pour estimer la date à laquelle tu atteindras ton poids cible.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }

        if needs.tooFast {
            Label("Cette date demande de perdre plus de 0,5 kg par semaine, plus vite que ce qui est généralement conseillé. Repousse-la ou parles-en à ta diététicienne.", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
        if needs.limitedByBasal {
            Label("Pour ne pas descendre sous ton métabolisme de base, l'objectif a été limité : la date estimée est plus tardive.", systemImage: "info.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
    }
}

/// Page « En savoir plus » : comment l'app estime les calories et le rythme de perte de poids.
struct WeightGoalInfoView: View {
    var body: some View {
        List {
            Section {
                Text("Ces chiffres sont des estimations, donnés **à titre indicatif**. Ils ne remplacent pas l'avis de ta diététicienne ni de ton équipe médicale.")
            }

            Section("1. Le métabolisme de base") {
                Text("C'est ce que ton corps dépense au repos, juste pour fonctionner. L'app utilise la formule de Mifflin-St Jeor :")
                Text("Femme : 10 × poids + 6,25 × taille − 5 × âge − 161\nHomme : 10 × poids + 6,25 × taille − 5 × âge + 5")
                    .font(.callout.monospaced())
                Text("Poids en kg, taille en cm, âge en années.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("2. Les besoins pour garder ton poids") {
                Text("Le métabolisme de base est multiplié selon ton activité habituelle :")
                Text("Sédentaire × 1,2\nLégère × 1,375\nModérée × 1,55\nIntense × 1,725")
                    .font(.callout.monospaced())
            }

            Section("3. L'objectif pour perdre du poids") {
                Text("Perdre 1 kg de graisse correspond à environ 7 700 kcal. On retire donc chaque jour des calories aux besoins :")
                Text("• Perdre doucement : 250 kcal de moins par jour, environ 1 kg par mois.\n• Perdre : 500 kcal de moins par jour, environ 2 kg par mois.")
                Text("L'objectif ne descend jamais sous le métabolisme de base : manger moins fatigue et rend les hypos plus probables.")
            }

            Section("4. Avec un poids cible") {
                Text("**Selon un rythme** : tu choisis le rythme, l'app estime la date.")
                Text("date ≈ aujourd'hui + (kilos à perdre × 7 700) ÷ calories en moins par jour")
                    .font(.callout.monospaced())
                Text("**Selon une date** : tu choisis la date, l'app calcule les calories à retirer.")
                Text("calories en moins par jour = (kilos à perdre × 7 700) ÷ nombre de jours")
                    .font(.callout.monospaced())
                Text("Exemple : 6 kg à perdre en 6 mois (182 jours) → 6 × 7 700 ÷ 182 ≈ 254 kcal de moins par jour.")
                    .foregroundStyle(.secondary)
                Text("Au-delà de 0,5 kg par semaine, l'app affiche un avertissement : c'est plus rapide que ce qui est généralement conseillé.")
            }

            Section("Les limites") {
                Text("• La formule se trompe d'environ 10 % selon les personnes. Regarde l'évolution réelle de ton poids sur 3 ou 4 semaines pour ajuster.")
                Text("• En perdant du poids, on dépense un peu moins : la perte ralentit. Mets ton poids à jour régulièrement, tout est recalculé aussitôt.")
                Text("• Les calories des aliments sont des moyennes : un repas compté reste une approximation.")
                Text("• En mangeant moins de glucides, les doses d'insuline peuvent devoir baisser. Parles-en à ton équipe médicale pour éviter les hypos.")
                Text("• Les repères de ta diététicienne (protéines, potassium, sel) restent prioritaires sur l'objectif de calories.")
            }
        }
        .navigationTitle("Calcul des calories")
        .navigationBarTitleDisplayMode(.inline)
    }
}
