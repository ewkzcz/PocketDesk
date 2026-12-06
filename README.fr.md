# PocketDesk

[简体中文](README.zh.md) · [English](README.md) · [العربية](README.ar.md) · [Русский](README.ru.md) · [Español](README.es.md) · [日本語](README.ja.md)

**Pilotez les outils de programmation IA de votre Mac depuis votre téléphone Android, aussi simplement qu’un message.**

PocketDesk amène Claude Code, Codex, Pi, DSH et Antigravity sur votre téléphone. Le travail s’exécute sur l’ordinateur ; vous lisez la sortie en direct, validez les actions, consultez les modifications et recevez les notifications où que vous soyez.

Il ne se contente pas d’agréger les fenêtres de chat de plusieurs agents : il amène aussi les fichiers, l’écran, le presse-papiers et les documents de l’ordinateur dans le téléphone.

<img src="assets/fr/phone-chat.webp" width="260" alt="Chat PocketDesk sur téléphone">

## 1. Points forts

1. **Plusieurs agents locaux, présentés comme des contacts** — Claude Code, Codex, Pi, DSH et Antigravity ont chacun un avatar, une discussion, l’épinglage, le mode muet et des assistants prédéfinis. Ce n’est pas juste plusieurs fenêtres de chat dans une liste.
2. **Gérez tous les fichiers de l’ordinateur depuis le téléphone** — parcourez les espaces de travail et tout le disque, recherchez, envoyez, modifiez, déplacez, supprimez vers la corbeille, ouvrez ou révélez un fichier sur l’ordinateur. Pas seulement envoyer des pièces jointes.
3. **Contrôlez l’ordinateur à distance** — affichez et pilotez l’écran en direct avec pavé tactile, clavier et raccourcis ; changez de fenêtre, recherchez et lancez des applications, envoyez des captures au téléphone.
4. **Une boîte à outils complète entre appareils** — favoris, presse-papiers (texte, images, fichiers ; 25 Mo chacun, 200 éléments, épinglables), bibliothèque de prompts, transferts de fichiers et captures en un geste, partagés entre téléphone et bureau.
5. **Les documents ne se consultent pas seulement : interrogez-les** — Word, Excel, PowerPoint, PDF, images et scans s’ouvrent dans l’app, et chaque document a son propre chat IA ; les scans passent par l’OCR.
6. **Le workflow complet de l’agent** — validations action par action, diffs ligne par ligne, file d’attente modifiable, interruption et reprise, notifications de fin, et reprise des sessions commencées sur l’ordinateur.
7. **Modèle, fournisseur et skills par session** — lisez les profils CC Switch déjà sur l’ordinateur, sans reconnexion ni saisie de clé ; chaque session a sa propre configuration.
8. **Une allure d’application du quotidien, pas d’outil pour développeurs** — huit thèmes (WeChat, QQ, Codex, Claude, Cursor, IntelliJ IDEA, iOS, GitHub), clair et sombre, un avatar par IA, sept langues.
9. **Des assistants prédéfinis comme des contacts prêts à l’emploi** — des rôles intégrés pour la traduction, l’OCR, la réécriture, le résumé, la revue de code et l’amélioration de prompts, assignables à n’importe quel agent, ou créés par vous.
10. **Bureau et téléphone au même niveau** — pas une télécommande mobile plus une page web sur le bureau ; les deux gèrent sessions, fichiers, documents, favoris, presse-papiers et réglages IA.

## 2. Ce qui nous distingue

| Application mobile d’agrégation multi-agent courante | PocketDesk |
| --- | --- |
| Plusieurs fenêtres de chat d’agents dans une liste | Les agents deviennent des contacts, avec avatar, épinglage, mode muet et assistants prédéfinis |
| Surtout des messages et des réponses, validations et diffs superficiels | Validations, diffs ligne par ligne, file d’attente modifiable, interruption et reprise, notifications, reprise de session du bureau |
| Les fichiers passent en pièces jointes ; les dossiers de l’ordinateur sont invisibles | Parcours, recherche, envoi, modification, déplacement, suppression et corbeille sur tout l’ordinateur |
| L’ordinateur ne fait que lancer des agents | Écran en direct et pavé tactile, raccourcis clavier, changement de fenêtre, recherche d’applications, captures, terminal |
| Après une modification web, il faut ouvrir un navigateur et chercher | L’application ouvre seule la page modifiée et conserve session et cache, avec plein écran et bascule source |
| Les documents sont des pièces jointes ; poser une question demande un copier-coller | Chat IA par document, OCR des scans, Office/PDF/images affichés sur place |
| Favoris, presse-papiers et prompts généralement absents | Les trois, partagés entre téléphone et bureau ; presse-papiers 25 Mo, 200 éléments, épinglable |
| Interface d’outil pour développeurs | Huit thèmes (WeChat, QQ, Claude, etc.), avatars d’IA, sept langues |
| Changer de fournisseur exige une reconnexion ou une clé API | Lit CC Switch sur l’ordinateur et change modèle, fournisseur et skills par session |
| Dépend d’un relais cloud ou d’une adresse publique | Local d’abord, QR sur le LAN, Tailscale à distance, sans IP publique ni redirection de port |

