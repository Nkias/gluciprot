# Gluciprote

[![CI](https://github.com/Nkias/gluciprot/actions/workflows/ci.yml/badge.svg)](https://github.com/Nkias/gluciprot/actions/workflows/ci.yml)

Application iOS pour les personnes diabétiques qui veulent compter leurs glucides et leurs protéines sans tout peser à la main. L’application pilote aussi une pompe à insuline en boucle semi-fermée et fermée.
Elle se compile soi-même, s'appuie sur [Loop](https://loopkit.github.io/loopdocs/) et
fonctionne avec un capteur FreeStyle Libre et une pompe Medtrum.

*[English version](README.en.md)*

> ## ⚠️ Avertissement médical, à lire avant tout
>
> **Gluciprote est un logiciel expérimental et personnel.** Il n'est **pas certifié comme dispositif
> médical**, il n'est validé par aucune autorité et il est fourni **sans aucune garantie**. Il peut se
> tromper, planter ou donner des propositions de dose fausses. Il peut piloter une vraie pompe à insuline :
> une erreur peut provoquer une hypoglycémie ou une hyperglycémie graves.
>
> - Chacun le compile et l'utilise **sous sa propre responsabilité**, avec l'avis de son diabétologue.
> - Les estimations des repas (photo, recherche, IA) sont **approximatives** : vérifie chaque valeur.
> - Une IA peut se tromper. Elle explique et propose, elle ne remplace jamais ton équipe soignante.
> - Garde toujours un moyen de corriger et de mesurer sans l'app (stylo, lecteur de glycémie).
> - **Nous ne distribuons aucune application compilée** : pas d'App Store, pas de TestFlight public.
>   Ce dépôt contient uniquement le code source.

## Garde-fous de la boucle

- **Aucun bolus automatique** : un verrou global (`AutomaticBolus.allowed`) est fermé par défaut. Toute dose
  d'insuline en bolus, y compris celle d'un repas, est **proposée** puis **validée par la personne** (avec Face ID).
  Le bouton « Je vais manger » d'une notification ouvre l'app et propose la dose : il ne l'envoie pas seul.
- Loop peut en revanche régler la **basale** (basales temporaires, baisses et coupures). Les hausses
  automatiques de la basale sont interdites la nuit, de 0 h à 6 h.
- Changer le mode de boucle ou l'algorithme qui pilote la pompe demande une confirmation par Face ID dès que le
  mode choisi n'est pas la boucle ouverte, même pendant une panne de capteur.
- Ces règles sont dans `LoopV4Kit` et dans les patchs de `gluciprote/patches/`. Relis-les avant de t'en servir.

## Ce que fait Gluciprote

- **Compter les glucides et les protéines** d'un repas : base d'aliments (table Ciqual, Open Food Facts),
  recettes, photo de l'assiette analysée par une IA, recherche web d'un plat introuvable.
- **Prédire la glycémie** après un repas et repérer ce qui s'est passé (coach de repas).
- **Une boucle semi-fermée avec Loop** : Gluciprote prépare, Loop et la personne valident.
- **Un capteur Libre** (via LibreLinkUp) et **une pompe Medtrum** (grâce à
  [MedtrumKit](https://github.com/jbr7rr/MedtrumKit)).
- **Des rapports pour l'équipe médicale** : graphiques, PDF, texte rédigé par une IA.
- **Facultatif** : le suivi du sommeil et de l'apnée avec myAir (ResMed), voir plus bas.

## Choisir son IA : une clé Claude ou une clé OpenAI

Les fonctions d'IA (photo d'assiette, recherche web, coach, analyses, rapport médical) utilisent **ta propre
clé d'API** : c'est toi qui paies ta consommation, à l'usage. Aucun serveur de Gluciprote n'intervient.

1. Crée une clé chez le fournisseur de ton choix : [console.anthropic.com](https://console.anthropic.com)
   (Claude, clé de la forme `sk-ant-api…`) ou [platform.openai.com](https://platform.openai.com) (OpenAI, clé de
   la forme `sk-…`).
2. Dans l'app : **Configuration › Intelligence artificielle**, choisis le fournisseur, colle la clé et touche
   **Tester la clé** (le test ne consomme rien).
3. Choisis le niveau du modèle : « Précis » ou « Rapide ».

**Un abonnement Claude, ChatGPT ou Codex ne donne pas de clé d'API.** L'API se paie à part, sur le compte
développeur du fournisseur. La clé est rangée dans le **Trousseau de l'iPhone** et n'est jamais écrite dans le
code ni dans les sauvegardes normales.

## Installer : deux façons

### A. Avec un Mac et Xcode (compte Apple gratuit possible)

Il te faut un Mac, une version récente de Xcode (le projet a été compilé avec Xcode 26.6), un iPhone et un
identifiant Apple. Avec un identifiant **gratuit**, l'app expire au bout de **7 jours** : il faut la
réinstaller depuis Xcode chaque semaine. Un compte développeur payant (99 USD par an) porte cette durée à un an.

1. Récupère le code avec ses sous-modules :
   ```
   git clone --recurse-submodules https://github.com/Nkias/gluciprot.git
   cd gluciprot
   ```
2. Applique les modifications de Gluciprote sur Loop (une seule fois) :
   ```
   ./gluciprote/appliquer-patchs.sh
   ```
3. Ouvre `LoopConfigOverride.xcconfig` et renseigne ton **Team ID** après `LOOP_DEVELOPMENT_TEAM =`. Tu le
   trouves dans Xcode, **Settings › Accounts**, sur ton équipe (« Personal Team » pour un compte gratuit).
4. Ouvre `LoopWorkspace.xcworkspace` dans Xcode, choisis le schéma **LoopWorkspace** et ton iPhone, puis lance.
5. Sur l'iPhone : **Réglages › Général › VPN et gestion de l'appareil**, fais confiance à ton profil.

Pour le détail des étapes Xcode, le guide de Loop reste la référence :
[LoopDocs, compiler avec Xcode](https://loopkit.github.io/loopdocs/build/overview/).

### B. Depuis le navigateur, sans Mac (GitHub Actions et TestFlight)

Comme le « Browser Build » de LoopDocs, l'app est compilée par GitHub et arrive dans **ton** TestFlight
personnel. Il faut un **compte Apple Developer payant** (99 USD par an) et un compte GitHub.

1. Fais un **fork** de ce dépôt sur ton compte GitHub.
2. Suis le guide [`fastlane/testflight.md`](fastlane/testflight.md) (ou
   [LoopDocs, Browser Build](https://loopkit.github.io/loopdocs/gh-actions/gh-overview/)) pour créer tes six
   secrets : `TEAMID`, `FASTLANE_ISSUER_ID`, `FASTLANE_KEY_ID`, `FASTLANE_KEY`, `GH_PAT` et `MATCH_PASSWORD`.
3. Dans l'onglet **Actions** de ton fork, lance dans l'ordre : **Validate Secrets**, **Add Identifiers**,
   **Create Certificates**, puis **Build Loop**.
4. Quand la compilation est finie, l'app apparaît dans **TestFlight** sur ton iPhone.

Le workflow applique automatiquement les patchs de Gluciprote (`gluciprote/patches/`) avant de compiler.
**Cette voie a été préparée mais pas encore vérifiée de bout en bout** : si elle échoue chez toi, ouvre un
ticket avec le journal de l'étape en erreur.

## Connecter myAir (facultatif, non officiel)

Gluciprote peut lire tes nuits de traitement de l'apnée du sommeil dans **myAir** (ResMed) pour les croiser
avec ta glycémie. **Cet accès n'est pas officiel** : il imite la connexion de l'application myAir, ResMed peut
le modifier ou le bloquer à tout moment. Son usage relève de tes conditions d'utilisation avec ResMed.
Il est entièrement facultatif : sans lui, tout le reste fonctionne.

Dans **Configuration › Apnée du sommeil (myAir)**, saisis **tes propres identifiants** myAir. Ils restent dans
le Trousseau de ton iPhone. Rien n'est pré-rempli.

La connexion demande aussi trois **réglages techniques** de l'application web myAir (serveur d'autorisation,
identifiant client, clé d'API) que Gluciprote **ne fournit pas** : ils appartiennent à ResMed. Tu les saisis
une fois dans **Réglages techniques**. Des projets communautaires (par exemple l'intégration Home Assistant
pour myAir) documentent où les trouver. Sans eux, myAir reste désactivé et le reste de l'app fonctionne.

## Structure du dépôt

| Dossier | Contenu |
|---|---|
| `GlucoprotKit/` | L'app : repas, aliments, prévision, rapports, IA |
| `LoopV4Kit/` | Algorithmes et sécurités de la boucle, avec leurs tests |
| `gluciprote/` | Patchs pour Loop, scripts, banc d'essai oref0, rapport du fantôme |
| `fastlane/`, `.github/` | Compilation depuis le navigateur |

## Contribuer, sécurité, licence

- Contribuer : voir [`CONTRIBUTING.md`](CONTRIBUTING.md).
- Signaler une faille : voir [`SECURITY.md`](SECURITY.md).
- Licence MIT, crédits de Loop, LoopKit, MedtrumKit, Ciqual et des autres composants : voir
  [`LICENSE`](LICENSE) et [`NOTICE.md`](NOTICE.md).

Gluciprote est maintenu par André YANG et Caroline YANG.
