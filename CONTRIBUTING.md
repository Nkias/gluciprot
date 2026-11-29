# Contribuer à Gluciprote

Merci de t'intéresser au projet. Gluciprote est maintenu par deux personnes, à titre personnel. Les
contributions sont les bienvenues : corrections, nouveaux aliments, traductions, compatibilité de matériel,
tests et documentation.

> **Ce logiciel peut piloter une pompe à insuline.** Une erreur peut blesser quelqu'un. Les changements qui
> touchent aux doses ou au pilotage de la pompe sont relus plus longuement et peuvent être refusés, même s'ils
> sont corrects, tant qu'ils ne sont pas testés de façon convaincante.

## Avant de commencer

- Pour une question ou une idée : ouvre une [Discussion](https://github.com/Nkias/gluciprot/discussions).
- Pour un bug, un aliment, une demande de fonction ou un matériel : utilise les
  [modèles de tickets](https://github.com/Nkias/gluciprot/issues/new/choose).
- Pour une faille : **n'ouvre pas de ticket**, suis [`SECURITY.md`](SECURITY.md).
- Pour un gros changement, propose-le d'abord dans un ticket : cela t'évite un travail qui serait refusé.

## Règles qui ne se négocient pas

1. **Aucun secret ni donnée personnelle** dans le code, les tests, les exemples ou les captures : pas de clé
   d'API, de mot de passe, d'identifiant d'équipe Apple, d'UDID, d'adresse e-mail, ni de glycémies, doses ou repas
   réels. Les clés restent dans le Trousseau iOS.
2. **Aucune dose d'insuline sans validation** de la personne, sauf ce que le verrou `AutomaticBolus.allowed`
   autorise explicitement. Ne contourne jamais ce verrou.
3. **Textes et commentaires en français**, avec tous les accents.
4. Pas de bibliothèque ni de service externe ajoutés sans en avoir parlé.

## Compiler et tester

Voir le [README](README.md) pour l'installation. Pour travailler sur le code :

```
git clone --recurse-submodules https://github.com/Nkias/gluciprot.git
cd gluciprot
./gluciprote/appliquer-patchs.sh

# Tests de la logique de boucle
(cd LoopV4Kit && swift test)

# Compilation de l'app
(cd GlucoprotKit && xcodebuild -scheme GlucoprotKit -destination 'generic/platform=iOS Simulator' build)

# Tests Python
(cd gluciprote/v4 && python3 -m pytest -q)
```

## Modifier Loop, LoopKit ou NightscoutRemoteCGM

Ces trois projets ne sont pas copiés ici : leurs modifications sont des **patchs** dans `gluciprote/patches/`.
Après avoir appliqué les patchs, modifie le sous-module, puis régénère les patchs :

```
./gluciprote/regenerer-patchs.sh
```

Commite les patchs régénérés avec ta pull request.

## Style des commits

`type: description courte en français`, avec `feat`, `fix`, `chore` ou `docs`. Exemple :
`fix: la dose d'un repas n'est plus envoyée sans validation`.

## Pull requests

- Une pull request fait une chose. Décris le pourquoi.
- La CI doit être verte. Des revues automatiques (Claude et Codex) commentent les pull requests des mainteneurs :
  elles aident, elles ne remplacent pas la relecture humaine.
- Réponds aux remarques avec patience : les mainteneurs ont un temps limité.

En contribuant, tu acceptes que ton travail soit publié sous la licence MIT du projet (voir [`LICENSE`](LICENSE)).
Merci de respecter le [code de conduite](CODE_OF_CONDUCT.md).
