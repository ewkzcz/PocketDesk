# PocketDesk

[简体中文](README.zh.md) · [English](README.md) · [العربية](README.ar.md) · [Русский](README.ru.md) · [Español](README.es.md) · [日本語](README.ja.md)

**En bref :** utilisez depuis un téléphone Android les outils de programmation IA qui tournent sur votre Mac, avec une interface de chat.

**Connexion :** réseau local ou accès à distance avec Tailscale.

**Fonctionnalités :**

1. Utilisez Claude Code, Codex, Pi et DSH depuis votre téléphone.
2. Changez de fournisseur, de modèle et de skill avec les profils CC Switch déjà configurés sur l’ordinateur.
3. Parcourez les fichiers et dossiers de l’ordinateur, lisez des documents et effectuez des modifications simples.
4. Transférez des fichiers entre appareils et envoyez une capture de l’écran de l’ordinateur en un geste.
5. Consultez Markdown, Mermaid, PPT, DOCX, formules et tableaux larges dans l’application.
6. Utilisez des assistants prédéfinis, des favoris, le presse-papiers et une bibliothèque de prompts.
7. Choisissez un thème et un avatar distinct pour vous-même et chaque IA.

L’accès à distance utilise Tailscale. Si Clash Verge fonctionne en mode TUN, désactivez **Use Tailscale DNS settings** dans les réglages de Tailscale afin que le trafic DNS reste dans le proxy.

<img src="assets/fr/phone-sessions.webp" width="240" alt="Liste des discussions"> <img src="assets/fr/phone-chat.webp" width="240" alt="Discussion, modifications et approbations"> <img src="assets/fr/phone-preset.webp" width="240" alt="Assistant prédéfini">

## 1. Fonctionnement

### 1.1 Ordinateur et téléphone

Les outils de programmation IA tournent sur l’ordinateur et y lisent ou modifient les fichiers. Le téléphone envoie les messages, affiche les résultats et traite les demandes d’approbation.

- **Service de bureau :** reste actif en arrière-plan. Il lance Claude Code, Codex, Pi ou DSH à la demande, transmet en direct réponses, appels d’outils et modifications, et donne accès aux fichiers et transferts.
- **Application mobile :** communique avec le service de bureau par une connexion chiffrée. L’appairage mémorise l’empreinte du certificat de l’ordinateur et la vérifie ensuite.

### 1.2 Accès à distance

Sur le même Wi-Fi, les appareils se connectent au réseau local. Sur des réseaux différents, Tailscale les relie au sein d’un réseau privé virtuel.

Tailscale attribue aux appareils une adresse stable `100.x.x.x` et chiffre le trafic avec WireGuard. La connexion est directe si possible, sinon le relais ne transmet que des données chiffrées. PocketDesk n’a besoin ni d’adresse IP publique, ni de redirection de port, ni de serveur hébergé.

Installez Tailscale sur les deux appareils, connectez-les au même compte et laissez-le activé.

