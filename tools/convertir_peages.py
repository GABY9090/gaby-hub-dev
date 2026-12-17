#!/usr/bin/env python3
"""
Convertit les grilles officielles de péage (APRR, AREA, Vinci/ASF) en un fichier JSON propre.

Utilisation :
    python3 tools/convertir_peages.py donnees-peages/ js/peages-data.json

Le dossier d'entrée peut contenir :
  - le texte des grilles APRR et AREA (copié depuis leurs PDF : une ligne = un trajet)
    ou les PDF eux-mêmes (le texte est alors lu avec pdfplumber) ;
  - le PDF « Classe 1 » de Vinci Autoroutes (grilles en triangle) : seule la grille A7/A9/A54 (page 1)
    est lue pour l'instant.
Les prix sont en euros TTC. Une gare = un nom unique par réseau.
À relancer chaque année quand les nouveaux tarifs sortent (1er février, et 1er juin pour Vinci en 2026).
"""
import json, re, sys, unicodedata, os, glob
from collections import Counter, defaultdict

EURO = r'(\d+,\d{2}) €'
LIGNE = re.compile(r'^(?P<txt>.+?) (?P<km>\d+,\d+) ' + ' '.join([EURO]*5) + r'$')

def clean(s):
    return re.sub(r'\s+', ' ', s).strip()

def texte_pdf(path):
    import pdfplumber
    with pdfplumber.open(path) as pdf:
        return '\n'.join((p.extract_text() or '') for p in pdf.pages)

def lire_texte(path):
    if path.lower().endswith('.pdf'):
        return texte_pdf(path)
    return open(path, encoding='utf-8', errors='replace').read()

def reseau_de(texte):
    t = texte[:600].upper()
    if 'RÉSEAU AREA' in t or 'AREA - TARIFS' in t: return 'AREA'
    if 'RÉSEAU APRR' in t or 'APRR - TARIFS' in t: return 'APRR'
    return None

def lignes_tarifs(texte):
    """Rend des tuples (texte_gares, km, [prix classe 1..5])."""
    for l in texte.splitlines():
        m = LIGNE.match(clean(l))
        if m:
            prix = [float(x.replace(',', '.')) for x in m.groups()[2:7]]
            yield m.group('txt'), float(m.group('km').replace(',', '.')), prix

def couper_noms(items):
    """Sépare « GARE A GARE B » quand il n'y a pas de code : on choisit la coupure dont
    les deux moitiés reviennent le plus souvent comme gare d'entrée ET de sortie."""
    avec_codes = re.compile(r'^(\d{4,5}) (.+?) (\d{4,5}) (.+)$')
    out = []
    if items and all(avec_codes.match(t) for t, _, _ in items[:50]):
        for t, km, p in items:
            m = avec_codes.match(t)
            out.append((clean(m.group(2)), clean(m.group(4)), km, p, m.group(1), m.group(3)))
        return out
    ent, sor = Counter(), Counter()
    toks = [t.split(' ') for t, _, _ in items]
    for T in toks:
        for k in range(1, len(T)):
            ent[' '.join(T[:k])] += 1; sor[' '.join(T[k:])] += 1
    for (t, km, p), T in zip(items, toks):
        best = max(range(1, len(T)), key=lambda k: min(ent[' '.join(T[:k])], sor[' '.join(T[k:])]))
        out.append((' '.join(T[:best]), ' '.join(T[best:]), km, p, None, None))
    return out

# ---------- Vinci : grille en triangle (page 1 : A7 / A8 / A9 / A54 / A709) ----------
def vinci_page(path, page=0):
    import pdfplumber
    pdf = pdfplumber.open(path); p = pdf.pages[page]
    # 1) les noms écrits en diagonale : on regroupe les lettres alignées à 45°
    rot = [c for c in p.chars if c['text'].strip() and c.get('matrix') and abs(c['matrix'][1]) > 0.1]
    used = [False]*len(rot); labs = []
    for i, c in enumerate(rot):
        if used[i]: continue
        grp = [c]; used[i] = True; changed = True
        while changed:
            changed = False
            for j, d in enumerate(rot):
                if used[j]: continue
                if any(abs((d['x0']+d['top'])-(e['x0']+e['top'])) < 2.2 and abs(d['x0']-e['x0']) < 9 for e in grp):
                    grp.append(d); used[j] = True; changed = True
        grp.sort(key=lambda c: c['x0'])
        labs.append({'x': grp[0]['x0'], 'top': grp[0]['top'], 's': ''.join(c['text'] for c in grp)})
    labs.sort(key=lambda l: l['top'])
    diag = [l for l in labs if -150 < l['x']-l['top'] < -136 and not re.match(r'^(vers|\(|sud|A$|\d$)', l['s'])]
    # 2) les lignes de prix (petits chiffres), une ligne par gare
    ws = [w for w in p.extract_words(x_tolerance=0.8, extra_attrs=['size']) if abs(w['size']-4.9) < 0.03 and re.fullmatch(r'[\d,.]+', w['text'])]
    R = defaultdict(list)
    for w in ws: R[round(w['top'])].append(w)
    rows = [sorted(R[k], key=lambda w: w['x0']) for k in sorted(R)]
    # la ligne k (k cases) correspond à la gare k+1 du bord diagonal ; la colonne j à la gare j
    noms_page = texte_pdf_page(p)
    names = [joli_nom(l['s'], noms_page) for l in diag]
    pairs = {}
    for k, r in enumerate(rows):
        a = k + 1
        if a >= len(names): break
        if len(r) != a: raise ValueError(f'Vinci : la ligne {a} a {len(r)} cases au lieu de {a}')
        for j, w in enumerate(r):
            if w['text'] != '.': pairs[(names[j], names[a])] = float(w['text'].replace(',', '.'))
    return names, pairs

