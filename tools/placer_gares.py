#!/usr/bin/env python3
"""Trouve la position GPS de chaque gare à partir des péages d'OpenStreetMap (barrier=toll_booth).
Usage : python3 tools/placer_gares.py out.json osm_tolls.json positions.json"""
import json, sys, re, unicodedata, difflib
# Noms écrits autrement dans OpenStreetMap
ALIAS = {'AMBERIEU': 'Ambérieu-en-Buguey', 'GIDY': 'Saran-Gidy', 'LA BOISSE': 'Péage de La Boisse', 'LA COTIERE': 'Péage de La Côtière',
         'LES EPRUNES': 'Péage des Eprunes', 'REIMS EST (TAISSY)': 'Péage de Reims Est', 'REIMS NORD (ORMES)': 'Péage de Reims Nord',
         'REIMS OUEST (THILLOIS)': 'Péage de Reims Ouest', 'ST MARTIN BELLEVUE A41 N': 'Saint-Martin-B. A41N', 'Auberives': 'Auberives Nord-Sud',
         'ST MARTIN BELLEVUE A410': 'Saint-Martin-B. A410'}
OPS = {'APRR': {'APRR'}, 'AREA': {'AREA', 'ADELAC'}, 'VINCI_A7': {'ASF'}}
def norm(s):
    s = ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn').lower()
    s = s.replace('’', "'").replace('s/', 'sur ').replace('/', ' ')
    s = re.sub(r"\b(gare de peage|peage|gare)\b( de la| de l'| des| du| de| d')?", ' ', s)
    s = re.sub(r'\bsainte\b', 'ste', s); s = re.sub(r'\bsaint\b', 'st', s)
    s = re.sub(r"[-'.,()]", ' ', s)
    s = re.sub(r'\b(barriere|bar|echangeur|ech|limite de concession|systeme ferme|systeme ouvert)\b', ' ', s)
    return re.sub(r'\s+', ' ', s).strip()
def main(src, osm, dst):
    D = json.load(open(src)); B = json.load(open(osm)); out = {}; manque = {}
    for res, R in D.items():
        cand = {}
        for n, op, ref, lat, lon in B:
            if not n or (op and op.upper() not in OPS.get(res, set())): continue
            cand.setdefault(norm(n), []).append((lat, lon))
        tous = {}
        for n, op, ref, lat, lon in B:
            if n: tous.setdefault(norm(n), []).append((lat, lon))
        keys = list(cand); keys2 = list(tous)
        for g in R['gares']:
            # d'abord le nom exact (même exploitant, puis n'importe lequel : la grille APRR contient des gares
            # Cofiroute, Sanef…), ensuite seulement un nom très proche
            k = norm(ALIAS.get(g, g)); hit = cand.get(k) or tous.get(k)
            if not hit:
                m = difflib.get_close_matches(k, keys, n=1, cutoff=0.9)
                if m: hit = cand[m[0]]
            if not hit:
                m = difflib.get_close_matches(k, keys2, n=1, cutoff=0.92)
                if m: hit = tous[m[0]]
            if hit:
                # plusieurs péages du même nom : on garde le groupe le plus fourni (à moins de ~5 km les uns des autres)
                best = max(hit, key=lambda h: sum(abs(h[0]-o[0]) + abs(h[1]-o[1]) < 0.06 for o in hit))
                grp = [o for o in hit if abs(best[0]-o[0]) + abs(best[1]-o[1]) < 0.06]
                lat = sum(h[0] for h in grp)/len(grp); lon = sum(h[1] for h in grp)/len(grp)
                out[f'{res}|{g}'] = [round(lat, 5), round(lon, 5)]; continue
            manque.setdefault(res, []).append(g)
    out.update(EXTRA)
    json.dump(out, open(dst, 'w'), ensure_ascii=False, indent=0)
    for r, l in manque.items(): print(f'{r} : {len(l)} gares sans position :', ', '.join(l))
    print(len(out), 'gares placées')
EXTRA = {'VINCI_A7|Péage de Lançon (Aix/Berre)': [43.59399, 5.17254]}   # trouvées par recherche d'adresse (Nominatim)
if __name__ == '__main__': main(*sys.argv[1:4])
