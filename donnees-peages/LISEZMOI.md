# Données de péage de Route Maline

Ce dossier contient les grilles officielles de péage et ce qui sert à les convertir pour le site.

| Fichier | Contenu |
|---|---|
| `aprr-2026.txt` | Grille APRR (texte copié du PDF officiel), au 1er février 2026, classes 1 à 5 |
| `area-2026.txt` | Grille AREA (Alpes), au 1er février 2026, classes 1 à 5 |
| `vinci-classe1-2026.pdf` | Grilles Vinci Autoroutes, classe 1, au 1er juin 2026 (seule la page 1 A7/A9/A54 est lue) |
| `osm_tolls.json` | Les péages d'OpenStreetMap (nom, exploitant, position) |
| `positions.json` | La position trouvée pour chaque gare |
| `tarifs.json` | Toutes les grilles converties (sortie du script) |

## Mettre à jour (chaque année)

1. Télécharger les nouvelles grilles : voyage.aprr.fr → « Tarifs de péage », vinci-autoroutes.com → « Tarifs de péage ».
2. Remplacer les fichiers de ce dossier (garder des noms qui contiennent `aprr`, `area` ou `vinci`).
3. Lancer, depuis la racine du projet :

```bash
pip install pdfplumber
python3 tools/convertir_peages.py donnees-peages donnees-peages/tarifs.json
python3 tools/placer_gares.py donnees-peages/tarifs.json donnees-peages/osm_tolls.json donnees-peages/positions.json
python3 tools/generer_js.py donnees-peages/tarifs.json donnees-peages/positions.json js/peages-data.js
```

Le premier script affiche des contrôles (prix négatifs, trajets pas symétriques, classes dans le désordre) : tout doit être à 0.
Le deuxième liste les gares sans position : on peut en ajouter à la main dans `ALIAS` ou `EXTRA` (tools/placer_gares.py).