def texte_pdf_page(p):
    return [clean(l) for l in (p.extract_text() or '').splitlines()]

def sans_accents(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')

def joli_nom(brut, lignes):
    """« 11FortdeSt-Priest » -> « Fort de St-Priest » : le PDF colle les mots des noms écrits en biais."""
    b = re.sub(r'^\d+(\.\d+)?', '', brut)
    key = sans_accents(b).lower()
    for l in lignes:                      # 1) le nom existe tel quel ailleurs sur la page
        if sans_accents(l).replace(' ', '').lower() == key: return l
    b = re.sub(r'^(Péage)(de|d’)', lambda m: m.group(1) + ' ' + m.group(2) + (' ' if m.group(2) == 'de' else ''), b)
    b = re.sub(r'^(Bifurcation)', r'\1 ', b)
    b = re.sub(r'(Fort)(de)', r'\1 \2 ', b)
    b = re.sub(r'(?<=[a-zé])(nord|sud|est|ouest|centre)$', r' \1', b)
    b = re.sub(r'(?<=[a-zé])(?=[A-ZÉ])', ' ', b)
    b = b.replace('St-Pri est', 'St-Priest').replace('NîmesGarons', 'Nîmes Garons').replace('Lançon(', 'Lançon (')
    return re.sub(r'\s+', ' ', b).strip()

# ---------- programme ----------
def main(src, dst):
    reseaux = {}
    for f in sorted(glob.glob(os.path.join(src, '*'))):
        low = f.lower()
        if 'vinci' in low or 'c1-tarifs' in low or 'maille' in low:
            names, pairs = vinci_page(f, 0)
            reseaux['VINCI_A7'] = {'operateur': 'Vinci Autoroutes (ASF)', 'gares': names,
                                   'prix': {f'{a}|{b}': {'c1': v} for (a, b), v in pairs.items()}}
            print(f'Vinci : {len(names)} gares, {len(pairs)} prix (classe 1)'); continue
        if not low.endswith(('.txt', '.pdf')): continue
        texte = lire_texte(f); res = reseau_de(texte)
        if not res: print('ignoré :', f); continue
        items = list(lignes_tarifs(texte))
        rows = couper_noms(items)
        gares = sorted({r[0] for r in rows} | {r[1] for r in rows})
        prix = {}
        for a, b, km, p, ca, cb in rows:
            if 'Système Ouvert' in a + b or 'LIM.CONC' in a + b: continue   # pas une vraie gare
            prix[f'{a}|{b}'] = {'km': km, 'c': p}
        gares = sorted({k.split('|')[0] for k in prix} | {k.split('|')[1] for k in prix})
        reseaux[res] = {'operateur': res, 'gares': gares, 'prix': prix}
        print(f'{res} : {len(gares)} gares, {len(prix)} trajets')
    controles(reseaux)
    json.dump(reseaux, open(dst, 'w', encoding='utf-8'), ensure_ascii=False)
    print('écrit :', dst)

def controles(reseaux):
    """Contrôles : prix positifs, même prix dans les deux sens, classes croissantes (hors moto)."""
    for nom, R in reseaux.items():
        P = R['prix']; asym = neg = ordre = 0
        for k, v in P.items():
            a, b = k.split('|')
            c = v.get('c', [v.get('c1')])
            if any(x is None or x < 0 for x in c): neg += 1
            if 'c' in v and not (c[0] <= c[1] <= c[2] <= c[3]): ordre += 1
            r = P.get(f'{b}|{a}')
            if r and (r.get('c', [r.get('c1')])[0] != c[0]): asym += 1
        print(f'  contrôle {nom} : {neg} prix négatifs, {asym} trajets pas symétriques, {ordre} classes dans le désordre')

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
