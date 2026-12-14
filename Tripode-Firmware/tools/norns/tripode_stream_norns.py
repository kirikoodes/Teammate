#!/usr/bin/env python3
"""
TRIPODE STREAM (norns) — le son de TEAMMATE, en direct, sur les 3 membranes de l'As-Simt.

Tourne sur le norns, à côté de TEAMMATE. Écoute la sortie audio du norns (ce qui part vers
les haut-parleurs : corpus, POtO, 8OS, moteur...), la découpe en 3 bandes et l'envoie au Tripode
en continu (mode STREAM, UDP 49150) :
    graves  (< 150 Hz)        -> membrane 1
    médiums (150 - 600 Hz)    -> membrane 2
    aigus   (600 - 2000 Hz)   -> membrane 3
Chaque bande garde sa forme d'onde (ramenée à 8 kHz) : la membrane vibre avec le son, plus
ou moins grave selon ce que joue le corpus. Le niveau s'adapte tout seul (gain automatique)
et les membranes se taisent quand TEAMMATE se tait.

STÉRÉO -> CAPTEURS (par défaut) : la gauche et la droite du norns sont traitées séparément.
Les capteurs, rangés de gauche à droite (capteurs.txt), reçoivent chacun le mélange qui
correspond à leur place : 1er = gauche, dernier = droite, ceux du milieu = entre les deux.
Tout panoramique de TEAMMATE (SPAT, PERU, 8OS...) se sent donc d'un capteur à l'autre ;
un son au centre fait vibrer tout le monde pareil. `--mono` ou OSC `/stream/stereo 0` = ancien
comportement (même signal partout).

ARCHITECTURE (2 processus, pour ne JAMAIS se figer) :
  - processus de CAPTURE (`--capture`, lancé automatiquement) = client JACK minimal : son
    callback copie l'audio dans une file, un thread l'écrit sur stdout (float32 stéréo entrelacé). Son thread
    principal dort -> le callback obtient toujours le verrou Python (GIL) à temps -> pas de XRun,
    pas de client "zombie". Il gère aussi la reconnexion auto des ports.
  - processus PRINCIPAL = filtres 3 bandes + UDP. Il n'importe PAS jack : il ne peut donc jamais
    rester coincé dans un appel JACK. Si la capture se tait 2 s, se fige ou meurt, il la tue et
    la relance tout seul.
  (Avant : un seul processus. Le calcul des bandes en Python monopolisait le GIL, le callback
  JACK ratait son échéance -> JACK le mettait en zombie, puis la boucle restait bloquée dans
  get_all_connections() -> stream figé des heures sans relance.)

Dépendances (une seule fois, sur le norns) :
    sudo apt-get install -y python3-numpy python3-cffi
    pip3 install --user JACK-Client

SPAT//TRIPODES (interface web) : http://<ip-du-norns>:8077 depuis un téléphone ou le PC.
Une carte ou l'on place les tripodes et ou l'on promene le son (source G = gauche du norns,
source D = droite, ou les deux liees) : chaque tripode recoit le son selon sa distance aux
sources (rayon reglable), + mouvements auto (orbite, errance), gain/muet/solo par tripode.
Scene memorisee dans scene.json (relue au demarrage). Modes : SCENE / CLASSIQUE / UNISSON.

Lancer :
    python3 tripode_stream_norns.py --ip 192.168.1.255      (diffusion = tous les capteurs)
Options :
    --gain 1.0          intensité globale (0.2 .. 5)
    --source auto       ports JACK écoutés (auto = ce qui va vers system:playback)
    --mono              même signal sur tous les capteurs (pas de stéréo)
"""
import argparse
import json
import math
import os
import queue
import select
import socket
import struct
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

RATE = 8000
FRAMES_PER_PACKET = 256
PORT = 49150
NOTE_PORT = 49141        # port commandes/OSC des capteurs : les notes de TEAMMATE y sont relayees (glyphes)
PEER_TIMEOUT = 4.0       # s sans accuse -> le capteur est considere parti
HERE = os.path.dirname(os.path.abspath(__file__))
ORDER_FILE = os.path.join(HERE, 'capteurs.txt')
SCENE_FILE = os.path.join(HERE, 'scene.json')    # scene de spatialisation (positions, sources, reglages)
UI_FILE = os.path.join(HERE, 'spat_ui.html')     # interface web SPAT//TRIPODES
PROBE_EVERY = 4          # en mode direct : 1 paquet-sonde vide en diffusion tous les 4 paquets (decouverte)
TARGET_FILL = 2000
PEAK_FLOOR = 0.004       # plancher du niveau de reference : plus bas = plus sensible aux sources faibles (corpus discret)
MAX_SUM = 380            # anti-brownout : plafond de la somme des 3 niveaux (jamais les 3 membranes a fond ensemble) ; 765 = aucun plafond
CAPTURE_TIMEOUT = 2.0    # s sans audio de la capture -> on la relance
FROZEN_TIMEOUT = 4.0     # s de signal identique a l'octet pres -> on relance la capture


def log(msg):
    print(msg, file=sys.stderr, flush=True)


class OnePole:
    """filtre passe-bas à un pôle ; le passe-haut s'obtient par x - lp(x)"""

    def __init__(self, fc, sr):
        self.a = math.exp(-2 * math.pi * fc / sr)
        self.z = 0.0

    def run(self, x):
        a, z = self.a, self.z
        b = 1.0 - a
        out = []
        ap = out.append
        for v in x:
            z = b * v + a * z
            ap(z)
        self.z = z
        return out


class Peak:
    """niveau de référence COMMUN aux 3 bandes (gain automatique) : une basse forte
    ne fait pas vibrer les aigus, et inversement"""

    def __init__(self, sr):
        self.value = 1e-3
        self.decay = math.exp(-1 / (4.0 * sr))


