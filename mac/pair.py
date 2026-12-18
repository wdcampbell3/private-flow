#!/usr/bin/env python3
"""Pair the Mac app with the bridge running on this Mac. Does nothing if it's already paired.

The token goes straight into the app's config file (mode 600) and is never printed.
"""
import json
import os
from pathlib import Path
import sys
import urllib.request

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'bridge'))
from server import new_pairing_code  # noqa: E402

state = Path(os.environ.get('XDG_DATA_HOME') or Path.home() / '.local' / 'share') / 'private-flow'
config = Path.home() / 'Library' / 'Application Support' / 'Private Flow' / 'config.json'

try:
    endpoint = (state / 'endpoint').read_text().strip()
except OSError:
    sys.exit('The bridge has not started yet. Start it first, then run this again.')

def works(token):
    request = urllib.request.Request(endpoint + '/health', headers={'Authorization': 'Bearer ' + token})
    try:
        return urllib.request.urlopen(request, timeout=10).status == 200
    except OSError:
        return False

try:
    current = json.loads(config.read_text())
    if current.get('endpoint') == endpoint and works(current['token']):
        print('The Mac app is already paired with the bridge.')
        sys.exit(0)
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    pass

code = new_pairing_code(state)
request = urllib.request.Request(endpoint + '/pair', data=json.dumps({'code': code}).encode(),
                                 headers={'Content-Type': 'application/json'})
token = json.load(urllib.request.urlopen(request, timeout=10))['token']
config.parent.mkdir(parents=True, exist_ok=True)
with os.fdopen(os.open(config, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w') as file:
    json.dump({'endpoint': endpoint, 'token': token}, file)
os.chmod(config, 0o600)
print('Paired the Mac app with the bridge.')