| Appareil | Téléchargement |
| --- | --- |
| Téléphone Android | [Tailscale pour Android](https://github.com/tailscale/tailscale-android) ou recherchez Tailscale sur Google Play |
| Mac | [Tailscale pour Mac](https://tailscale.com/download/mac) |

L’état de la connexion se trouve dans **Moi → Connexion à distance**.

## 2. Captures d’écran

Les captures utilisent des données de démonstration. Les fournisseurs, adresses IP et noms d’ordinateurs sont anonymisés ou remplacés. Elles utilisent le thème sombre Claude.

### 2.1 Discussions et sessions

Le menu « + » permet de créer une session avec un outil installé, une session sans approbation, un terminal ou un assistant prédéfini. Il permet aussi de reprendre une session de l’ordinateur, de capturer son écran ou d’appairer un téléphone.

<img src="assets/fr/phone-sessions.webp" width="240" alt="Liste des discussions"> <img src="assets/fr/phone-new-menu.webp" width="240" alt="Menu de création"> <img src="assets/fr/phone-chat.webp" width="240" alt="Discussion, modifications et approbations">

Le panneau de saisie comprend les photos, l’appareil photo, les fichiers, les prompts, le choix du modèle et du fournisseur, ainsi que les Skills. Saisissez une barre oblique pour afficher les commandes disponibles.

<img src="assets/fr/phone-chat-panel.webp" width="240" alt="Panneau de saisie"> <img src="assets/fr/phone-chat-slash.webp" width="240" alt="Commandes slash"> <img src="assets/fr/phone-diff.webp" width="240" alt="Différence ligne par ligne">

Chaque session peut avoir son nom, ses notifications, son modèle, son fournisseur, ses skills et son dossier de travail.

<img src="assets/fr/phone-settings.webp" width="240" alt="Réglages de session"> <img src="assets/fr/phone-provider.webp" width="240" alt="Choix du fournisseur"> <img src="assets/fr/phone-skills.webp" width="240" alt="Skills">

### 2.2 Contacts et assistants prédéfinis

Les contacts regroupent les outils IA installés et les assistants prédéfinis. Choisissez un Agent, renseignez ses paramètres et commencez à discuter. Les prompts prédéfinis peuvent être modifiés ou restaurés.

<img src="assets/fr/phone-contacts.webp" width="240" alt="Contacts"> <img src="assets/fr/phone-preset.webp" width="240" alt="Paramètres et prompt de l’assistant"> <img src="assets/fr/phone-preset-chat.webp" width="240" alt="Discussion avec un assistant">

### 2.3 Découvrir

Les fichiers, transferts, presse-papiers, favoris, prompts et captures de l’ordinateur sont regroupés dans **Découvrir**.

<img src="assets/fr/phone-discover.webp" width="240" alt="Découvrir"> <img src="assets/fr/phone-files.webp" width="240" alt="Fichiers de l’espace de travail"> <img src="assets/fr/phone-file-menu.webp" width="240" alt="Actions sur un fichier">

<img src="assets/fr/phone-transfer.webp" width="240" alt="Transferts"> <img src="assets/fr/phone-clip.webp" width="240" alt="Presse-papiers"> <img src="assets/fr/phone-fav.webp" width="240" alt="Favoris">

<img src="assets/fr/phone-prompt.webp" width="240" alt="Bibliothèque de prompts">

### 2.4 Documents

<img src="assets/fr/phone-docx.webp" width="240" alt="Aperçu Word"> <img src="assets/fr/phone-xlsx.webp" width="240" alt="Aperçu Excel">

<img src="assets/fr/phone-md.webp" width="240" alt="Lecteur Markdown"> <img src="assets/fr/phone-md-outline.webp" width="240" alt="Plan Markdown">

### 2.5 Connexions et réglages

<img src="assets/fr/phone-me.webp" width="240" alt="Moi"> <img src="assets/fr/phone-computers.webp" width="240" alt="Ordinateurs appairés"> <img src="assets/fr/phone-remote.webp" width="240" alt="Connexion à distance">

<img src="assets/fr/phone-security.webp" width="240" alt="Sécurité"> <img src="assets/fr/phone-transfer-settings.webp" width="240" alt="Réglages des transferts"> <img src="assets/fr/phone-terminal.webp" width="240" alt="Terminal">

<img src="assets/fr/phone-mermaid.webp" width="240" alt="Diagramme Mermaid dans une discussion">

### 2.6 Apparence et thèmes

Choisissez l’un des huit styles dans **Moi → Apparence**.

<img src="assets/fr/phone-appearance.webp" width="240" alt="Styles d’apparence">

### 2.7 Application de bureau

<img src="assets/fr/desktop-chat.webp" width="800" alt="Discussion sur ordinateur">

<img src="assets/fr/desktop-mermaid.webp" width="800" alt="Diagramme Mermaid sur ordinateur">

<img src="assets/fr/desktop-new-menu.webp" width="800" alt="Menu de nouvelle discussion">

L’application de bureau propose aussi les contacts, assistants prédéfinis et une boîte à outils avec presse-papiers, favoris, prompts et fichiers de l’espace de travail.

<img src="assets/fr/desktop-preset.webp" width="800" alt="Assistant prédéfini sur ordinateur">

<img src="assets/fr/desktop-clip.webp" width="800" alt="Presse-papiers sur ordinateur">

<img src="assets/fr/desktop-fav.webp" width="800" alt="Favoris sur ordinateur">

<img src="assets/fr/desktop-prompt.webp" width="800" alt="Prompts sur ordinateur">

<img src="assets/fr/desktop-workspace.webp" width="800" alt="Fichiers de l’espace de travail sur ordinateur">

Utilisez le menu contextuel des fichiers et dossiers. Le terminal s’exécute directement sur l’ordinateur.

<img src="assets/fr/desktop-file-menu.webp" width="800" alt="Menu contextuel d’un fichier">

<img src="assets/fr/desktop-terminal.webp" width="800" alt="Terminal sur ordinateur">

### 2.8 Réglages de bureau

<img src="assets/fr/desktop-settings-overview.webp" width="800" alt="Vue d’ensemble des réglages">

<img src="assets/fr/desktop-settings-permissions.webp" width="800" alt="Autorisations">

<img src="assets/fr/desktop-settings-pair.webp" width="800" alt="Appairage">

<img src="assets/fr/desktop-settings-transfer.webp" width="800" alt="Transferts">

<img src="assets/fr/desktop-settings-security.webp" width="800" alt="Sécurité">

<img src="assets/fr/desktop-settings-appearance.webp" width="800" alt="Apparence et thèmes">

## 3. Fonctionnalités

### 3.1 Plusieurs outils de programmation IA

| Outil | Fonctionnalités |
| --- | --- |
| Claude Code | Discussion, approbation de chaque action, choix du modèle et du fournisseur, skills, reprise des sessions de l’ordinateur |
| Codex | Mêmes fonctions de session que Claude Code |
| Pi | Discussion, approbation des commandes depuis le téléphone, choix du modèle |
| DSH (DeepSeek Harness) | Discussion et choix du modèle |

Vous pouvez créer une session sans approbation. Claude Code ignore les confirmations. Codex fonctionne sans approbation ni sandbox.

### 3.2 Suivre l’exécution depuis le téléphone

- **Cartes d’approbation :** autorisez ou refusez une modification de fichier ou une commande, ou choisissez **Toujours autoriser dans cette session**.
- **Modifications du tour :** consultez les fichiers modifiés et le nombre de lignes ajoutées ou supprimées. Ouvrez un fichier pour comparer les lignes. Les commandes, scripts, fichiers hors espace de travail et modifications Word, PowerPoint ou Excel sont inclus.
- **Notifications :** soyez averti lorsqu’une approbation est requise ou qu’une tâche est terminée. La notification ouvre la session concernée. Si le téléphone est hors ligne, ntfy ou Bark peut envoyer une alerte sans code ni prompt.

### 3.3 Modèles et fournisseurs par session

- Choisissez un modèle pour chaque session ou saisissez-en un manuellement.
- Si l’ordinateur utilise [CC Switch](https://github.com/farion1231/cc-switch), les sessions Claude Code et Codex peuvent choisir un fournisseur, comme DeepSeek ou une passerelle. PocketDesk lit le profil CC Switch et l’applique uniquement à la session, sans modifier les réglages globaux de l’ordinateur.
- Consultez, activez ou désactivez les skills installés de Claude Code et Codex. Les skills sélectionnés s’appliquent au prochain message.
- Reprenez depuis le téléphone les sessions Claude Code et Codex de l’ordinateur. Les nouveaux messages de l’ordinateur se synchronisent à l’ouverture de la session.

### 3.4 Parcourir les fichiers de l’ordinateur

- **Espace de travail :** ajoutez des dossiers pour parcourir, rechercher, téléverser, créer et modifier des fichiers depuis le téléphone.
- **Cet ordinateur :** recherchez des fichiers sur les disques de l’ordinateur.
- **Téléphone :** ajoutez un dossier du téléphone comme espace de travail, également gérable depuis le bureau.

### 3.5 Lire des documents sur le téléphone

| Format | Affichage |
| --- | --- |
| Markdown | Lecture mise en forme, Mermaid, tableaux larges défilants horizontalement et formules |
| PowerPoint | Conserve la mise en page, les polices et les couleurs du document |
| Word et Excel | Affichage intégré avec titres, tableaux, images et feuilles |
| PDF et images | Affichage intégré |
| TXT | Lecteur de livres avec chapitres, pagination, sérif et trois couleurs de page |

Les blocs de code et diagrammes Mermaid des discussions peuvent être rendus, agrandis, zoomés et enregistrés en images.

Épinglez un fichier depuis son lecteur ou un dossier depuis la liste. Les éléments épinglés apparaissent dans **Gestion des fichiers** sur la page des discussions. Ouvrez un fichier ou entrez dans un dossier. Groupez les discussions par projet ou date, triez par dernière mise à jour et consultez le nom du projet et l’aperçu du message.

Un document s’ouvre seul. Choisissez **Interroger ce document** pour ouvrir sa page de discussion IA distincte, puis revenez au document. Chaque document possède son propre historique. Créez, renommez, sélectionnez ou supprimez une discussion et définissez une limite de 1 à 50 tours.

Configurez Document AI dans **Moi → Document AI** sur le téléphone, **Réglages → Document AI** sur l’ordinateur ou le menu de discussion du document. Saisissez un modèle ou choisissez un profil CC Switch et confirmez son application. Les API Chat Completions, Responses et Anthropic Messages sont prises en charge. Avec **Connecter le modèle depuis le téléphone**, le téléphone envoie directement le texte extrait et la question à une API HTTPS. La clé reste sur le téléphone et l’historique se synchronise avec l’ordinateur. Les réponses s’affichent au fil de leur arrivée et le raisonnement renvoyé peut être développé séparément. Les images et documents numérisés doivent contenir du texte extractible.

### 3.6 Se connecter à l’ordinateur

- **Réseau local :** appairez par QR code lorsque les deux appareils utilisent le même Wi-Fi.
- **Tailscale :** installez-le sur les deux appareils et connectez-les au même compte. PocketDesk essaie d’abord le réseau local, puis Tailscale.
- **Adresse manuelle :** saisissez l’adresse de connexion de l’ordinateur.

L’appairage vérifie l’empreinte du certificat de l’ordinateur. L’application la contrôle à chaque connexion. L’authentification par empreinte digitale ou visage peut être activée.

### 3.7 Transférer des fichiers

Échangez du texte, des images et des fichiers entre téléphone et ordinateur. Les gros transferts utilisent des blocs parallèles et reprennent après une coupure réseau ou un redémarrage de l’application. Les fichiers reçus sont rangés par date.

Dans le menu de l’Assistant de transfert, choisissez **Effacer l’historique** pour effacer les discussions de tous les appareils appairés. Les fichiers déjà envoyés ou reçus sont conservés.

### 3.8 Onglets principaux

| Onglet | Fonctionnalités |
| --- | --- |
| Messages | Liste des discussions et menu « + » pour créer une session |
| Contacts | Outils IA (Claude Code, Codex, Pi et DSH) et assistants prédéfinis |
| Découvrir | Fichiers, transferts, presse-papiers, favoris, prompts et captures de l’ordinateur |
| Moi | Connexion à l’ordinateur, espaces de travail, sécurité, apparence et journaux |

### 3.9 Contacts et assistants prédéfinis

Les assistants prédéfinis fournissent un prompt système utilisable avec tout Agent. Les assistants intégrés couvrent la traduction, l’OCR, la révision, le résumé, la revue de code et l’amélioration de prompts. Vous pouvez en créer.

- **Choisir un Agent :** sélectionnez un Agent installé sur l’ordinateur avant de commencer.
- **Paramètres :** les valeurs sont insérées dans le prompt et envoyées avant votre message à chaque tour.
- **OCR :** envoyez une image ou un scan. L’Agent le lit et renvoie le texte reconnu.

### 3.10 Favoris, presse-papiers et prompts

Ces éléments sont stockés sur l’ordinateur et partagés entre téléphone et bureau. Les changements se synchronisent.

- **Favoris :** enregistrez un message ou ajoutez un élément. Recherchez, épinglez et renommez les éléments.
- **Presse-papiers :** échangez texte, images et fichiers. Chaque élément peut atteindre 25 Mo. Les 200 derniers sont conservés, ainsi que les éléments épinglés. Sur le bureau, collez une image ou déposez un fichier.
- **Prompts :** enregistrez et classez les prompts, puis insérez-en un dans la zone de saisie depuis le menu « + ».

### 3.11 Thèmes, avatars et langues

Choisissez WeChat, Codex, QQ, Claude, Glacier Glass, Aurora, Neo-Brutalism ou Paper. Chaque style existe en mode clair et sombre. Définissez un avatar pour vous-même et pour chaque IA.

Les applications mobile et de bureau prennent en charge le chinois simplifié, l’anglais, l’arabe, le français, le russe, l’espagnol et le japonais dans **Apparence**.

## 4. Installation et utilisation

### 4.1 Plateformes prises en charge

| Appareil | Plateforme |
| --- | --- |
| Téléphone | Android 8.0 ou version ultérieure |
| Ordinateur | macOS Intel et Apple silicon. Windows n’est pas encore adapté. |

Installez au moins un outil IA compatible sur l’ordinateur. PocketDesk détecte Claude Code, Codex, Pi et DSH.

### 4.2 Compiler depuis les sources

Installez Go et Flutter, puis lancez :

```bash
# Application macOS. Sortie : server/dist/. Ajoutez --install pour l’installer dans Applications.
scripts/package-mac.sh

# APK Android séparés par architecture CPU. Sortie : app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 4.3 Appairage et démarrage

1. Ouvrez PocketDesk sur l’ordinateur et choisissez **Appairer un téléphone** pour afficher un QR code.
2. Scannez-le avec l’application mobile, puis choisissez **Autoriser** sur l’ordinateur.

Pour l’accès à distance, installez Tailscale sur le Mac et le téléphone, puis connectez-les au même compte.

## 5. Remarques

Si Clash Verge utilise le mode TUN, désactivez **Use Tailscale DNS settings** dans Tailscale sur l’ordinateur.

Sinon, les requêtes DNS et une partie du trafic peuvent contourner Clash et sortir du proxy résidentiel, révélant votre emplacement réseau réel.

| Appareil | Action |
| --- | --- |
| Mac | Cliquez sur l’icône Tailscale dans la barre de menus et désactivez **Use Tailscale DNS settings**. |
| Android | Si le téléphone utilise aussi un proxy, désactivez **Use Tailscale DNS** dans les réglages Tailscale. |

## 6. Communauté

[LINUX DO](https://linux.do/) est une communauté de discussion sur le développement, les projets open source et les outils IA. Merci aux membres pour leurs échanges et retours sur les outils open source et les workflows Agent.

## 7. Licence

MIT. Voir [LICENSE](LICENSE).
