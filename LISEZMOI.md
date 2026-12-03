# LidarScan3D

Deux outils qui fonctionnent ensemble :

| Outil | Où | Rôle |
|---|---|---|
| **LidarScan3D** (app iPhone) | iPhone 12 Pro Max (iOS 17+) | Scanner avec le LiDAR, nettoyer, exporter en STL / OBJ / 3MF / PLY |
| **LidarScan3D Studio** (page web) | PC, Mac, iPhone, iPad (navigateur) | Retouche poussée : couper le sol, supprimer les fragments, simplifier, mettre à l'échelle, exporter |

## L'app iPhone : deux modes de scan

- **Object Capture (haute qualité)** : photogrammétrie d'Apple guidée par le LiDAR, calculée sur l'iPhone. Elle convient aux objets de 5 cm à 1 m et donne les meilleurs détails.
- **Scan LiDAR (rapide)** : maillage LiDAR en temps réel (précision d'environ 1 à 2 cm). Il convient aux meubles, aux gros objets et aux pièces. Le sol, les murs et les tables sont retirés automatiquement grâce à la classification d'ARKit.

Ensuite : nettoyage (objet principal seul), aperçu 3D, puis export en **STL, OBJ, 3MF ou PLY**. Tous les fichiers sont en millimètres, axe Z vers le haut et posés à plat, donc prêts pour un trancheur comme Cura, PrusaSlicer ou Bambu Studio. Le bouton « Partager » permet d'enregistrer le fichier dans Fichiers, iCloud Drive ou AirDrop pour l'envoyer vers le PC.

## Installer l'app sur ton iPhone

Apple impose un **Mac avec Xcode** pour installer une app qui ne vient pas de l'App Store. Il n'existe pas d'autre moyen.

1. Sur le Mac, installe **Xcode 15 ou plus récent** depuis le Mac App Store (gratuit).
2. Dézippe le projet et ouvre le dossier **`LidarScan3D.swiftpm`** (double-clic : il s'ouvre dans Xcode).
3. Dans Xcode, ouvre **Settings > Accounts** et ajoute ton identifiant Apple (un compte gratuit suffit).
4. Clique sur le projet, onglet **Signing & Capabilities**, puis choisis ton équipe (« Personal Team »). Si Xcode signale que l'identifiant est déjà pris, change le Bundle Identifier dans `Package.swift`.
5. Branche l'iPhone en USB. Sur l'iPhone, va dans **Réglages > Confidentialité et sécurité > Mode développeur**, active-le, puis redémarre.
6. Choisis ton iPhone en haut de Xcode et clique sur **▶ Run**.
7. Au premier lancement, va dans **Réglages > Général > VPN et gestion de l'appareil** pour faire confiance à ton certificat.

> Avec un compte Apple gratuit, l'app doit être réinstallée depuis Xcode **tous les 7 jours**. Le compte développeur payant (99 €/an) supprime cette limite.

**Pas de Mac ?** Tu peux louer un Mac dans le cloud (MacinCloud, par exemple) ou en emprunter un juste pour l'installation.

## LidarScan3D Studio (PC)

Ouvre `LidarScan3D-Studio.html` dans Chrome, Edge, Firefox ou Safari. Une connexion internet est nécessaire au premier chargement pour récupérer la bibliothèque 3D. Glisse-y un fichier OBJ, STL, PLY ou 3MF. Rien n'est envoyé sur internet : tout le traitement se fait sur ton appareil.

## Conseils de scan

- Utilise une lumière uniforme et évite les reflets. Les objets brillants, transparents ou noirs mats se scannent mal.
- Pose l'objet sur une surface contrastée et unie, puis fais **2 ou 3 tours** à des hauteurs différentes.
- En mode Object Capture, retourne l'objet entre deux passages pour capturer le dessous.
