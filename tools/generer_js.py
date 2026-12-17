#!/usr/bin/env python3
"""Fabrique js/peages-data.js pour le site à partir de out.json (prix) et positions.json (GPS).
Seules les gares placées sur la carte sont gardées. Format compact :
  R[reseau].G = [[nom, lat, lon], ...]   R[reseau].P = "i,j,c1,c2,c3,c4,c5;..."  (i<j, prix en €, vide = inconnu)"""
import json, sys
def titre(s):
    if s.isupper():
        s = s.title().replace(' S/', ' s/').replace("'S", "'s").replace(' De ', ' de ').replace(' Du ', ' du ').replace(' La ', ' la ').replace(' Les ', ' les ')
    return s
def main(src, pos, dst):
    D = json.load(open(src)); POS = json.load(open(pos)); R = {}
    noms = {'APRR': 'APRR', 'AREA': 'AREA', 'VINCI_A7': 'Vinci (ASF)'}
    for res, d in D.items():
        G = [g for g in d['gares'] if f'{res}|{g}' in POS]; idx = {g: i for i, g in enumerate(G)}; parts = []; vus = set()
        for k, v in d['prix'].items():
            a, b = k.split('|')
            if a not in idx or b not in idx or a == b: continue
            i, j = sorted((idx[a], idx[b]))
            if (i, j) in vus: continue
            vus.add((i, j)); c = v.get('c') or [v.get('c1'), None, None, None, None]
            parts.append(f'{i},{j},' + ','.join('' if x is None else ('%g' % x) for x in c))
        R[res] = {'n': noms.get(res, res), 'G': [[titre(g)] + POS[f'{res}|{g}'] for g in G], 'P': ';'.join(parts)}
        print(res, len(G), 'gares', len(parts), 'paires')
    js = ('/* Tarifs officiels de péage 2026, générés par tools/generer_js.py — ne pas modifier à la main.\n'
          '   APRR et AREA : grilles au 1er février 2026 (classes 1 à 5). Vinci (ASF) A7/A9 : classe 1 au 1er juin 2026.\n'
          '   Positions des gares : OpenStreetMap (© contributeurs OpenStreetMap). */\n'
          'window.PEAGES=' + json.dumps({'maj': '2026', 'R': R}, ensure_ascii=False, separators=(',', ':')) + ';\n')
    open(dst, 'w', encoding='utf-8').write(js); print(dst, len(js)//1024, 'Ko')
if __name__ == '__main__': main(*sys.argv[1:4])
