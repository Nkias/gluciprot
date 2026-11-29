# Banc d'essai de l'algorithme de Trio (oref0)

Sert à produire les cas de référence de `LoopV4Kit/Tests/LoopV4KitTests/Fixtures/` en faisant tourner le code
d'origine d'oref0 (https://github.com/openaps/oref0, licence MIT, commit dans `OREF0_COMMIT`).

- `gen.js` : 800 situations tirées au hasard (graine fixe) passées dans `determine-basal.js` → `oref-reference.json`.
  Demande une copie de `determine-basal.js` (`db.js`, avec la ligne `rT.__dbg = {…}` facultative), de
  `basal-set-temp.js` (`bst.js`) et de `round-basal.js` (`rb.js`) à côté du script.
- `e2e.js` : 400 historiques bruts (glycémies, bolus, basales temporaires, glucides) passés dans toute la chaîne
  d'origine (`lib/iob`, `lib/glucose-get-last`, `lib/determine-basal/cob`, `determine-basal`) → `oref-e2e.json`.
  Demande le dépôt oref0 dans `../oref0-source` et les remplaçants de `shims/` copiés dans
  `../oref0-source/node_modules/` (lodash, moment, moment-timezone : quelques fonctions seulement).

Écarts voulus avec oref0, documentés dans `OrefInputs.swift` : heure des calculs de glucides fixée à maintenant ;
historiques générés hors minuit local (oref0 y perd des morceaux de basale).