## 3. Fonctionnalités

### 3.1 Plusieurs agents

- Prend en charge Claude Code, Codex, Pi, DSH et Antigravity, avec détection automatique des outils installés.
- Sessions normales et sessions sans validation sont disponibles ; laissez un agent enchaîner lorsque vous êtes prêt à lui faire confiance.
- Reprenez une session commencée sur l’ordinateur. Les nouveaux messages de l’ordinateur sont complétés à l’ouverture sur le téléphone.

### 3.2 Un parcours complet

- **Validations :** les modifications de fichiers et les commandes arrivent sous forme de cartes sur le téléphone. Autorisez, refusez ou autorisez toujours pour la session.
- **Modifications :** chaque tour liste les fichiers modifiés avec le nombre de lignes ajoutées et supprimées. Ouvrez-en un pour un diff ligne par ligne. Les fichiers produits par des scripts, hors de l’espace de travail, et les changements de texte dans les documents Office sont inclus.
- **Notifications :** recevez une alerte lorsqu’une validation est nécessaire ou qu’une tâche se termine. Si le téléphone est hors ligne, ntfy ou Bark peuvent les livrer sans code ni prompt.
- **File d’attente :** continuez à envoyer pendant qu’un tour s’exécute ; modifiez, annulez ou forcez un message en attente.
- **Interruption et nouvelle tentative :** arrêtez la tâche en cours à tout moment ou relancez-la après un échec.

### 3.3 Modèle et fournisseur par session

- Choisissez un modèle pour chaque session ou saisissez un nom de modèle manuellement.
- Lorsque CC Switch est utilisé sur l’ordinateur, les sessions Claude Code et Codex peuvent changer de fournisseur indépendamment, par exemple vers DeepSeek ou une passerelle. Le changement ne concerne que cette session.
- Affichez, activez ou désactivez les skills installés ; les skills sélectionnés s’appliquent au message suivant.

### 3.4 Fichiers et transferts

- **Espaces de travail :** ajoutez des dossiers de l’ordinateur et parcourez, recherchez, créez, envoyez, modifiez, déplacez et supprimez vers la corbeille depuis le téléphone.
- **Cet ordinateur :** parcourez et recherchez tout le disque, et ouvrez ou révélez des fichiers sur l’ordinateur.
- **Espace de travail du téléphone :** transformez un dossier du téléphone en espace de travail gérable aussi depuis le bureau.
- **Transferts :** envoyez du texte, des images et tout fichier dans les deux sens. Les gros fichiers utilisent des segments parallèles et reprennent après une coupure réseau ou un redémarrage. Les fichiers reçus sont classés par date.
- **Captures :** capturez l’écran de l’ordinateur et envoyez-le au téléphone en un geste.

### 3.5 Contrôle à distance de l’ordinateur

- **Écran et pavé tactile :** affichez l’écran en direct, déplacement à un doigt, tap pour clic gauche, deux doigts pour clic droit et défilement.
- **Clavier et raccourcis :** saisie de texte, combinaisons de touches, copier-coller.
- **Fenêtres et applications :** changez de fenêtre, d’écran, recherchez et ouvrez les applications installées.
- **Affichage :** paysage ou portrait, zoom, actualisation.
- **Terminal :** une fois la fonction activée, utilisez le terminal de l’ordinateur depuis le téléphone.

### 3.6 Documents et IA documentaire

| Format | Capacités |
| --- | --- |
| Markdown | Lecture mise en forme, diagrammes Mermaid, formules, tableaux larges à défilement horizontal, plan |
| Word / Excel / PowerPoint | Affichage dans l’application, avec titres, tableaux, images, feuilles et mise en page d’origine |
| PDF / images | Affichage dans l’application ; l’OCR extrait le texte des PDF scannés et des images |
| TXT | Liseuse : chapitres, pagination, mise en page avec empattements, trois couleurs de fond |

- Les blocs de code et les diagrammes Mermaid peuvent être agrandis, affichés en plein écran et enregistrés en image.
- Chaque document possède son propre historique de chat. Créez, renommez, changez ou supprimez des chats, et limitez le contexte de 1 à 50 tours.
- L’IA documentaire prend en charge Chat Completions, Responses et Anthropic Messages. Saisissez un modèle ou choisissez un profil CC Switch.
- Avec **Connexion directe au modèle depuis le téléphone**, le téléphone envoie le texte extrait et les questions directement à un point de terminaison HTTPS. La clé reste sur le téléphone et l’historique se synchronise avec l’ordinateur.

