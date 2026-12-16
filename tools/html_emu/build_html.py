# Construit TEAMMATE.POTO.html : le NORNS VIRTUEL du workshop (aucun norns necessaire).
#   python -X utf8 tools/html_emu/build_html.py
# Le vrai script (TEAMMATE.POTO.lua + lib/*.lua) est embarque tel quel et tourne dans le
# navigateur grace a Fengari (interprete Lua en JavaScript, licence MIT, vendor/).
# A relancer apres chaque mise a jour du script norns : la version HTML suit automatiquement.
import json, os, glob

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, '..', '..'))
SPAT = os.path.join(ROOT, 'Tripode-Firmware', 'tools', 'norns', 'spat_src')

def rd(p): return open(p, encoding='utf-8').read().replace('\r\n', '\n')

lua = {'TEAMMATE.POTO': rd(os.path.join(ROOT, 'TEAMMATE.POTO.lua'))}
for p in sorted(glob.glob(os.path.join(ROOT, 'lib', '*.lua'))):
    lua['lib/' + os.path.splitext(os.path.basename(p))[0]] = rd(p)
lua['__shim'] = rd(os.path.join(HERE, 'norns_shim.lua'))

def js(v):  # JSON sur pour un <script> (pas de </script> possible)
    return json.dumps(v, ensure_ascii=False).replace('</', '<\\/')

font  = rd(os.path.join(SPAT, 'police5x7.js')).strip()
signs = json.load(open(os.path.join(SPAT, 'glyphes.json'), encoding='utf-8'))
ar    = json.load(open(os.path.join(HERE, 'ar_rows.json'), encoding='utf-8'))
fen   = rd(os.path.join(HERE, 'vendor', 'fengari-web.js')).replace('</script', '<\\/script')
lic   = rd(os.path.join(HERE, 'vendor', 'FENGARI-LICENSE')).strip()

tpl = rd(os.path.join(HERE, 'emu.tpl.html'))
out = (tpl.replace('/*FONT*/', font + ';')
          .replace('/*SIGNS*/', 'const SIGNS = ' + json.dumps(signs, separators=(',', ':')) + ';\nconst AR_ROWS = ' + json.dumps(ar) + ';')
          .replace('/*LUA_SRC*/', js(lua))
          .replace('/*WORKLET*/', js(rd(os.path.join(HERE, 'softcut_worklet.js'))))
          .replace('/*FENGARI*/', '/* fengari-web 0.1.4 (https://github.com/fengari-lua/fengari-web)\n' + lic + '\n*/\n' + fen))
dst = os.path.join(ROOT, 'TEAMMATE.POTO.html')
open(dst, 'w', encoding='utf-8', newline='\n').write(out)
print(len(out.encode('utf-8')), 'octets ->', dst)
