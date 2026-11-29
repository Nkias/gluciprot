# Politique de sécurité

Gluciprote manipule des données de santé et peut piloter une pompe à insuline. Une faille peut donc avoir
des conséquences réelles. Merci de la signaler avec discrétion.

## Signaler une faille

Utilise le signalement privé de GitHub : onglet **Security**, puis **Report a vulnerability**. N'ouvre pas de
ticket public pour une faille. Décris ce que tu as observé, comment le reproduire et la version concernée.
Nous répondons dès que possible. Ce projet est maintenu par deux personnes à titre personnel : le délai peut
être de quelques jours.

## Ce que nous voulons savoir en priorité

- une dose d'insuline qui peut partir sans validation alors qu'elle devrait en demander une ;
- une clé d'API ou un mot de passe qui sortirait de l'iPhone ou serait écrit en clair ;
- une donnée de santé envoyée à un service sans que la personne l'ait demandé.

## Où sont les secrets

- Les clés d'API (Claude ou OpenAI), les identifiants LibreLinkUp et myAir sont saisis dans l'app et rangés
  dans le **Trousseau iOS**. Aucun secret n'est écrit dans le code ni dans ce dépôt.
- Les clés ne sont pas incluses dans les sauvegardes normales de l'app.
- **Attention** : l'export complet (Configuration › sauvegarde) contient un fichier `trousseau.json` avec les
  identifiants **en clair**. Garde ce fichier sur un support que tu maîtrises et ne le partage jamais.
- Les demandes envoyées à OpenAI le sont avec `store: false` : elles ne sont pas gardées dans l'historique de ton
  compte d'API. OpenAI et Anthropic peuvent toutefois conserver brièvement les demandes selon leurs propres
  conditions : lis-les avant d'envoyer des données de santé.

## Si tu as publié une clé par erreur

Révoque-la tout de suite chez le fournisseur (console.anthropic.com ou platform.openai.com), puis crées-en
une nouvelle. Supprimer le message ne suffit pas.
