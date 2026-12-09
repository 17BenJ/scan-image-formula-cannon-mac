Application macOS de numérisation pour le Canon imageFORMULA DR-C225 II : une seule numérisation produit un PDF et une image JPG par page, avec des noms synchronisés.

## Nouveautés de la version 1.1.0

- **Bouton Start du scanner** : une pression lance la numérisation avec les réglages en cours (option dans les réglages, avec l'état de l'écoute affiché en direct).
- **Noms de fichiers libres** : numéro de document facultatif pour le PDF ; nom des JPG identique au PDF ou personnalisé ; numéro de page facultatif, avec séparateur et nombre de chiffres au choix. La numérotation des pages continue à la suite des images déjà présentes dans le dossier.
- **Recto verso** : le réglage est vérifié auprès du pilote Canon et redemandé si nécessaire ; la suppression des pages blanches par le pilote est désactivée ; un message précis s'affiche si le pilote ne l'active pas.
- **Fenêtre de réglages du pilote Canon** : nouvelle option pour faire les réglages directement dans la fenêtre du pilote.
- **Diagnostic** : le rapport contient le journal de la dernière numérisation (réglages demandés et réponses du pilote) et l'état du bouton Start.
- Corrections : le message « Un fichier … existe déjà » ne s'affiche plus à tort pendant l'enregistrement ; le message sur la détection automatique du format ne s'affiche plus quand le pilote a bien cadré les pages.

## Installer

1. Installez le pilote Canon « DR-C225/DR-C225 II TWAIN Driver for Mac » puis redémarrez le Mac.
2. Sur un Mac Apple Silicon, installez Rosetta 2 : `softwareupdate --install-rosetta --agree-to-license`
3. Téléchargez `ScanDuo-….dmg` ci-dessous, ouvrez-le et glissez ScanDuo dans Applications.
4. Au premier lancement : Réglages Système > Confidentialité et sécurité > « Ouvrir quand même ».

Le guide complet se trouve dans `docs/INSTALLATION.md` (également fourni dans l'image disque sous le nom « Lisez-moi »).

## Configuration requise

macOS 13 ou plus récent, Mac Apple Silicon ou Intel, scanner branché en USB.