### 3.7 Aperçu automatique du frontend

- Après qu’un agent a modifié du HTML ou un projet frontend, le serveur identifie le point d’entrée et démarre un aperçu.
- Téléphone et bureau l’ouvrent dans l’application, jamais dans un navigateur externe.
- Les aperçus utilisent une adresse stable : session, localStorage et état de la page survivent au changement d’onglet.
- Plein écran, sortie du plein écran et bascule rendu/source sont intégrés. Les ressources ne sont récupérées qu’à l’actualisation explicite.

### 3.8 Assistants prédéfinis et outils de productivité

- Des assistants intégrés couvrent la traduction, l’OCR, la réécriture, le résumé, la revue de code et l’amélioration de prompts. Vous pouvez créer les vôtres.
- Choisissez un agent installé sur l’ordinateur ; les paramètres sont insérés dans son prompt système.
- **Favoris**, **presse-papiers** et **bibliothèque de prompts** vivent sur l’ordinateur et sont partagés entre téléphone et bureau. Le presse-papiers accepte texte, images et fichiers, jusqu’à 25 Mo par élément.
- Épinglez des fichiers ou dossiers de l’espace de travail pour les afficher dans le groupe **Gestion de fichiers** de la page de chat.

### 3.9 Apparence, avatars et langues

- Huit styles d’interface : WeChat, Codex, QQ, Claude, Cursor, IntelliJ IDEA, iOS et GitHub, chacun en clair et sombre.
- Définissez un avatar distinct pour vous et pour chaque IA.
- Téléphone et bureau prennent en charge le chinois simplifié, l’anglais, l’arabe, le français, le russe, l’espagnol et le japonais.

## 4. Fonctionnement

Les outils de programmation IA s’exécutent toujours sur l’ordinateur et lisent ou modifient ses fichiers ; le téléphone envoie les messages, affiche les résultats et gère les validations.

- **Service de bureau :** tourne en arrière-plan, démarre les agents à la demande, diffuse réponses, appels d’outils et modifications vers le téléphone, et fournit l’accès aux fichiers et les transferts.
- **Application mobile :** se connecte au service par une connexion chiffrée. Le premier appairage par QR code enregistre l’empreinte du certificat de l’ordinateur, vérifiée à chaque connexion.
- **Accès distant :** le réseau local est utilisé lorsque les deux appareils partagent le même Wi-Fi. Sinon, Tailscale forme un maillage privé, en direct si possible, avec relais du trafic chiffré sinon.

## 5. Installation et utilisation

### 5.1 Plateformes prises en charge

| Appareil | Plateforme |
| --- | --- |
| Téléphone | Android 8.0 ou ultérieur |
| Ordinateur | macOS sur Intel ou Apple silicon. Windows n’est pas encore adapté. |

Installez au moins un outil de programmation IA pris en charge sur l’ordinateur. PocketDesk le détecte automatiquement.

### 5.2 Compiler depuis les sources

Installez Go et Flutter, puis exécutez :

```bash
# Application de bureau macOS. Sortie : server/dist/. Ajoutez --install pour l’installer dans Applications.
scripts/package-mac.sh

# APK Android séparés par architecture CPU. Sortie : app/build/app/outputs/flutter-apk/
scripts/build-apk.sh
```

### 5.3 Appairer et démarrer

1. Ouvrez PocketDesk sur l’ordinateur et choisissez **Appairer un téléphone** pour afficher un QR code.
2. Scannez-le avec l’application mobile, puis choisissez **Autoriser** sur l’ordinateur.

Pour l’accès à distance, installez Tailscale sur le Mac et le téléphone et connectez-vous au même compte.

## 6. Remarques

Si Clash Verge utilise le mode TUN sur l’ordinateur, désactivez **Use Tailscale DNS settings** dans Tailscale.

Sinon, les requêtes DNS et une partie du trafic peuvent contourner Clash, quitter le proxy et exposer votre position réseau réelle.

| Appareil | Action |
| --- | --- |
| Mac | Cliquez sur l’icône Tailscale de la barre des menus et désactivez **Use Tailscale DNS settings**. |
| Téléphone Android | Si le téléphone utilise aussi un proxy, désactivez **Use Tailscale DNS** dans les réglages Tailscale. |

## 7. Communauté

[LINUX DO](https://linux.do/) est une communauté où les développeurs discutent de projets open source et d’outils IA. Merci à ses membres pour leurs échanges et retours sur les outils open source et les workflows Agent.

## 8. Licence

MIT. Voir [LICENSE](LICENSE).
