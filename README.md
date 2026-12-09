# ScanDuo

Application macOS native pour numériser avec le **Canon imageFORMULA DR-C225 II** (référence Canon « DR-C2252 »).
Une seule numérisation produit **un PDF multipage et une image JPG par page**, avec des noms synchronisés :

```
Document_001.pdf    Document_001_Page_001.jpg    Document_001_Page_002.jpg
Document_002.pdf    Document_002_Page_001.jpg    …
```

Les numéros sont facultatifs et les noms entièrement réglables : PDF avec ou sans numéro de document, JPG du même
nom que le PDF ou d'un nom différent, pages numérotées ou non (séparateur et nombre de chiffres au choix).

- Installation pas à pas : [docs/INSTALLATION.md](docs/INSTALLATION.md)
- Compatibilité du scanner et choix techniques : [docs/COMPATIBILITE.md](docs/COMPATIBILITE.md)

## Fonctions

**Numérisation**
- Chargeur automatique, recto verso, résolution, format du papier, couleur / niveaux de gris / noir et blanc,
  luminosité, contraste, redressement, détection des pages blanches.
- **Bouton Start du scanner** : une pression lance la numérisation avec les réglages en cours, comme le bouton
  « Numériser » de la fenêtre (option désactivable).
- Fenêtre de réglages du pilote Canon utilisable à la demande, pour les réglages que le pilote n'accepte
  que par sa propre fenêtre.
- Détection du scanner (USB, pilote, Rosetta) avec liste de contrôle et rapport de diagnostic
  (journal des réglages réellement acceptés par le pilote à la dernière numérisation).
- Aucune numérisation simulée : si le scanner n'est pas accessible, l'application l'indique.

**Réglages en trois colonnes** (une seule fenêtre) : entrée à gauche, sortie PDF au centre, sortie JPG à droite.
Tous les réglages sont mémorisés.

**Édition après numérisation** (activée par défaut, mémorisée) : la fenêtre de prévisualisation s'ouvre après
chaque numérisation. On peut y afficher et agrandir les pages, les faire pivoter, les supprimer, les réordonner par
glisser-déposer, modifier le titre du PDF et le nom des JPG, ajouter des pages, et **rescanner une seule page**
sans toucher aux autres.

**PDF interrogeables** : reconnaissance de texte (OCR) par le framework Vision d'Apple, en français notamment.

**Bibliothèque** : tableau de bord, Mes documents, Mes archives, Mes dossiers (dossiers et sous-dossiers),
historique des numérisations, catégories, mots-clés, recherche dans le texte des documents, visionneuse,
fusion et séparation de PDF, export, partage par e-mail.

## Configuration requise

- macOS 13 ou plus récent, Apple Silicon ou Intel.
- Pilote Canon « DR-C225/DR-C225 II TWAIN Driver for Mac ».
- Rosetta 2 sur Apple Silicon (le pilote Canon est un logiciel Intel).

## Organisation du code

| Dossier | Contenu |
|---|---|
| `Sources/ScanDuo/App` | Point d'entrée, état central, fenêtres, boîtes de dialogue |
| `Sources/ScanDuo/Models` | Réglages, préférences, nommage des fichiers, session d'édition |
| `Sources/ScanDuo/Scanner` | Détection USB, pilotage TWAIN (via `TwainBridge`), scanners reconnus par macOS |
| `Sources/ScanDuo/Processing` | Traitement d'image, OCR (Vision), écriture PDF, double export PDF + JPG, outils PDF |
| `Sources/ScanDuo/Library` | Bibliothèque documentaire : index, dossiers, recherche, historique |
| `Sources/ScanDuo/Views` | Interface SwiftUI : fenêtre principale, réglages, édition, bibliothèque |
| `Helper/TwainBridge` | Module Intel (Objective-C) qui dialogue avec le pilote TWAIN de Canon |
| `Helper/ScanDuoPanel` | Module (C, IOKit) qui lit l'état du bouton Start du scanner par USB |
| `Tests/ScanDuoTests` | Tests automatiques |
| `Scripts` | Construction de l'application et de l'image disque |

Technologies : Swift, SwiftUI, AppKit, PDFKit, Vision, ImageIO, IOKit, ImageCaptureCore, TWAIN.

## Construire l'application soi-même

Sur un Mac disposant de Xcode ou des « Command Line Tools » (`xcode-select --install`) :

```bash
./Scripts/build_app.sh
```

Le script compile l'application (Apple Silicon + Intel), le module `TwainBridge` (Intel) et le module
`ScanDuoPanel` (Apple Silicon + Intel), assemble
`build/ScanDuo.app`, le signe localement et crée `build/ScanDuo-<version>.dmg`.

Tests automatiques :

```bash
swift test
```

## Remarques

- ScanDuo ne contient ni ne redistribue le pilote Canon : il doit être installé depuis le site de Canon.
- Canon, imageFORMULA et CaptureOnTouch sont des marques de Canon Inc. ; ScanDuo est un logiciel indépendant.
