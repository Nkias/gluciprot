# Journal des changements

Format inspiré de [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/). Le projet suit la numérotation
sémantique à partir de la 1.0.0.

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
