# Crédits et licences des composants

Gluciprote est publié sous licence MIT (voir `LICENSE`). Il repose sur le travail d'autres projets, dont
voici les crédits.

## Loop et l'écosystème LoopKit

- **Loop**, **LoopKit**, **CGMBLEKit**, **NightscoutRemoteCGM**, **RileyLinkKit** et les autres sous-modules
  du dépôt `LoopKit` : © Nathan Racklyeft, © les contributeurs de LoopKit, licence MIT. Loop précise dans son
  fichier `LICENSE.md` des exceptions pour certains frameworks intégrés et pour ses éléments graphiques :
  elles s'appliquent telles quelles.
- Les dossiers `gluciprote/patches/` contiennent des modifications de Loop, de LoopKit et de
  NightscoutRemoteCGM. Ces modifications restent dérivées de ces projets et gardent leur licence d'origine
  pour la partie reprise.
- **MedtrumKit** (pompe Medtrum) : © J. Bunt (`jbr7rr`), licence MIT.
- **LibreTransmitter** (capteurs FreeStyle Libre) : © Mark Wilson, licence MIT.
- **OmnipodKit**, **EversenseKit** et **MinimedKit** : projets de leurs auteurs, référencés par leur adresse et
  non copiés dans ce dépôt. Leur licence est celle indiquée par leurs dépôts d'origine.

## Données et algorithmes

- **Table Ciqual** (`GlucoprotKit/Sources/GlucoprotKit/ciqual-frais.json`) : *Anses, Table de composition
  nutritionnelle des aliments Ciqual 2025*, https://ciqual.anses.fr, doi:10.57745/RDMHWY, publiée sous
  Licence Ouverte Etalab 2.0. Les données ont été sélectionnées (aliments frais), certains noms raccourcis et
  certaines calories recalculées à partir des nutriments.
- **Open Food Facts** : les fiches de produits sont interrogées en ligne au moment de la recherche. Elles sont
  publiées par leurs contributeurs sous licence ODbL (https://world.openfoodfacts.org).
- **oref0 / Trio** : le banc d'essai de `gluciprote/oref-harness/` et les cas de référence de `LoopV4Kit` sont
  produits avec le code d'origine d'oref0 (https://github.com/openaps/oref0, licence MIT).

## Services tiers

Gluciprote peut se connecter, avec les identifiants de l'utilisateur, à des services qui ont leurs propres
conditions d'utilisation : Anthropic (Claude), OpenAI, Abbott (LibreLinkUp) et ResMed (myAir, accès non
officiel). Gluciprote n'est ni affilié à ces sociétés ni approuvé par elles. Il n'est pas non plus affilié à
Apple, à Medtrum, à Loop ni à l'association LoopKit. Les marques citées appartiennent à leurs propriétaires.
