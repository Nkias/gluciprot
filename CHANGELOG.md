# Journal des changements

Format inspiré de [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/). Le projet suit la numérotation
sémantique à partir de la 1.0.0.

## [1.1.1] : 2026-12-04

### Corrigé
- Prévisions de Gluciprote complètes quand Loop pilote la pompe : les doses automatiques de Loop et l'écart de basale
  (hausse, baisse, coupure) sont comptés, comme dans Loop. La basale programmée reste le point d'équilibre.
- En mode PDM (pompe simulée), seuls les bolus faits ou déclarés par l'utilisateur sont comptés : les doses de la
  pompe simulée ne sont jamais arrivées.
- Les trois moteurs de prévision (sur mesure, Loop, oref) prennent en compte une dose négative (basale coupée).

## [1.1.0] : 2026-12-04

**Expérimental, non certifié, sans garantie** : voir l'avertissement médical du [README](README.md).

### Ajouté
- Bouton **Alertes** (menu ☰ › RÉGLAGES, Configuration et réglages de Loop, un seul réglage) : coupe toutes les
  notifications pour 1 h, 4 h, jusqu'au lendemain 7 h ou jusqu'à réactivation, sauf les alertes d'hypo.
- **Envoyer le reste** d'un repas automatique : depuis la notification, une carte de l'écran Loop ou l'écran Repas,
  avec la taille du repas (plus petit, habituel, plus gros) ou les glucides estimés ; dose bornée par le calcul du
  moment et soumise aux verrous. Repas finalement plus petit : alerte avec le choix de couper la basale ou non.
- Détail du complément après un repas automatique (repas + correction − insuline active).
- Journal de l'insuline : statut de chaque dose (injectée, appliquée pour les basales, déclarée, non envoyée).
- Pompe vraiment suspendue signalée en tête de l'écran Loop, avec reprise en un geste et la cause dans « Échec de Loop ».

### Modifié
- « Suspendre la basale » pose une basale temporaire à 0 maintenue par Loop au lieu d'arrêter la pompe : Loop
  continue de boucler et la basale programmée reprend seule à la fin.
- Les bolus faits à part dans Loop (déclarés après un bolus au PDM, ou envoyés depuis l'écran Loop) comptent dans
  toutes les prévisions, alertes, analyses et dans l'insuline active de Gluciprote.
- La prévision IA sur 6 h reçoit les doses réelles de la pompe.

### Corrigé
- Alerte « Trop haut après le repas » envoyée alors que la glycémie était nettement sous la prévision.
- Pré-bolus fait dans Loop avant le repas ignoré par la prévision (fausses alertes d'hyper et de baisse anormale).
- Patch MedtrumKit (état « Pompe suspendue » mis en évidence), appliqué par `gluciprote/appliquer-patchs.sh`.

## [1.0.0] : 2026-11-29

Première version publique du code source. **Expérimental, non certifié, sans garantie** : voir l'avertissement
médical du [README](README.md).

### Ajouté
- Comptage des glucides et des protéines : aliments (Ciqual, Open Food Facts), recettes, photo de l'assiette,
  recherche web d'un plat, coach de repas.
- Prévision de la glycémie et rapports pour l'équipe médicale (graphiques, PDF, texte rédigé par une IA).
- Intégration à Loop (boucle ouverte et semi-fermée), capteur FreeStyle Libre via LibreLinkUp et pompe Medtrum.
- **IA au choix** : clé Claude (Anthropic) ou clé OpenAI, saisie dans l'app et rangée dans le Trousseau iOS.
- Garde-fous de dose : aucun bolus automatique, validation par Face ID, verrou global `AutomaticBolus.allowed`.
- Installation par un Mac avec Xcode ou par compilation dans le navigateur (GitHub Actions et TestFlight).
- myAir (ResMed), facultatif et non officiel : réglages techniques et identifiants saisis par l'utilisateur.

### Limites connues
- Le Browser Build n'a pas été vérifié de bout en bout avec les patchs de Gluciprote.
- Les fonctions d'IA ont été essayées avec une vraie clé par une seule personne, sans couverture complète.
- La compilation sur Mac Intel avec Xcode 26.6 reste à confirmer.