class Band:
    """bande -> niveau de pilotage 0..255, unipolaire, avec suiveur d'enveloppe"""

    def __init__(self, sr, peak):
        self.att = math.exp(-1 / (0.004 * sr))
        self.rel = math.exp(-1 / (0.12 * sr))
        self.env = 0.0
        self.peak = peak

    def drive(self, x, gain, gate):
        out = bytearray(len(x))
        env, peak = self.env, self.peak.value
        att, rel, pd = self.att, self.rel, self.peak.decay
        for i, v in enumerate(x):
            a = v if v >= 0 else -v
            k = att if a > env else rel
            env = k * env + (1 - k) * a
            peak = max(env, peak * pd, PEAK_FLOOR)   # plancher : le silence ne peut plus etre normalise vers le haut
            if env < gate:                           # porte de bruit ABSOLUE (vrai niveau) : silence = membrane au repos
                continue
            lvl = env / peak * gain
            if lvl < 0.03:
                continue
            lvl = 1.0 if lvl > 1.0 else lvl
            s = v / env if env > 1e-6 else 0.0
            s = -1.0 if s < -1.0 else (1.0 if s > 1.0 else s)
            out[i] = int(255 * lvl * (0.5 + 0.5 * s))
        self.env, self.peak.value = env, peak
        return out


def hp(f, x):
    """passe-haut 1 pôle à partir d'un OnePole : x - lp(x)"""
    return [v - l for v, l in zip(x, f.run(x))]


class BandFilters:
    """filtres 3 bandes d'UN canal -> 3 signaux numpy
    graves = LP150² ; médiums = HP150² puis LP600² ; aigus = HP600² puis LP2000²"""

    def __init__(self):
        self.f_low = (OnePole(150, RATE), OnePole(150, RATE))
        self.f_mid = (OnePole(150, RATE), OnePole(150, RATE), OnePole(600, RATE), OnePole(600, RATE))
        self.f_high = (OnePole(600, RATE), OnePole(600, RATE), OnePole(2000, RATE), OnePole(2000, RATE))

    def run(self, x):
        fl, fm, fh = self.f_low, self.f_mid, self.f_high
        low = fl[1].run(fl[0].run(x))
        mid = fm[3].run(fm[2].run(hp(fm[1], hp(fm[0], x))))
        high = fh[3].run(fh[2].run(hp(fh[1], hp(fh[0], x))))
        return [np.asarray(low, dtype=np.float32), np.asarray(mid, dtype=np.float32), np.asarray(high, dtype=np.float32)]


class StereoBands:
    """gauche + droite -> (n, 6) niveaux 0..255 : 3 bandes cote gauche | 3 bandes cote droit.
    Le NIVEAU (gain auto, porte, anti-brownout) est calcule une fois sur le melange G+D, comme
    en mono. La STEREO vient ensuite : pour chaque bande, la part gauche/droite mesuree sur le
    son d'origine (avant toute saturation). Ainsi une voix a 70 % a droite reste a 70 % a
    droite meme quand le gain auto sature ; un son au centre = les deux cotes identiques."""

    SMOOTH_S = 0.03          # lissage de la balance par bande (s)

    def __init__(self):
        self.fil = (BandFilters(), BandFilters())
        self.bands = [Band(RATE, None) for _ in range(3)]
        self.peak = Peak(RATE)
        for b in self.bands:
            b.peak = self.peak
        self.e = np.zeros((2, 3))  # energie lissee par cote et par bande

    def run(self, xl, xr, gain, gate, stereo):
        sl = self.fil[0].run(xl)
        if stereo:
            sr = self.fil[1].run(xr)
            mono = [(a + b) * 0.5 for a, b in zip(sl, sr)]
        else:
            sr, mono = sl, sl
        d = [np.frombuffer(bytes(b.drive(sig.tolist(), gain, gate)), dtype=np.uint8) for b, sig in zip(self.bands, mono)]
        arr = np.stack(d, axis=1).astype(np.float32)          # (n, 3)
        s = arr.sum(axis=1)
        over = s > MAX_SUM
        if over.any():
            arr[over] *= (MAX_SUM / s[over])[:, None]         # anti-brownout
        if not stereo:
            out = arr.astype(np.uint8)
            return np.concatenate([out, out], axis=1)
        k = math.exp(-len(xl) / (self.SMOOTH_S * RATE))
        for j in range(3):
            self.e[0, j] = k * self.e[0, j] + (1 - k) * float(np.sqrt(np.mean(sl[j] * sl[j])))
            self.e[1, j] = k * self.e[1, j] + (1 - k) * float(np.sqrt(np.mean(sr[j] * sr[j])))
        m = np.maximum(self.e.max(axis=0), 1e-9)               # cote le plus fort = 1.0
        wl, wr = self.e[0] / m, self.e[1] / m
        return np.concatenate([(arr * wl).astype(np.uint8), (arr * wr).astype(np.uint8)], axis=1)


def place_of(i, n):
    """place du capteur i (sur n, ranges gauche -> droite) : 0 = gauche, 1 = droite"""
    return i / (n - 1) if n > 1 else 0.5


def mix_lr(chunk6, p, g=1.0):
    """chunk6 : uint8 (n, 6) = 3 bandes gauche | 3 bandes droite -> uint8 (n, 3) pour un
    capteur a la place p (0 = gauche, 1 = droite), pondere par son gain g"""
    if p <= 0.0 and g >= 0.999:
        return chunk6[:, :3]
    if p >= 1.0 and g >= 0.999:
        return chunk6[:, 3:]
    m = chunk6[:, :3].astype(np.float32) * ((1.0 - p) * g) + chunk6[:, 3:].astype(np.float32) * (p * g)
    return np.minimum(m, 255).astype(np.uint8)


def mix_w(chunk6, wl, wr):
    """chunk6 (n, 6) -> (n, 3) : wl x gauche + wr x droite, normalise pour ne jamais saturer
    quand un capteur est proche des deux sources (wl + wr > 1)"""
    k = max(1.0, wl + wr)
    if wl <= 0.0 and wr <= 0.0:
        return np.zeros((len(chunk6), 3), dtype=np.uint8)
    m = chunk6[:, :3].astype(np.float32) * (wl / k) + chunk6[:, 3:].astype(np.float32) * (wr / k)
    return np.minimum(m, 255).astype(np.uint8)


