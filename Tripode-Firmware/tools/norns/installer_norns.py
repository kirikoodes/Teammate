#!/usr/bin/env python3
"""
Installe le stream TEAMMATE -> As-Simt sur le norns (une seule fois).

  python installer_norns.py                         norns et Tripode lus dans norns_host.json / tripode_ip.txt
  python installer_norns.py --norns 192.168.1.102 --tripode 192.168.1.104

Utilise ssh/scp de Windows. Le mot de passe du norns est demandé (par défaut : sleep).
Ce que ça fait sur le norns :
  - copie tripode_stream_norns.py dans /home/we/tripode/
  - installe numpy + JACK-Client (Python)
  - installe un service qui démarre le stream tout seul avec le norns
"""
import argparse
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(HERE)


def read_default(path, key=None, fallback=''):
    try:
        txt = open(path, encoding='utf-8').read().strip()
        return json.loads(txt)[key] if key else txt.split()[0]
    except Exception:
        return fallback


def run(cmd):
    print('>', ' '.join(cmd))
    r = subprocess.call(cmd)
    if r != 0:
        print('Échec (code %d).' % r)
        sys.exit(r)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--norns', default=read_default(os.path.join(TOOLS, '..', '..', 'norns_host.json'), 'host', '192.168.1.102'))
    ap.add_argument('--tripode', default=read_default(os.path.join(TOOLS, 'tripode_ip.txt'), None, '192.168.1.104'))
    a = ap.parse_args()
    host = 'we@' + a.norns
    print(f'norns {a.norns}  ->  Tripode {a.tripode}')
    print('Le mot de passe du norns est demandé (connexion, puis sudo).\n')

    svc = open(os.path.join(HERE, 'tripode-stream.service'), encoding='utf-8').read().replace('__TRIPODE_IP__', a.tripode)
    tmp = os.path.join(HERE, '_tripode-stream.service')
    open(tmp, 'w', encoding='utf-8', newline='\n').write(svc)

    opts = ['-o', 'StrictHostKeyChecking=accept-new']
    run(['scp'] + opts + [os.path.join(HERE, 'tripode_stream_norns.py'), tmp, host + ':/tmp/'])
    remote = ' && '.join([
        'mkdir -p /home/we/tripode',
        'mv /tmp/tripode_stream_norns.py /home/we/tripode/',
        'sudo apt-get install -y python3-numpy python3-cffi',
        '(pip3 install --user JACK-Client || pip3 install --user --break-system-packages JACK-Client)',
        'sudo mv /tmp/_tripode-stream.service /etc/systemd/system/tripode-stream.service',
        'sudo systemctl daemon-reload',
        'sudo systemctl enable --now tripode-stream',
        'sleep 12',
        'systemctl --no-pager --lines=8 status tripode-stream',
    ])
    run(['ssh', '-t'] + opts + [host, remote])
    os.remove(tmp)
    print('\nInstallé. Le stream démarre tout seul avec le norns.')
    print('Arrêter : ssh we@%s "sudo systemctl stop tripode-stream"' % a.norns)


if __name__ == '__main__':
    main()
