ScanDuo — installation et premier lancement
============================================

ScanDuo pilote le scanner Canon imageFORMULA DR-C225 II (référence interne Canon « DR-C2252 »)
et enregistre chaque numérisation à la fois en PDF et en JPG.

Ce qu'il vous faut
------------------

- Un Mac sous macOS 13 (Ventura) ou plus récent, Apple Silicon ou Intel.
- Le scanner branché en USB, allumé (bac d'alimentation ouvert).
- Le pilote TWAIN officiel de Canon (gratuit).
- Sur un Mac Apple Silicon : Rosetta 2 (gratuit, fourni par Apple).

Pourquoi le pilote Canon et Rosetta ? Le DR-C225 II ne possède pas de pilote intégré à macOS :
Canon ne fournit qu'un pilote « TWAIN », et ce pilote est un logiciel Intel. ScanDuo l'utilise
par l'intermédiaire d'un petit module Intel livré dans l'application ; sur un Mac Apple Silicon,
macOS fait fonctionner ce module et le pilote grâce à Rosetta 2.


Étape 1 — Installer le pilote Canon
-----------------------------------

1. Ouvrez la page d'assistance Canon du DR-C225 II :
   https://asia.canon/en/support/0100992131
   (le même pilote est proposé sur le site Canon de votre pays, rubrique Assistance du DR-C225 II).
2. Téléchargez « DR-C225/DR-C225 II TWAIN Driver for Mac » (version 2.2.25.1031 ou plus récente).
3. Ouvrez le fichier téléchargé et suivez l'installateur.
4. Redémarrez le Mac.

L'installateur place le pilote ici : /Library/Image Capture/TWAIN Data Sources/DRC225.ds


Étape 2 — Installer Rosetta 2 (Mac Apple Silicon uniquement)
------------------------------------------------------------

Si votre Mac possède une puce Apple (M1, M2, M3, M4…), ouvrez l'application Terminal
(dossier Applications > Utilitaires), collez la ligne suivante puis appuyez sur Entrée :

    softwareupdate --install-rosetta --agree-to-license

Si Rosetta est déjà installé, la commande l'indique simplement. Sur un Mac Intel, passez cette étape.


Étape 3 — Installer ScanDuo
---------------------------

1. Ouvrez l'image disque « ScanDuo-….dmg ».
2. Faites glisser « ScanDuo » sur le dossier « Applications ».
3. Éjectez l'image disque.


Étape 4 — Premier lancement
---------------------------

ScanDuo n'est pas distribué par l'App Store ni signé avec un compte développeur Apple payant.
Au premier lancement, macOS demande donc une confirmation.

1. Ouvrez ScanDuo depuis le dossier Applications. macOS affiche un message indiquant que
   l'application n'a pas pu être vérifiée : cliquez sur « Terminé » (ou « OK »).
2. Ouvrez le menu Pomme > Réglages Système > Confidentialité et sécurité.
3. Descendez jusqu'à la rubrique « Sécurité » : un message mentionne ScanDuo.
   Cliquez sur « Ouvrir quand même », puis confirmez avec votre mot de passe ou Touch ID.

Sur macOS 13 et 14, vous pouvez aussi faire un clic droit sur ScanDuo > « Ouvrir » > « Ouvrir ».

Autre méthode, par le Terminal (une seule fois) :

    xattr -dr com.apple.quarantine /Applications/ScanDuo.app

Cette confirmation n'est demandée qu'une fois. macOS peut ensuite demander l'autorisation
d'accéder au dossier Documents : acceptez, c'est là que ScanDuo enregistre vos numérisations
(dossier Documents > ScanDuo, modifiable dans les réglages).


Étape 5 — Vérifier que le scanner est reconnu
---------------------------------------------

1. Fermez Canon CaptureOnTouch s'il est ouvert (un seul logiciel peut utiliser le scanner à la fois).
2. Dans ScanDuo, cliquez sur « Réglages du scanner » (ou menu ScanDuo > Réglages du scanner…).
3. En haut de la colonne de gauche, une liste de contrôle indique l'état de chaque élément :
   scanner branché en USB, pilote Canon installé, Rosetta 2, module TWAIN, pilote reconnu.
   Tout doit être coché en vert, et le menu « Scanner » doit proposer « Canon DR-C225 TWAIN ».
4. Placez une feuille dans le chargeur et cliquez sur « Numériser ».

Après la numérisation, la fenêtre « Prévisualisation et édition » s'ouvre automatiquement.
Vérifiez les pages, modifiez le titre si vous le souhaitez, puis cliquez sur
« Enregistrer le PDF et les JPG ».


En cas de difficulté
--------------------

- Un élément de la liste de contrôle est en orange : le texte à côté indique quoi faire
  (installer le pilote, installer Rosetta, brancher le scanner…). Cliquez ensuite sur le bouton
  d'actualisation à droite du menu « Scanner ».
- Le scanner est branché mais la numérisation échoue : cliquez sur « Diagnostic du scanner… »
  dans les réglages. Le rapport décrit précisément ce que répond le pilote Canon ;
  utilisez « Copier le rapport » pour le transmettre.
- « Impossible d'ouvrir le scanner » : vérifiez que CaptureOnTouch et tout autre logiciel de
  numérisation sont fermés, que le bac du scanner est ouvert, puis débranchez et rebranchez le câble USB.
- ScanDuo ne simule jamais une numérisation : si le scanner n'est pas accessible, il l'indique
  et ne produit aucun fichier.


Désinstaller
------------

Placez ScanDuo (dossier Applications) dans la corbeille. Vos documents numérisés restent dans
Documents > ScanDuo. Les préférences et l'index de la bibliothèque se trouvent dans
~/Library/Application Support/ScanDuo et ~/Library/Preferences/com.scanduo.app.plist.