def _clamp01(v):
    return max(0.0, min(1.0, float(v)))


class Scene:
    """scene de spatialisation pilotee par l'interface web (et l'OSC /stream/src...).
    Coordonnees 0..1 (x vers la droite, y vers le bas). Partagee entre le thread web et la
    boucle audio : chaque acces passe par self.lock (operations tres courtes)."""

    MODES = ('scene', 'classique', 'unisson')
    MOTIONS = ('fixe', 'orbite', 'errance')

    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        self.d = {'mode': 'classique', 'radius': 0.45, 'link': False,
                  'src': {'G': [0.22, 0.5], 'D': [0.78, 0.5]},
                  'motion': {'type': 'fixe', 'period': 16.0},
                  'sensors': {}}          # mac -> {x, y, gain, mute, solo}
        self.dirty = 0.0                  # instant de la derniere modif non sauvee (0 = rien)
        self.snap = b'{}'                 # dernier etat pour l'interface (JSON pret a servir)
        self.src_now = {'G': list(self.d['src']['G']), 'D': list(self.d['src']['D'])}
        try:
            with open(path, encoding='utf-8') as f:
                saved = json.load(f)
            for k in ('mode', 'radius', 'link', 'src', 'motion', 'sensors'):
                if k in saved:
                    self.d[k] = saved[k]
            if self.d['mode'] not in self.MODES:
                self.d['mode'] = 'classique'
            log(f'[scene] relue : {path} (mode {self.d["mode"]})')
        except (OSError, ValueError):
            pass

    # ---- etat
    def save_if_needed(self):
        """sauve scene.json 1 s apres la derniere modif (pas a chaque glissement de doigt)"""
        if not self.dirty or time.time() - self.dirty < 1.0:
            return
        with self.lock:
            data = json.dumps(self.d, indent=1)
            self.dirty = 0.0
        try:
            tmp = self.path + '.tmp'
            with open(tmp, 'w', encoding='utf-8') as f:
                f.write(data)
            os.replace(tmp, self.path)
        except OSError as e:
            log(f'\n[scene] sauvegarde impossible {e}')

    def _touch(self):
        self.dirty = time.time()

    def _sensor(self, key, idx, n):
        s = self.d['sensors'].get(key)
        if s is None:                     # nouveau tripode : pose sur un cercle, dans l'ordre (gauche -> droite)
            a = math.pi + math.pi * (idx + 0.5) / max(1, n) if n > 1 else math.pi * 1.5
            s = {'x': round(0.5 + 0.34 * math.cos(a), 3), 'y': round(0.5 + 0.34 * math.sin(a), 3),
                 'gain': 1.0, 'mute': False, 'solo': False}
            self.d['sensors'][key] = s
            self._touch()
        return s

    def is_scene(self):
        return self.d['mode'] == 'scene'

    def mode(self):
        return self.d['mode']

    # ---- sources (avec mouvement automatique)
    def sources(self, t):
        with self.lock:
            m = self.d['motion']
            typ, per = m.get('type', 'fixe'), max(1.0, float(m.get('period', 16.0)))
            g, dd = list(self.d['src']['G']), list(self.d['src']['D'])
            if typ == 'orbite':
                a = 2 * math.pi * t / per
                g = [0.5 + 0.33 * math.cos(a), 0.5 + 0.33 * math.sin(a)]
                dd = [0.5 - 0.33 * math.cos(a), 0.5 - 0.33 * math.sin(a)]
            elif typ == 'errance':        # marche lente et organique (somme de sinus non multiples)
                def wander(ph):
                    x = 0.5 + 0.36 * (0.62 * math.sin(2 * math.pi * t / per + ph) + 0.38 * math.sin(2 * math.pi * t / (per * 0.37) + 1.7 * ph))
                    y = 0.5 + 0.36 * (0.58 * math.sin(2 * math.pi * t / (per * 1.31) + 2.1 + ph) + 0.42 * math.sin(2 * math.pi * t / (per * 0.53) + 0.4 * ph))
                    return [_clamp01(x), _clamp01(y)]
                g, dd = wander(0.0), wander(2.6)
            if self.d['link']:
                dd = list(g)
            self.src_now = {'G': g, 'D': dd}
            return g, dd

    def weights(self, keys, g, dd):
        """poids (gauche, droite) de chaque tripode : 1 sur la source, 0 au-dela du rayon (cosinus)"""
        with self.lock:
            n = len(keys)
            ss = [self._sensor(k, i, n) for i, k in enumerate(keys)]
            solo = any(s.get('solo') for s in ss)
            r = max(0.05, float(self.d['radius']))
            out = []
            for s in ss:
                if s.get('mute') or (solo and not s.get('solo')):
                    out.append((0.0, 0.0))
                    continue

                def w(p):
                    dist = math.hypot(s['x'] - p[0], s['y'] - p[1]) / r
                    return 0.5 * (1.0 + math.cos(math.pi * dist)) if dist < 1.0 else 0.0
                gn = float(s.get('gain', 1.0))
                out.append((w(g) * gn, w(dd) * gn))
            return out

    # ---- commandes (interface web / OSC)
    def apply(self, p):
        with self.lock:
            if p.get('mode') in self.MODES:
                self.d['mode'] = p['mode']
            if 'radius' in p:
                self.d['radius'] = max(0.05, min(1.5, float(p['radius'])))
            if 'link' in p:
                self.d['link'] = bool(p['link'])
            if isinstance(p.get('src'), dict):
                for k, v in p['src'].items():
                    if k in ('G', 'D'):
                        self.d['src'][k] = [_clamp01(v[0]), _clamp01(v[1])]
                self.d['motion']['type'] = 'fixe'      # attraper une source = arreter son mouvement
                if self.d['mode'] != 'scene':
                    self.d['mode'] = 'scene'
            if isinstance(p.get('motion'), dict):
                m = p['motion']
                if m.get('type') in self.MOTIONS:
                    if m['type'] == 'fixe':            # fige les sources la ou elles sont
                        self.d['src'] = {k: [round(v[0], 4), round(v[1], 4)] for k, v in self.src_now.items()}
                    self.d['motion']['type'] = m['type']
                if 'period' in m:
                    self.d['motion']['period'] = max(1.0, min(300.0, float(m['period'])))
            if isinstance(p.get('sensor'), dict):
                q = p['sensor']
                s = self.d['sensors'].get(q.get('key'))
                if s is not None:
                    for k in ('x', 'y'):
                        if k in q:
                            s[k] = _clamp01(q[k])
                    if 'gain' in q:
                        s['gain'] = max(0.0, min(1.5, float(q['gain'])))
                    for k in ('mute', 'solo'):
                        if k in q:
                            s[k] = bool(q[k])
            if 'goto' in p:                            # envoie le son sur un tripode
                s = self.d['sensors'].get(p['goto'])
                if s is not None:
                    which = p.get('which', 'G')
                    for k in (('G', 'D') if which == 'both' or self.d['link'] else (which,)):
                        self.d['src'][k] = [s['x'], s['y']]
                    self.d['motion']['type'] = 'fixe'
                    self.d['mode'] = 'scene'
            if p.get('arrange'):                      # range les tripodes connectes en cercle
                keys = p.get('keys') or list(self.d['sensors'])
                n = len(keys)
                for i, k in enumerate(keys):
                    if k in self.d['sensors']:
                        a = math.pi + 2 * math.pi * i / max(1, n)
                        self.d['sensors'][k]['x'] = round(0.5 + 0.34 * math.cos(a), 3)
                        self.d['sensors'][k]['y'] = round(0.5 + 0.34 * math.sin(a), 3)
            if p.get('forget') in self.d['sensors']:  # oublie un tripode absent
                del self.d['sensors'][p['forget']]
            self._touch()

    def publish(self, live):
        """live : dict pret pour l'interface (capteurs connectes, niveaux...) -> JSON servi par /state"""
        with self.lock:
            st = {'mode': self.d['mode'], 'radius': self.d['radius'], 'link': self.d['link'],
                  'motion': self.d['motion'], 'src': self.src_now, 'src_fixed': self.d['src']}
            sensors = []
            conn = {c['key']: c for c in live.get('sensors', [])}
            for k, s in self.d['sensors'].items():
                c = conn.get(k, {})
                sensors.append({'key': k, 'name': c.get('name') or live.get('names', {}).get(k) or k[-5:].replace(':', ''),
                                'ip': c.get('ip'), 'on': bool(c), 'x': s['x'], 'y': s['y'],
                                'gain': s.get('gain', 1.0), 'mute': s.get('mute', False), 'solo': s.get('solo', False),
                                'w': c.get('w', [0, 0]), 'lv': c.get('lv', [0, 0, 0]), 'rank': c.get('rank', 99)})
            st['sensors'] = sensors
            for k in ('in', 'pps', 'buf', 'gain', 'stereo', 'ts'):
                st[k] = live.get(k)
        self.snap = json.dumps(st).encode()


