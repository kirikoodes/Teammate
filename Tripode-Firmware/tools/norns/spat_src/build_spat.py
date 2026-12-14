# Construit tools/norns/spat_ui.html (SPAT السمت) a partir du gabarit.
#   python -X utf8 build_spat.py
# Injecte : la police 5x7 en tirets (DA Pigeons), les signes As-Simt (glyphes.json)
# et le mot السمت tel qu'il s'affiche sur l'ecran des tripodes (TXT_AR_A4 du firmware).
# Puis pousser sur le norns (le stream relit le fichier a chaque requete, pas de redemarrage) :
#   curl -X PUT -F "value=@../spat_ui.html" http://<norns>/api/v1/dust/code/tripode/spat_ui.html
import re, json, os

HERE = os.path.dirname(os.path.abspath(__file__))
FW = os.path.normpath(os.path.join(HERE, '..', '..', '..'))      # Tripode-Firmware/

font = open(os.path.join(HERE, 'police5x7.js'), encoding='utf-8').read().strip()
signs = json.load(open(os.path.join(HERE, 'glyphes.json'), encoding='utf-8'))
h = open(os.path.join(FW, 'include', 'pigeons_assets.h'), encoding='utf-8').read()
m = re.search(r'TXT_AR_A4\[1200\][^{]*\{([^}]*)\}', h)
b = [int(x, 16) for x in re.findall(r'0x[0-9A-Fa-f]+', m.group(1))]
W, H, ST = 95, 25, 48                                            # 4 bits d'alpha par pixel
a = lambda x, y: (b[y * ST + x // 2] >> 4) if x % 2 == 0 else (b[y * ST + x // 2] & 15)
ar = [''.join('#' if a(x, y) >= 7 else '.' for x in range(W)) for y in range(H)]

tpl = open(os.path.join(HERE, 'spat_pigeons.tpl.html'), encoding='utf-8').read()
sig = ('// les signes As-Simt (alphabet partage, ARCHI-SIMT/alphabet/glyphes.json) : damiers 8x8\n'
       'const SIGNS = ' + json.dumps(signs, separators=(',', ':')) + ';\n'
       '// السمت tel qu\'il s\'affiche sur l\'ecran des tripodes (Tripode-Firmware/include/pigeons_assets.h, TXT_AR)\n'
       'const AR_ROWS = ' + json.dumps(ar) + ';')
out = tpl.replace('/*FONT*/', font + ';').replace('/*SIGNS*/', sig)   # la police n'a pas de ';' final
dst = os.path.join(HERE, '..', 'spat_ui.html')
open(dst, 'w', encoding='utf-8', newline='\n').write(out)
print(len(out), 'octets ->', os.path.normpath(dst))
