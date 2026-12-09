# Compatibilité du Canon imageFORMULA DR-C225 II (« DR-C2252 ») avec macOS

Ce document résume les vérifications faites avant d'écrire ScanDuo, et les choix techniques qui en découlent.

## Identification du scanner

| Élément | Valeur |
|---|---|
| Nom commercial | Canon imageFORMULA DR-C225 II (et DR-C225W II avec Wi-Fi) |
| Référence utilisée par Canon dans ses manuels et pilotes | DR-C2252 |
| Fabricant USB | Canon Electronics, identifiant `0x1083` |
| Produit USB | `0x1658` (identique au DR-C225 de première génération) |
| Chargeur | automatique, recto verso en un seul passage |

## Ce que Canon fournit pour macOS

Vérifié en examinant le paquet officiel `DR-C225_Driver_V.2.2.25.1031forMac.pkg`
(liste des fichiers, fichiers `Info.plist` et en-têtes des binaires) :

- **Un pilote TWAIN uniquement** : `/Library/Image Capture/TWAIN Data Sources/DRC225.ds`
  (identifiant `com.canonElectronics.drC225`, nom de source TWAIN « Canon DR-C225 TWAIN »).
- **Aucun pilote ICA** (Image Capture) : le scanner n'apparaît donc ni dans l'application
  « Transfert d'images » de macOS, ni dans Aperçu, ni par l'interface `ImageCaptureCore`.
- **Le binaire du pilote est Intel (x86_64) seulement.** Il ne peut être chargé que par un
  programme Intel. Sur un Mac Apple Silicon, cela impose **Rosetta 2**.
- Versions de macOS annoncées par Canon pour ce pilote : 13, 14, 15, 26 et 27.
- Le paquet contient aussi un service facultatif (« imageFORMULA Web Scan Service ») non documenté,
  que ScanDuo n'utilise pas.

## Voies écartées