def start_ui(port, scene):
    """petit serveur web (thread) : / = interface, /state = etat JSON, /set = commandes JSON"""
    class H(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def _send(self, code, body, ctype):
            self.send_response(code)
            self.send_header('Content-Type', ctype)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path.startswith('/state'):
                self._send(200, scene.snap, 'application/json')
            elif self.path in ('/', '/index.html') or self.path.startswith('/?'):
                try:
                    with open(UI_FILE, 'rb') as f:
                        self._send(200, f.read(), 'text/html; charset=utf-8')
                except OSError:
                    self._send(404, b'spat_ui.html introuvable', 'text/plain')
            else:
                self._send(404, b'', 'text/plain')

        def do_OPTIONS(self):
            self.send_response(204)
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Access-Control-Allow-Headers', 'Content-Type')
            self.end_headers()

        def do_POST(self):
            if not self.path.startswith('/set'):
                return self._send(404, b'', 'text/plain')
            try:
                n = int(self.headers.get('Content-Length', '0'))
                scene.apply(json.loads(self.rfile.read(n) or b'{}'))
                self._send(200, b'{"ok":1}', 'application/json')
            except Exception as e:
                self._send(400, json.dumps({'err': str(e)}).encode(), 'application/json')

    try:
        srv = ThreadingHTTPServer(('0.0.0.0', port), H)
    except OSError as e:
        log(f'[spat ui] port {port} indisponible : {e}')
        return
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    log(f'[spat ui] SPAT//TRIPODES sur http://<norns>:{port}')


def parse_ctl(data):
    """OSC -> (suffixe_adresse, [valeurs]) ; sinon None.
    Reconnait n'importe quelle adresse (gain/gate/pan/gains/autopan/unison...) avec
    0..N arguments float/int. Compat : datagramme texte '1.5' -> ('gain', [1.5])."""
    try:
        if data[:1] != b'/':
            return ('gain', [float(data.split()[0])])
        nul = data.index(b'\x00')
        addr = data[:nul].decode('ascii', 'ignore')
        i = (nul + 4) & ~3
        te = data.index(b'\x00', i)
        tag = data[i:te]                 # ex. b',fff'
        p = (te + 4) & ~3
        vals = []
        for t in tag[1:]:                # saute le ',' initial
            c = chr(t)
            if c == 'f':
                vals.append(struct.unpack('>f', data[p:p + 4])[0]); p += 4
            elif c == 'i':
                vals.append(float(struct.unpack('>i', data[p:p + 4])[0])); p += 4
            else:
                break
        if not vals:
            return None
        return (addr.rsplit('/', 1)[-1].lower(), vals)
    except Exception:
        return None


def arp_mac(ip):
    """MAC d'une IP du reseau local, lue dans la table ARP du norns (None si inconnue)"""
    try:
        with open('/proc/net/arp') as f:
            for line in f.readlines()[1:]:
                c = line.split()
                if len(c) >= 4 and c[0] == ip and c[3] != '00:00:00:00:00:00':
                    return c[3].lower()
    except OSError:
        pass
    return None


class SensorOrder:
    """ordre des capteurs (gauche -> droite) fixe par leur MAC, qui ne change jamais.
    Fichier capteurs.txt : une ligne par capteur, '<MAC> [nom]', dans l'ordre ; '#' = commentaire.
    Relu automatiquement quand il change. Capteur absent du fichier -> apres les autres, trie par MAC."""

    def __init__(self, path):
        self.path = path
        self.mtime = None
        self.rank = {}
        self.names = {}
        self.macs = {}           # ip -> mac (cache)

    def reload(self):
        try:
            mt = os.path.getmtime(self.path)
        except OSError:
            mt = None
        if mt == self.mtime:
            return
        self.mtime = mt
        self.rank, self.names = {}, {}
        if mt is None:
            return
        try:
            with open(self.path, encoding='utf-8') as f:
                for line in f:
                    line = line.split('#', 1)[0].strip()
                    if not line:
                        continue
                    c = line.split(None, 1)
                    mac = c[0].lower().replace('-', ':')
                    if mac not in self.rank:
                        self.rank[mac] = len(self.rank)
                        self.names[mac] = c[1].strip() if len(c) > 1 else mac[-5:].replace(':', '')
            log(f'\n[ordre capteurs] {len(self.rank)} lu(s) dans {self.path}')
        except OSError as e:
            log(f'\n[ordre capteurs] lecture impossible {e}')

    def mac(self, ip):
        m = self.macs.get(ip)
        if m is None:
            m = arp_mac(ip)
            if m is not None:
                self.macs[ip] = m
                log(f'\n[capteur] {ip} = {m}' + (f' ({self.names[m]})' if m in self.names else ' (absent de capteurs.txt)'))
        return m

    def key(self, ip):
        m = self.mac(ip)
        r = self.rank.get(m, len(self.rank)) if m else len(self.rank) + 1
        try:
            ipk = tuple(int(v) for v in ip.split('.'))
        except ValueError:
            ipk = (999,)
        return (r, m or '~', ipk)

    def label(self, ip):
        m = self.macs.get(ip)
        if m is None:
            return '.' + ip.rsplit('.', 1)[-1]
        return self.names.get(m, m[-5:].replace(':', ''))

    def forget(self, ip):
        self.macs.pop(ip, None)   # l'IP pourra etre reprise par un autre appareil


def pan_to_gains(p, n):
    """position p (0..1) -> gain par appareil, en crossfade EGAL-PUISSANCE.
    0 = tout sur le 1er capteur, 1 = tout sur le dernier, intermediaire = glisse.
    Generalise a n capteurs alignes (poids triangulaire + normalisation L2)."""
    if n <= 1:
        return [1.0] * n
    pos = max(0.0, min(1.0, p)) * (n - 1)
    w = [max(0.0, 1.0 - abs(pos - i)) for i in range(n)]
    s = math.sqrt(sum(x * x for x in w)) or 1.0
    return [x / s for x in w]


# ---------------------------------------------------------------------------
# processus de CAPTURE : client JACK minimal -> stdout (float32 stereo entrelace)
# ---------------------------------------------------------------------------
def capture_main(source):
    import jack
    sys.setswitchinterval(0.0005)            # rend le GIL tres vite au callback temps-reel

    client = jack.Client('tripode_stream', no_start_server=True)
    ins = [client.inports.register('in_1'), client.inports.register('in_2')]
    q = queue.Queue(maxsize=256)

    @client.set_process_callback
    def process(frames):                     # le strict minimum : copier et rendre la main
        try:
            q.put_nowait((ins[0].get_array().copy(), ins[1].get_array().copy()))
        except queue.Full:
            pass

    @client.set_shutdown_callback
    def shutdown(status, reason):
        os._exit(3)                          # JACK nous lache -> le processus principal relance

    client.activate()
    out = sys.stdout.buffer
    out.write(struct.pack('<I', int(client.samplerate)))
    out.flush()

    srcs = []
    if source == 'auto':
        for play in ('system:playback_1', 'system:playback_2'):
            try:
                srcs.append([p.name for p in client.get_all_connections(play)])
            except jack.JackError:
                srcs.append([])
        if not any(srcs):
            srcs = [['crone:output_1'], ['crone:output_2']]
    else:
        names = source.split(',')
        srcs = [[names[0]], [names[-1]]]
    for k in range(2):
        for name in srcs[k]:
            try:
                client.connect(name, ins[k])
            except jack.JackError as e:
                log(f'[capture] connexion impossible {name} {e}')
    log(f'[capture] écoute {srcs}')

    def writer():
        try:
            while True:
                l, r = q.get()
                out.write(np.stack([l, r], axis=1).astype(np.float32).tobytes())   # G,D,G,D...
                out.flush()
        except (BrokenPipeError, OSError):
            os._exit(0)                      # le processus principal est parti

    threading.Thread(target=writer, daemon=True).start()

    # thread principal : dort (laisse le GIL libre) et rebranche l'entree si le lien JACK
    # a saute (charger un son sur le norns reinitialise le moteur audio). Si cet appel JACK
    # se bloque, l'audio s'arrete -> le processus principal nous tue et nous relance.
    while True:
        time.sleep(1.5)
        for k in range(2):
            try:
                if not client.get_all_connections(ins[k]):
                    for nm in srcs[k]:
                        try:
                            client.connect(nm, ins[k])
                        except jack.JackError:
                            pass
            except jack.JackError:
                pass


class Capture:
    """pilote le processus de capture (le lance, lit son flux, le tue)"""

    def __init__(self, source):
        self.source = source
        self.p = None
        self.fd = None
        self.sr = None

    def start(self):
        self.stop()
        self.p = subprocess.Popen(
            [sys.executable, '-u', os.path.abspath(__file__), '--capture', '--source', self.source],
            stdout=subprocess.PIPE, stdin=subprocess.DEVNULL)
        self.fd = self.p.stdout.fileno()
        os.set_blocking(self.fd, False)
        hdr = b''
        t = time.time()
        while len(hdr) < 4 and time.time() - t < 6.0:
            r, _, _ = select.select([self.fd], [], [], 0.5)
            if r:
                try:
                    c = os.read(self.fd, 4 - len(hdr))
                except BlockingIOError:
                    continue
                if not c:
                    break
                hdr += c
        if len(hdr) < 4:
            self.stop()
            return False
        self.sr = struct.unpack('<I', hdr)[0]
        return True

    def stop(self):
        if self.p is not None:
            try:
                self.p.kill()
            except Exception:
                pass
            try:
                self.p.wait(timeout=2)
            except Exception:
                pass
        self.p = None
        self.fd = None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--ip', default='192.168.1.255', help='IP de l\'As-Simt ; plusieurs separees par des virgules ; .255 = diffusion')
    ap.add_argument('--gain', type=float, default=1.0)
    ap.add_argument('--source', default='auto')
    ap.add_argument('--ctl-port', type=int, default=10113)   # ecoute gain/seuil a chaud (OSC depuis TEAMMATE)
    ap.add_argument('--gate', type=float, default=0.012)     # porte de bruit absolue : en-dessous = membrane au repos
    ap.add_argument('--autopan', type=float, default=0.0)    # >0 : balaie le son entre capteurs, periode en secondes (0 = unisson/OSC)
    ap.add_argument('--mono', action='store_true', help='meme signal sur tous les capteurs (pas de stereo)')
    ap.add_argument('--ui-port', type=int, default=8077, help='interface web SPAT//TRIPODES (0 = aucune)')
    ap.add_argument('--quiet', action='store_true')
    ap.add_argument('--capture', action='store_true', help=argparse.SUPPRESS)   # usage interne
    a = ap.parse_args()

    if a.capture:
        capture_main(a.source)
        return

    TARGETS = [ip.strip() for ip in a.ip.split(',') if ip.strip()]
    # DECOUVERTE AUTO (--ip ...255) : chaque capteur repond a nos paquets par un accuse 'HA'
    # depuis SA propre IP -> on apprend qui est la, sans IP fixe. Des qu'au moins un capteur
    # a repondu, chacun recoit son PROPRE flux en direct (unicast) avec son propre gain : la
    # spatialisation agit enfin capteur par capteur. Pour decouvrir les nouveaux venus, un petit
    # paquet VIDE (0 trame) part en diffusion tous les PROBE_EVERY paquets : le firmware le
    # compte (donc y repond) sans rien jouer. Plus aucun capteur ne repond -> retour diffusion.
    # Ordre des capteurs (gauche -> droite) = fixe par leur MAC (capteurs.txt), pas par leur IP.
    DISCOVER = any(t.endswith('.255') for t in TARGETS)
    peers = {}                    # ip -> instant du dernier accuse
    order = SensorOrder(ORDER_FILE)
    spat_mode = 'unison'          # unison | pan | gains
    pan_p = 0.5
    gains_list = []
    autopan = max(0.0, a.autopan)
    stereo = not a.mono           # gauche/droite du norns -> capteurs selon leur place
    t0 = time.time()
    scene = Scene(SCENE_FILE)     # spatialisation libre (interface web)
    if a.ui_port:
        start_ui(a.ui_port, scene)
    dev_lv = {}                   # ip -> niveau envoye (3 bandes), pour l'interface
    dev_w = {}                    # ip -> (poids gauche, poids droite) en mode scene
    t_pub = 0.0

    def destinations():
        """cibles du son : capteurs decouverts (direct) ; None = diffusion (personne connu)"""
        if not DISCOVER:
            return list(TARGETS)
        now = time.time()
        for ip in [ip for ip, t in peers.items() if now - t > PEER_TIMEOUT]:
            del peers[ip]
            order.forget(ip)
            log(f'\n[capteur parti] {ip}')
        order.reload()
        return sorted(peers, key=order.key) or None

    def gains_for(n):
        if autopan > 0.0:                                # balayage automatique sinusoidal
            p = 0.5 + 0.5 * math.sin(2 * math.pi * (time.time() - t0) / autopan)
            return pan_to_gains(p, n)
        if spat_mode == 'pan':
            return pan_to_gains(pan_p, n)
        if spat_mode == 'gains':
            return [gains_list[i] if i < len(gains_list) else 1.0 for i in range(n)]
        return [1.0] * n

    cap = Capture(a.source)

    def open_capture():
        while not cap.start():
            log('[capture] JACK pas pret, nouvel essai dans 2 s')
            time.sleep(2)
        return max(1, int(round(cap.sr / RATE)))

    decim = open_capture()
    print(f'Écoute ({a.source})  ->  As-Simt {a.ip}:{PORT}  ({cap.sr} Hz -> {RATE} Hz)', flush=True)

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)   # permet --ip ...255 (diffusion = tous les capteurs, sans IP fixe)
    sock.setblocking(False)

    # socket de controle : TEAMMATE envoie le gain a chaud (page HAPTIC STREAM)
    ctl = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    ctl.setblocking(False)
    try:
        ctl.bind(('0.0.0.0', a.ctl_port))
    except OSError as e:
        log(f'ctl bind impossible {e}')
    gain = a.gain
    gate = a.gate

    # 3 bandes a 8 kHz, niveau calcule sur G+D, puis balance gauche/droite par bande
    sb = StereoBands()

    raw = b''
    pending = np.zeros((0, 2), dtype=np.float32)
    out_buf = np.zeros((0, 6), dtype=np.uint8)      # 3 bandes gauche | 3 bandes droite
    seq = 0
    fill = None
    last_ack_t = 0.0
    sent = 0
    last_lv = np.zeros(3, dtype=np.uint8)
    lr_sum = [0.0, 0.0]      # energie envoyee gauche / droite depuis le dernier affichage
    dev_gain = [1.0]
    t_print = 0
    last_sig = None          # watchdog anti-gel : signature du signal d'entree a l'iteration precedente
    last_change = time.time()

    def restart(why):
        nonlocal decim, raw, pending, last_sig, last_change, fill
        log(f'\n[relance capture {time.strftime("%H:%M:%S")}] {why}')
        decim = open_capture()
        fill = None
        raw = b''
        pending = np.zeros((0, 2), dtype=np.float32)
        last_sig = None
        last_change = time.time()

    while True:
        r, _, _ = select.select([cap.fd], [], [], CAPTURE_TIMEOUT)
        if not r:
            restart(f'aucun audio depuis {CAPTURE_TIMEOUT:.0f} s')
            continue
        try:
            chunk = os.read(cap.fd, 65536)
        except BlockingIOError:
            continue
        if not chunk:
            restart('processus de capture termine')
            continue
        raw += chunk
        n8 = (len(raw) // 8) * 8                            # 1 trame = gauche + droite (2 x float32)
        if n8 == 0:
            continue
        st = np.frombuffer(raw[:n8], dtype=np.float32).reshape(-1, 2)
        raw = raw[n8:]

        pending = np.concatenate([pending, st])
        n = (len(pending) // decim) * decim
        if n == 0:
            continue
        xs = pending[:n].reshape(-1, decim, 2).mean(axis=1)  # 48 kHz -> 8 kHz (moyenne = anti-repliement simple)
        pending = pending[n:]
        x = xs.mean(axis=1)                                   # mono (watchdog + niveau affiche)

        # WATCHDOG ANTI-GEL : de l'audio vivant (meme un silence : bruit de fond) ne donne
        # jamais deux signatures identiques de suite. Fige > 4 s -> capture relancee.
        now0 = time.time()
        sig = float(np.abs(x).sum())
        if sig != last_sig:
            last_sig = sig
            last_change = now0
        elif now0 - last_change > FROZEN_TIMEOUT:
            restart(f'entree JACK figee > {FROZEN_TIMEOUT:.0f} s')
            continue

        # gain / seuil a chaud depuis TEAMMATE (OSC /tstream/gain, /tstream/gate)
        try:
            while True:
                cd, _ = ctl.recvfrom(256)
                pr = parse_ctl(cd)
                if pr is None:
                    continue
                k, vals = pr
                if k == 'note':                          # /tripode/note de TEAMMATE -> relaye tel quel aux capteurs
                    for ip in TARGETS:                   # (port commandes 49141, diffusion OK) : glyphe a l'ecran
                        try:
                            sock.sendto(cd, (ip, NOTE_PORT))
                        except OSError:
                            pass
                elif k == 'gain':
                    gain = max(0.0, min(5.0, vals[0]))
                elif k == 'gate':
                    gate = max(0.0, min(0.2, vals[0]))
                elif k == 'pan':                         # /stream/pan 0..1 : glisse le son entre capteurs
                    autopan = 0.0
                    spat_mode, pan_p = 'pan', max(0.0, min(1.0, vals[0]))
                    scene.apply({'mode': 'classique'})
                elif k == 'gains':                       # /stream/gains g0 g1 ... : gain explicite par capteur
                    autopan = 0.0
                    spat_mode, gains_list = 'gains', [max(0.0, min(1.5, v)) for v in vals]
                    scene.apply({'mode': 'classique'})
                elif k == 'autopan':                     # /stream/autopan <secondes> (0 = stop)
                    autopan = max(0.0, vals[0])
                    scene.apply({'mode': 'classique'})
                elif k == 'unison':                      # /stream/unison : tous a fond
                    autopan = 0.0
                    spat_mode = 'unison'
                    scene.apply({'mode': 'classique'})
                elif k in ('src', 'srcg', 'srcd') and len(vals) >= 2:   # /stream/src x y (0..1) : place le son sur la carte
                    if k == 'src':
                        scene.apply({'src': {'G': vals[:2], 'D': vals[:2]}, 'link': True})
                    else:
                        scene.apply({'src': {k[-1].upper(): vals[:2]}})
                elif k == 'scene':                       # /stream/scene 1 : mode carte ; 0 : classique
                    scene.apply({'mode': 'scene' if vals[0] >= 0.5 else 'classique'})
                elif k == 'stereo':                      # /stream/stereo 1|0 : gauche/droite du norns -> capteurs
                    stereo = vals[0] >= 0.5
                    log(f'\n[stereo] {"oui" if stereo else "non (mono)"}')
        except (BlockingIOError, OSError):
            pass

        if stereo:
            f6 = sb.run(xs[:, 0].tolist(), xs[:, 1].tolist(), gain, gate, True)
        else:                                            # mono : meme signal des deux cotes
            f6 = sb.run(x.tolist(), None, gain, gate, False)
        out_buf = np.concatenate([out_buf, f6])

        # NB : le recalage sur le tampon du Tripode se fait UNE FOIS PAR PAQUET ENVOYE (plus bas).
        # Avant, il retirait 32 trames a CHAQUE lecture : une lecture n'en apporte que ~21 (une
        # periode JACK) -> des que le dernier accuse disait "tampon trop plein", out_buf ne pouvait
        # plus atteindre 256 -> plus aucun envoi -> plus d'accuse -> valeur jamais mise a jour ->
        # stream coupe pour toujours, sans plantage (le "ca s'arrete d'un coup").

        while len(out_buf) >= FRAMES_PER_PACKET:
            chunk6 = out_buf[:FRAMES_PER_PACKET]
            out_buf = out_buf[FRAMES_PER_PACKET:]
            dests = destinations()
            if DISCOVER and dests and seq % PROBE_EVERY == 0:
                probe = b'HS' + bytes([1, 3]) + struct.pack('<HH', seq & 0xFFFF, 0)   # sonde : 0 trame
                for ip in TARGETS:
                    try:
                        sock.sendto(probe, (ip, PORT))
                    except OSError:
                        pass
                seq += 1
            hdr = b'HS' + bytes([1, 3]) + struct.pack('<HH', seq & 0xFFFF, FRAMES_PER_PACKET)
            wts = None
            if dests is None:                             # personne de connu : diffusion, unisson, mélange G+D
                dests, dev_gain = list(TARGETS), [1.0] * len(TARGETS)
                places = [0.5] * len(dests)
            elif scene.is_scene():                        # SPAT//TRIPODES : poids gauche/droite selon la carte
                sg, sd = scene.sources(time.time() - t0)
                wts = scene.weights([order.mac(ip) or ip for ip in dests], sg, sd)
            else:
                nd = len(dests)
                if scene.mode() == 'unisson':
                    dev_gain, places = [1.0] * nd, [0.5] * nd
                else:
                    dev_gain = gains_for(nd)
                    places = [place_of(i, nd) if stereo else 0.5 for i in range(nd)]
            lr_sum[0] += float(chunk6[:, :3].sum())
            lr_sum[1] += float(chunk6[:, 3:].sum())
            for i, ip in enumerate(dests):               # place G/D + gain de CHAQUE capteur (spatialisation)
                if wts is not None:
                    wl, wr = wts[i]
                    arr = mix_w(chunk6, wl, wr)
                    dev_w[ip] = (wl, wr)
                else:
                    arr = mix_lr(chunk6, places[i], dev_gain[i])
                    dev_w[ip] = ((1.0 - places[i]) * dev_gain[i], places[i] * dev_gain[i])
                lv = arr.max(axis=0).astype(np.float32)
                old = dev_lv.get(ip)
                dev_lv[ip] = lv if old is None else np.maximum(lv, old * 0.8)
                try:
                    sock.sendto(hdr + arr.tobytes(), (ip, PORT))
                except OSError:
                    pass
            seq += 1
            # resync sur le capteur LE PLUS REMPLI (max des accuses des N cibles) :
            # avec plusieurs capteurs, leurs horloges different -> se caler sur le plus
            # plein evite que l'un deborde (le tampon qui s'emballe fige tout le monde).
            seen = None
            try:
                while True:
                    data, addr = sock.recvfrom(64)
                    if data[:2] == b'HA' and len(data) >= 8:
                        v = struct.unpack('<H', data[2:4])[0]
                        seen = v if seen is None else max(seen, v)
                        if DISCOVER:
                            if addr[0] not in peers:
                                log(f'\n[capteur trouve] {addr[0]}')
                            peers[addr[0]] = time.time()
            except (BlockingIOError, OSError):
                pass
            if seen is not None:
                fill = seen
                last_ack_t = time.time()
            sent += 1
            last_lv = np.maximum(chunk6[:, :3], chunk6[:, 3:]).max(axis=0)
            # recaler doucement sur le tampon du Tripode (horloges qui derivent), une fois par
            # paquet envoye, et seulement sur un accuse FRAIS (< 1 s)
            if fill is not None and time.time() - last_ack_t < 1.0:
                if fill > TARGET_FILL + 1200 and len(out_buf) > 32:
                    out_buf = out_buf[32:]
                elif fill < TARGET_FILL - 1200 and len(out_buf) > 0:
                    out_buf = np.concatenate([out_buf[:32], out_buf])

        # etat pour l'interface web (~12 fois/s) + sauvegarde differee de la scene
        if a.ui_port and time.time() - t_pub > 0.08:
            t_pub = time.time()
            if not scene.is_scene():
                scene.sources(time.time() - t0)
            dl = destinations() or []
            live_s = []
            for r_, ip in enumerate(dl):
                m = order.mac(ip)
                key = m or ip
                lv = dev_lv.get(ip)
                live_s.append({'key': key, 'ip': ip, 'name': order.names.get(m) if m else None, 'rank': r_,
                               'w': [round(v, 3) for v in dev_w.get(ip, (0.0, 0.0))],
                               'lv': [int(v) for v in lv] if lv is not None else [0, 0, 0]})
            with scene.lock:                             # tout tripode connecte existe dans la scene
                for r_, c in enumerate(live_s):
                    scene._sensor(c['key'], r_, len(live_s))
            fresh_ = fill is not None and time.time() - last_ack_t < 1.0
            scene.publish({'sensors': live_s, 'names': dict(order.names), 'in': round(float(np.max(np.abs(x))) if len(x) else 0.0, 4),
                           'buf': int(fill * 1000 // RATE) if fresh_ else None, 'gain': gain, 'stereo': stereo,
                           'ts': time.time()})
            scene.save_if_needed()

        # etat affiche a CHAQUE tour (meme sans envoi) : un journal fige = un vrai blocage
        if not a.quiet and time.time() - t_print > 0.25:
            dt = time.time() - t_print
            t_print = time.time()
            pps = sent / dt if dt > 0 else 0.0
            sent = 0
            rawlvl = float(np.max(np.abs(x))) if len(x) else 0.0   # niveau brut recu sur l'entree JACK
            bars = '  '.join(f'{i + 1}:{"#" * (int(last_lv[i]) // 26):<10s}' for i in range(3))
            fresh = fill is not None and time.time() - last_ack_t < 1.0
            f = f'{fill * 1000 // RATE:3d}ms' if fresh else ' -- '
            dl = destinations()
            if dl is None:
                sp = 'diffusion'
            else:
                if scene.is_scene():
                    sp = 'SCENE ' + ' '.join(f'{order.label(ip)}:{max(dev_w.get(ip, (0, 0))):.2f}' for ip in dl)
                else:
                    gl = gains_for(len(dl))
                    sp = ' '.join(f'{order.label(ip)}:{g:.2f}' for ip, g in zip(dl, gl))   # gain par capteur (dans l'ordre)
            ap_s = f' autopan {autopan:.0f}s' if autopan > 0 else ''
            tot = lr_sum[0] + lr_sum[1]
            if not stereo:
                lr = 'mono'
            elif tot > 0:                                 # balance G/D du son envoye : -1 tout a gauche, +1 tout a droite
                lr = f'G/D {(lr_sum[1] - lr_sum[0]) / tot:+.2f}'
            else:
                lr = 'G/D  --'
            lr_sum[0] = lr_sum[1] = 0.0
            print(f'\r{time.strftime("%H:%M:%S")} {bars} in {rawlvl:.4f} tampon {f} {pps:4.0f} paq/s gain {gain:.2f} {lr} spat[{sp}]{ap_s}', end='', flush=True)


if __name__ == '__main__':
    main()
