# Publier WinnerLife sur itch.io (APK en téléchargement)

itch.io = plateforme indépendante, **gratuite**, sans revue, téléchargement APK
direct. Idéal pour diffuser WinnerLife en attendant (ou à la place) du Play
Store.

## 1. Créer le compte (2 min)

1. Va sur **itch.io** → *Sign up* (e-mail + mot de passe).
2. Vérifie l'e-mail, connecte-toi.

## 2. Créer la page du jeu (10 min)

1. En bas de page → **Dashboard** → **Create new project**.
2. Remplis :

| Champ | Valeur proposée |
|---|---|
| **Title** | WinnerLife — Jeux, tournois et échecs en ligne |
| **Project type** | Downloadable · **APK** (coche « This file is intended for Android ») |
| **Price** | Name your own price → **0 $** (ou « No payments ») |
| **Genre** | Multijoueur / Sport / Casino (case « Adult only » si tu gardes le jeu d'argent : **18+**) |
| **Classification** | 18+ si jeu d'argent réel (obligatoire, sinon refus possible) |
| **Description** | copie celle du Play Store (voir plus bas) |
| **Cover** | 630×500 px — tu peux la fabriquer à partir de la carte `WinnerLife_Pub\cartes\01_accroche.png` recadrée |
| **Screenshots** | 4 à 6 captures verticales de l'app (accueil, échecs, casino, portefeuille) |

### Description à copier-coller

```
WinnerLife — le sport, les jeux et les défis de Guinée, dans une seule app.

✓ Échecs EN LIGNE : 1 contre 1, salons à code, tournois, classement
✓ Casino : Aviator, roulette, machine à sous, Mines, Plinko, Roue de la fortune, Penalty Kick
✓ Ligue virtuelle WinnerLife (4 matchs simulés toutes les 3 minutes), Loto / Tombola (2 tirages par jour, vérifiables), Jackpot progressif commun
✓ Défis 1v1 aux échecs avec mise : le vainqueur empoche la cagnotte (nulle remboursée)
✓ Concours de pronostics football : pronostiquez le 1/X/2 et gagnez la dotation
✓ Tournois et classements en GNF
✓ Portefeuille Orange Money : dépôt et retrait, vérification KYC
✓ Connexion e-mail / mot de passe (Firebase)
✓ Gratuit · Android 8+ · 56 Mo

Jeux d'argent réservés aux 18 ans et plus. Jouez de façon responsable.
```

## 3. Téléverser l'APK

1. Section **Uploads** → *Upload files* → choisis
   `build\app\outputs\apk\release\app-release.apk` ;
2. Coche **« This file is intended for Android »** (affiche le bouton
   *Download now* sur mobile) ;
3. Version : `1.7.0+7` dans le champ dédié.

## 4. Rendre la page publique

* **Save & view page** → copie l'URL
  (`https://<tonpseudo>.itch.io/winnerlife`) : **c'est ton lien de
  téléchargement**.
* Optionnel : **Embed** → tu peux aussi l'intégrer sur un site.

## 5. Mettre à jour plus tard

1. `pubspec.yaml` : `version: 1.7.0+8` (**+8, jamais inférieur**) ;
2. `flutter build apk --release` ;
3. itch.io → Dashboard → ton jeu → **Edit game** → Uploads →
   *Add version* (ou remplace le fichier) → indique la nouvelle version.

## Points de vigilance

* **Signature** : l'APK est signé avec `android/winnerlife-release.keystore`
  (voir `android/SIGNATURE_WINNERLIFE.txt`). **Ne perds jamais ce fichier ni
  son mot de passe** — sinon plus aucune mise à jour possible.
* **18+** : l'app contient du jeu d'argent réel → case « Adult only »
  obligatoire sur itch.io, comme sur toute autre plateforme.
* **Backend** : l'APK release pointe sur
  `https://winnerlife-guin-e-2.onrender.com` (vérifié en ligne, réponse 200).
  Aucun réglage nécessaire dans l'app.
* itch.io n'envoie **aucune** notification de mise à jour aux joueurs :
  annonce la nouvelle version dans la description ou un post *Development*.