| Voie | Constat | Décision |
|---|---|---|
| `ImageCaptureCore` (interface native d'Apple) | Le scanner n'a pas de pilote ICA et n'est pas compatible AirScan/eSCL en USB. | Impossible pour ce modèle. ScanDuo garde tout de même cette voie pour les autres scanners reconnus par macOS. |
| SANE, module `canon_dr` | Le DR-C225 y est classé « basic » : calibration médiocre, mode niveaux de gris pouvant planter. | Écartée : qualité insuffisante. |
| Protocole USB direct pour numériser | Protocole propriétaire, non documenté par Canon. | Écartée pour les images. Seule la lecture du bouton Start l'utilise (voir plus bas). |

## Voie retenue : TWAIN, par un module Intel dédié

```
ScanDuo.app (SwiftUI, Apple Silicon + Intel)
   │  lance, pour chaque numérisation
   ▼
TwainBridge (petit exécutable Intel, dans l'application ; avec Rosetta 2 sur Apple Silicon)
   │  charge TWAIN.framework (macOS) puis le pilote Canon DRC225.ds
   ▼
Scanner DR-C225 II (USB)
```

- `TwainBridge` règle le pilote (chargeur, recto verso, résolution, mode couleur, format,
  luminosité, contraste, redressement), récupère chaque image en mémoire et l'écrit en TIFF sans perte.
- Il transmet l'avancement à l'application ligne par ligne (une page = une ligne).
- Il ne fabrique jamais d'image : sans pilote, sans scanner ou sans papier, il renvoie une erreur explicite.
- L'application n'est ni « sandboxée » ni soumise à l'environnement d'exécution renforcé, afin que le module
  puisse charger le pilote Canon, qui est une extension tierce.

## Bouton Start du scanner

TWAIN ne transmet pas les pressions du bouton du scanner, et Canon ne documente pas d'autre moyen.
ScanDuo lit donc directement l'état du panneau du scanner par USB, avec un petit module séparé (`ScanDuoPanel`) :

- La commande utilisée (« lecture du panneau ») est celle que décrit le module libre SANE `canon_dr`, qui
  prend en charge le DR-C225 (`0x1083:0x1658`). ScanDuo n'envoie que cette lecture, et une demande d'état
  si le scanner signale une erreur : aucun réglage, aucune commande de numérisation.
- Le module interroge le scanner plusieurs fois par seconde. Il est **arrêté avant chaque numérisation et chaque
  diagnostic**, puis relancé ensuite : le pilote Canon a besoin de l'usage exclusif du scanner pendant
  qu'il travaille.
- Si un autre logiciel utilise le scanner (CaptureOnTouch par exemple), la lecture est refusée par macOS :
  ScanDuo l'indique sous l'option et réessaie plus tard.
- L'état de l'écoute et le nombre de pressions détectées sont affichés dans les réglages, sous l'option
  « Numériser avec le bouton Start du scanner ». Le rapport de diagnostic contient une rubrique
  « Bouton Start du scanner » avec la réponse brute du scanner.

## Recto verso et réglages du pilote

- ScanDuo demande le recto verso au pilote (`CAP_DUPLEXENABLED`), relit la valeur réellement en vigueur, et la
  redemande après les autres réglages. Si le pilote ne l'active pas, un message le dit après la numérisation.
- La suppression des pages blanches par le pilote est désactivée : sinon un verso clair pourrait être écarté
  avant même d'arriver à ScanDuo. La détection des pages blanches est faite par ScanDuo, de façon visible.
- Chaque numérisation laisse un journal (réglage demandé, réponse du pilote, valeur relue, taille de chaque
  image reçue), visible dans « Diagnostic du scanner… ».
- L'option « Fenêtre de réglages du pilote Canon » affiche la fenêtre du pilote avant la numérisation : les
  réglages qui y sont faits s'appliquent tels quels. Elle sert de solution de repli si le pilote refuse un
  réglage demandé par ScanDuo.
- Format automatique : si le pilote n'accepte aucune des deux détections automatiques de TWAIN, ScanDuo ne force
  plus de format ; il laisse le pilote cadrer et ne signale un problème que si les pages reçues ont exactement
  la taille d'un format standard.

## Limites connues

- **Rosetta 2 est indispensable sur Apple Silicon** tant que Canon ne publie pas de pilote natif.
  Si Apple retirait Rosetta d'une future version de macOS, il faudrait un nouveau pilote Canon.
- Les réglages réellement acceptés dépendent du pilote Canon. Lorsqu'il refuse un réglage
  (par exemple le recto verso), ScanDuo l'indique après la numérisation.
  La luminosité et le contraste sont appliqués par ScanDuo lui-même si le pilote ne les prend pas en charge ;
  la détection des pages blanches est toujours faite par ScanDuo.
- Un seul logiciel peut utiliser le scanner à la fois : fermez CaptureOnTouch avant de numériser.
- Le bouton Start n'est écouté que lorsque ScanDuo est ouvert, et pas pendant une numérisation.
- Connexion Wi-Fi du DR-C225W II : non prise en charge (USB uniquement).

## État des vérifications

| Vérification | État |
|---|---|
| Contenu et architecture du pilote Canon | Vérifié sur le paquet officiel |
| Compilation de l'application et du module Intel sur macOS | Faite automatiquement à chaque modification (GitHub Actions) |
| Tests automatiques (nommage, double sortie PDF + JPG, OCR, bibliothèque) | Exécutés automatiquement sur macOS |
| Lancement de l'application construite, affichage des fenêtres, ouverture des réglages par le menu | Vérifié automatiquement sur macOS (captures d'écran contrôlées) |
| Module Intel : exécution avec Rosetta 2, chargement de `TWAIN.framework`, ouverture du gestionnaire de sources | Vérifié automatiquement sur macOS (sans pilote ni scanner sur la machine de compilation) |
| Module du bouton Start : compilation (Apple Silicon + Intel), exécution, réponse « scanner introuvable » sans scanner | Vérifié automatiquement sur macOS |
| Numérisation réelle avec le DR-C225 II (chargeur, 300 ppp, PDF + JPG) | Constatée sur le Mac relié au scanner |
| Recto verso, bouton Start du scanner | À valider sur le Mac relié au scanner, à l'aide du « Diagnostic du scanner » |

## Sources

- Page d'assistance Canon (pilote V2.2.25.1031 pour macOS 13 à 27) : https://asia.canon/en/support/0100992131
- Fiche produit Canon USA : https://www.usa.canon.com/support/p/imageformula-dr-c225-ii-office-document-scanner
- Manuel Canon « DR-C2252 / DR-C225W2 » : https://cweb.canon.jp/manual/dr/pdf/dr-c2252-c225w2usermanual.pdf
- État du module SANE `canon_dr` : https://gitlab.com/sane-project/backends/-/raw/master/doc/descriptions/canon_dr.desc
- Code du module SANE `canon_dr` (lecture du panneau) : https://gitlab.com/sane-project/backends/-/blob/master/backend/canon_dr.c
