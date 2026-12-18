#!/usr/bin/env python3
"""Private, bounded Voxtype HTTP bridge. Bind only loopback or a Tailscale IP."""
import argparse
import hashlib
import hmac
import io
import ipaddress
import json
import os
import re
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from voxtype_settings import SettingsError
from engines import EngineError, make_engine

MAX_AUDIO = 16000 * 2 * 300 + 4096

# Mechanical formatting only: remove pause ellipses, never rewrite words or
# infer sentence boundaries. Preserve line breaks and punctuation outside them.
_PAUSE_ELLIPSES = re.compile(r"[ \t]*(?:\.{3,}|…)(?:[ \t]*(?:\.{3,}|…))*[ \t]*")

def clean_pause_ellipses(text):
    def replacement(match):
        left = text[match.start()-1] if match.start() else ""
        right = text[match.end()] if match.end() < len(text) else ""
        if not left or not right or left in "\r\n([{“" or right in "\r\n,.;:!?)]}”":
            return ""
        return " "
    return _PAUSE_ELLIPSES.sub(replacement, text)

# Text settings, from settings.json in the state folder (the Mac app's Settings
# window edits it). Read on every request so edits apply at once.
SETTINGS_DEFAULTS = {'words': [], 'remove_fillers': True, 'spoken_punctuation': True, 'spoken_emoji': True}

def load_settings(state_dir):
    path = Path(state_dir) / 'settings.json'
    settings = dict(SETTINGS_DEFAULTS)
    if path.exists():
        settings.update(json.loads(path.read_text()))
    return settings

# "um", "uh" and the like, with the commas around them. A filler that opens a
# sentence goes and the next word gets its capital letter.
_FILLER = re.compile(r'(,?)[ \t]*\b(?:um+|uh+|uhm+|erm+|hmm+)\b([.,!?]?)[ \t]*', re.IGNORECASE)

def remove_fillers(text):
    def replacement(match):
        before = match.string[:match.start()].rstrip()
        if not before or before[-1] in '.!?\n':
            return (' ' if before and not match.string[:match.start()].endswith('\n') else '') + '\0'
        return (match.group(2) if match.group(2) in '.!?' else '') + ' '
    text = _FILLER.sub(replacement, text)
    text = re.sub(r'\0+(\w?)', lambda match: match.group(1).upper(), text)
    text = re.sub(r'[ \t]+([.,!?])', r'\1', text)
    return re.sub(r'[ \t]{2,}', ' ', text).strip()

# Custom words keep their spelling: "north star" -> "NorthStar",
# "acme io" -> "Acme.io". All-lowercase words ("queue") are only a hint to the
# model, so a capital at the start of a sentence stays.
def echoes_custom_words(text, words):
    # With no speech, Qwen reads back its hotword prompt: a comma list of the custom words.
    pieces = [piece.strip(' .!?').lower() for piece in text.split(',')]
    known = {word.lower() for word in words}
    return len(pieces) >= 3 and sum(piece in known for piece in pieces) >= 0.8 * len(pieces)


def custom_word_spelling(text, words):
    for word in sorted(words, key=len, reverse=True):
        if word.isalpha() and word.islower():
            continue
        parts = [part for part in re.split(r'[\s.\-]+|(?<=[a-z])(?=[A-Z])', word) if part]
        if not parts:
            continue
        pattern = r'(?<!\w)' + r'[ .\-]?'.join(map(re.escape, parts)) + r'(?!\w)'
        text = re.sub(pattern, word, text, flags=re.IGNORECASE)
    return text

# Spoken phrases swapped for text, from replacements.json in the state folder,
# e.g. {"smiley face": "🙂"}. Read on every request so edits apply at once.
# A comma the model put before the phrase (a pause, not punctuation) goes too.
def apply_replacements(text, state_dir):
    path = Path(state_dir) / 'replacements.json'
    if not path.exists():
        return text
    # Longest phrase first, so "rocket ship emoji" wins over "ship emoji".
    for phrase, value in sorted(json.loads(path.read_text()).items(), key=lambda item: -len(item[0])):
        words = r'[.,!?]?[\s-]+'.join(map(re.escape, phrase.split()))
        text = re.sub(rf'(,?[ \t]*)\b{words}\b[.,!?]?', lambda match: (' ' if match.group(1) else '') + value, text, flags=re.IGNORECASE)
    return text

# "<name> emoji" becomes the emoji, using the optional `emoji` package's names
# and aliases ("thumbs up emoji" -> 👍). Up to four words before "emoji" are
# tried, longest first; unknown names are left as spoken. As above, a comma
# right before the emoji is dropped.
_EMOJI_PHRASE = re.compile(r"(,?[ \t]*)((?:[\w'-]+ ){0,3}[\w'-]+)[.,!?]?[ -]emoji\b[.,!?]?", re.IGNORECASE)

def spoken_emoji(text):
    try:
        import emoji
    except ImportError:
        return text
    def lookup(words):
        key = '_'.join(words).lower().replace('-', '_')
        for name in (key, key + '_face', key + '_hands'):
            found = emoji.emojize(f':{name}:', language='alias', variant='emoji_type')
            if found != f':{name}:':
                return found
    def replacement(match):
        lead, words = match.group(1), match.group(2).split(' ')
        for start in range(len(words)):
            found = lookup(words[start:])
            if found:
                if start:
                    return lead + ' '.join(words[:start] + [found])
                return (' ' if lead else '') + found
        return match.group(0)
    return _EMOJI_PHRASE.sub(replacement, text)

# The model ends a sentence before a spoken emoji ("sometime. Smiley face."), which
# leaves a period in front of it once the phrase becomes the emoji. The emoji ends
# the sentence instead: "sometime 🙂". A spoken "period" or "full stop" is kept, as
# are "!" and "?", and abbreviations like "U.S." keep their final dot.
def emoji_ends_sentence(text):
    try:
        import emoji
    except ImportError:
        return text
    for found in reversed(emoji.emoji_list(text)):
        start = found['match_start']
        match = re.search(r'(?:^|\s)([^\s.]+)\.[ \t]*$', text[:start])
        if match and not re.search(r'\b(?:period|full[\s-]+stop)$', text[:match.end(1)], re.IGNORECASE):
            text = text[:match.end(1)] + ' ' + text[start:]
    return text

# Spoken punctuation. The model usually writes the mark and then the word
# ("Great! Exclamation mark."), so the word and the punctuation around it
# become the one mark. "Period" and "full stop" are also everyday words, so
# they count only when the model ended them with punctuation or they end the
# text: "my trial period ends" is left alone.
_SPOKEN_PUNCTUATION = {'period': '.', 'full stop': '.', 'comma': ',', 'question mark': '?',
                       'exclamation mark': '!', 'exclamation point': '!', 'colon': ':', 'semicolon': ';'}
# Line breaks keep the punctuation before them and drop the space after.
_SPOKEN_BREAKS = {'new line': '\n', 'new paragraph': '\n\n'}

# The pause before a spoken comma, colon or semicolon often makes the model start
# a new sentence, so the next word is lowercased again ("touch, Let's" -> "touch,
# let's"). "I" and its contractions, acronyms and the custom words keep their capitals.
def _lowercase(word, keep):
    if re.fullmatch(r"[A-Z][a-z'’]*", word) and not re.fullmatch(r"I(?:['’][a-z]+)?", word) and word not in keep:
        return word.lower()
    return word

def _lowercase_after(mark, keep):
    def replace(match):
        space, word = match.group(1) or '', match.group(2) or ''
        return mark + space + _lowercase(word, keep)
    return replace

def spoken_punctuation(text, keep=()):
    for spoken, mark in _SPOKEN_PUNCTUATION.items():
        words = r'[\s-]+'.join(spoken.split())
        ending = r'(?:[.,!?]|$)' if mark == '.' else r'[.,!?]?'
        if mark in ',:;':
            text = re.sub(rf"[ \t,.!?]*\b{words}\b{ending}([ \t]+)?([\w'’]+)?", _lowercase_after(mark, set(keep)), text, flags=re.IGNORECASE)
        else:
            text = re.sub(rf'[ \t,.!?]*\b{words}\b{ending}', mark, text, flags=re.IGNORECASE)
    for spoken, mark in _SPOKEN_BREAKS.items():
        words = r'[\s-]+'.join(spoken.split())
        text = re.sub(rf'[ \t]*\b{words}\b(?:[.,!?]|$)[ \t]*', mark, text, flags=re.IGNORECASE)
    return text

# Fitting the text to the cursor. A client that can read the text around the
# cursor sends it as an X-Cursor-Context header, "before=…&after=…" percent-encoded,
# leaving out a side it couldn't read. The model punctuates every recording as a
# whole sentence; these rules undo that when the text lands inside one. Clients
# that send no header (the phone) get the text unchanged.
_SHORT_DICTATION = 3  # words; a dictation this short loses the model's final period
_LINE_BREAKS = '\n\r  '

def cursor_context(header):
    if header is None:
        return None
    fields = urllib.parse.parse_qs(header, keep_blank_values=True)
    return {side: fields[side][0] for side in ('before', 'after') if side in fields}

def _mid_sentence(before):
    for c in reversed(before):
        if c in _LINE_BREAKS:
            return False
        if c.isspace() or c in '"\'“”‘’«»‹›()[]{}':
            continue
        return c not in '.!?'
    return False  # start of the field

def _next_sentence(after):
    """Whether the text after the cursor starts a new sentence (a capitalised word)."""
    word = re.match(r"[ \t]*([\w'’]+)", after)
    return bool(word and re.fullmatch(r"[A-Z][a-z'’]*", word.group(1)) and not re.fullmatch(r"I(?:['’][a-z]+)?", word.group(1)))

def _ends_line(after):
    rest = after.lstrip(' \t')
    return not rest or rest[0] in _LINE_BREAKS

def fit_to_cursor(text, context, keep=()):
    """Run before spoken punctuation, so a spoken "period" is never dropped."""
    before, after = context.get('before'), context.get('after')
    # The final period, unless it belongs to an abbreviation like "U.S." or "e.g.".
    if re.search(r'(?:^|\s)[^\s.]+\.$', text):
        if after is not None and not _ends_line(after):
            drop = not _next_sentence(after)
        else:
            drop = len(re.findall(r"[\w'’]+", text)) <= _SHORT_DICTATION
        if drop:
            text = text[:-1]
    if before is not None and _mid_sentence(before):
        text = re.sub(r"^(\W*)([\w'’]+)", lambda m: m.group(1) + _lowercase(m.group(2), set(keep)), text, count=1)
    return text

PAIRING_SECONDS = 900

def write_private(path, text):
    temporary = path.with_name(path.name + '.tmp')
    temporary.write_text(text)
    os.chmod(temporary, 0o600)
    temporary.replace(path)

def new_pairing_code(state_dir):
    """Issue a fresh single-use code, replacing any previous one. Shared through the
    state directory so `server.py pair` can rotate it without restarting the bridge."""
    state_dir = Path(state_dir)
    state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    code = secrets.token_hex(4)
    write_private(state_dir / 'pairing.json', json.dumps({'code': code, 'expires': time.time() + PAIRING_SECONDS}))
    (state_dir / 'pairing-code').unlink(missing_ok=True)  # pre-0.6 location
    return code

def read_pairing_code(state_dir):
    try:
        data = json.loads((Path(state_dir) / 'pairing.json').read_text())
        if isinstance(data.get('code'), str) and float(data.get('expires', 0)) > time.time():
            return data['code']
    except (OSError, ValueError, TypeError, AttributeError):
        pass
    return None

def clear_pairing_code(state_dir):
    (Path(state_dir) / 'pairing.json').unlink(missing_ok=True)

def pairing_link(endpoint, code):
    return 'privateflow://pair?' + urllib.parse.urlencode({'url': endpoint, 'code': code})

def render_qr(text, light_terminal=False):
    """Terminal QR using half-block characters (two modules per character row)."""
    from qrcodegen import QrCode
    qr = QrCode.encode_text(text, QrCode.Ecc.MEDIUM)
    border = 2
    size = qr.get_size()
    dark = lambda x, y: 0 <= x < size and 0 <= y < size and qr.get_module(x, y)
    lines = []
    for y in range(-border, size + border, 2):
        row = ''
        for x in range(-border, size + border):
            top, bottom = dark(x, y) != light_terminal, dark(x, y + 1) != light_terminal
            # Light-on-dark terminals are the norm; draw light modules so scanners see dark-on-light.
            row += {(False, False): '\u2588', (True, False): '\u2584', (False, True): '\u2580', (True, True): ' '}[(top, bottom)]
        lines.append(row)
    return '\n'.join(lines)

def pair_command(argv):
    parser = argparse.ArgumentParser(prog='server.py pair', description='Show a QR code to pair a phone with the running bridge.')
    parser.add_argument('--state-dir', default=str(Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local'/'share')/'private-flow'))
    parser.add_argument('--no-qr', action='store_true', help='Print only the address and code')
    parser.add_argument('--light-terminal', action='store_true', help='Use if your terminal has a light background')
    args = parser.parse_args(argv)
    state_dir = Path(args.state_dir)
    try:
        endpoint = (state_dir / 'endpoint').read_text().strip()
    except OSError:
        parser.exit(1, 'The bridge has not started yet. Start it first (see README), then run this again.\n')
    code = new_pairing_code(state_dir)
    if not args.no_qr:
        print(render_qr(pairing_link(endpoint, code), args.light_terminal))
        print()
    print('Open Private Flow on your phone and tap "Scan QR code".')
    print(f'Or enter it by hand:  address {endpoint}   code {code}')
    print('Single use, expires in 15 minutes. Run this again for a new code.')

class BridgeServer(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self, address, state_dir, config=None, engine=None):
        self.state_dir = Path(state_dir)
        self.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(self.state_dir, 0o700)
        self.tokens_file = self.state_dir / 'devices.json'
        self.tokens = json.loads(self.tokens_file.read_text()) if self.tokens_file.exists() else []
        self.pair_code = new_pairing_code(self.state_dir)
        self.pair_attempts = {}
        self.lock = threading.Lock()
        self.transcription = threading.BoundedSemaphore(1)
        self.engine = engine or make_engine('auto', config)
        super().__init__(address, Handler)
        self.endpoint = f'http://{address[0]}:{self.server_port}'
        write_private(self.state_dir / 'endpoint', self.endpoint)
        print(f'Private Flow bridge: {self.endpoint}', flush=True)
        print(f'Transcription: {self.engine.describe()}', flush=True)
        print(f'Pairing code (15 minutes, single use): {self.pair_code}', flush=True)
        command = 'private-flow pair' if shutil.which('private-flow') else f'{sys.executable} {Path(__file__).resolve()} pair'
        print(f'To pair a phone with a QR code, run: {command}', flush=True)

    def authorize(self, token):
        digest = hashlib.sha256(token.encode()).hexdigest()
        with self.lock:
            return any(hmac.compare_digest(digest, value) for value in self.tokens)

class Handler(BaseHTTPRequestHandler):
    server: BridgeServer
    def log_message(self, *args):
        pass  # Do not log transcripts, credentials, or request paths.

    def setup(self):
        super().setup()
        self.connection.settimeout(20)

    def reply(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Connection', 'close')
        self.end_headers()
        self.close_connection = True
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def authorized(self):
        value = self.headers.get('Authorization', '')
        return value.startswith('Bearer ') and self.server.authorize(value[7:])

    def body(self, limit):
        if self.headers.get('Transfer-Encoding'):
            raise ValueError('Chunked uploads are not supported')
        try:
            size = int(self.headers.get('Content-Length', '-1'))
        except ValueError:
            raise ValueError('Content-Length is required')
        if not 0 < size <= limit:
            raise ValueError('Invalid or oversized upload')
        result = self.rfile.read(size)
        if len(result) != size:
            raise ValueError('Incomplete upload')
        return result

    def do_GET(self):
        if self.path != '/health':
            return self.reply(404, {'error': 'Not found'})
        if not self.authorized():
            return self.reply(401, {'error': 'Pair this device first'})
        self.reply(200, {'status': 'ok', 'engine': self.server.engine.name, 'processing': 'local'})

    def do_POST(self):
        if self.path == '/pair':
            return self.pair()
        if self.path != '/transcribe':
            return self.reply(404, {'error': 'Not found'})
        if not self.authorized():
            return self.reply(401, {'error': 'Pair this device first'})
        if not self.server.transcription.acquire(blocking=False):
            return self.reply(429, {'error': 'Computer is transcribing another recording. Try again.'})
        try:
            if self.headers.get('Content-Type', '').split(';')[0] != 'audio/wav':
                raise ValueError('Send a WAV recording')
            data = self.body(MAX_AUDIO)
            with wave.open(io.BytesIO(data), 'rb') as audio:
                if (audio.getnchannels(), audio.getsampwidth(), audio.getframerate(), audio.getcomptype()) != (1,2,16000,'NONE'):
                    raise ValueError('Audio must be 16-kHz mono PCM16 WAV')
                frames = audio.getnframes()
                if not 1600 <= frames <= 16000 * 300:
                    raise ValueError('Recording must be between 0.1 seconds and 5 minutes')
                if len(audio.readframes(frames)) != frames * 2:
                    raise ValueError('Truncated WAV recording')
            # Private RAM-backed scratch file, removed on every exit path.
            scratch = '/dev/shm' if Path('/dev/shm').is_dir() else None
            with tempfile.TemporaryDirectory(prefix='private-flow-', dir=scratch) as directory:
                source = Path(directory) / 'audio.wav'
                source.write_bytes(data)
                os.chmod(source, 0o600)
                settings = load_settings(self.server.state_dir)
                if hasattr(self.server.engine, 'words'):
                    self.server.engine.words = settings['words']
                text = clean_pause_ellipses(self.server.engine.transcribe(source, directory).strip())
                if echoes_custom_words(text, settings['words']):
                    text = ''
                if settings['remove_fillers']:
                    text = remove_fillers(text)
                text = apply_replacements(custom_word_spelling(text, settings['words']), self.server.state_dir)
                if settings['spoken_emoji']:
                    text = spoken_emoji(text)
                text = emoji_ends_sentence(text)
                context = cursor_context(self.headers.get('X-Cursor-Context'))
                if context is not None:
                    text = fit_to_cursor(text, context, settings['words'])
                if settings['spoken_punctuation']:
                    text = spoken_punctuation(text, settings['words'])
            self.reply(200, {'text': text})
        except (SettingsError, EngineError) as error:
            self.reply(503, {'error': str(error)})
        except (ValueError, wave.Error, EOFError) as error:
            self.reply(400, {'error': str(error)})
        except subprocess.TimeoutExpired:
            self.reply(504, {'error': 'Local transcription timed out'})
        except (OSError, TimeoutError):
            self.reply(503, {'error': 'Local transcription could not finish'})
        finally:
            self.server.transcription.release()

    def pair(self):
        try:
            payload = json.loads(self.body(1024))
            code = payload.get('code', '')
            if not isinstance(code, str):
                raise ValueError('Invalid pairing code')
        except (ValueError, TypeError, AttributeError):
            return self.reply(400, {'error': 'Invalid pairing request'})
        with self.server.lock:
            now = time.monotonic()
            address = self.client_address[0]
            history = [t for t in self.server.pair_attempts.get(address, []) if t > now - 60]
            history.append(now)
            self.server.pair_attempts[address] = history
            if len(history) > 5:
                return self.reply(429, {'error': 'Too many pairing attempts. Wait one minute.'})
            current = read_pairing_code(self.server.state_dir)
            if not current or not hmac.compare_digest(code.strip().lower(), current):
                return self.reply(403, {'error': 'Pairing code expired or incorrect'})
            token = secrets.token_urlsafe(32)
            self.server.tokens.append(hashlib.sha256(token.encode()).hexdigest())
            temporary = self.server.tokens_file.with_suffix('.tmp')
            temporary.write_text(json.dumps(self.server.tokens))
            os.chmod(temporary, 0o600)
            temporary.replace(self.server.tokens_file)
            self.server.pair_code = ''
            clear_pairing_code(self.server.state_dir)
        self.reply(200, {'token': token})

if __name__ == '__main__':
    if sys.argv[1:2] == ['pair']:
        pair_command(sys.argv[2:])
        sys.exit(0)
    if sys.argv[1:2] == ['model']:
        from engines import model_command
        model_command(sys.argv[2:])
        sys.exit(0)
    parser = argparse.ArgumentParser()
    parser.add_argument('--bind', default='127.0.0.1')
    parser.add_argument('--port', type=int, default=8767)
    parser.add_argument('--state-dir', default=str(Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local'/'share')/'private-flow'))
    parser.add_argument('--engine', choices=['auto', 'whisper.cpp', 'voxtype', 'qwen3-asr'], default='auto',
                        help='auto: Voxtype if installed, otherwise whisper.cpp')
    parser.add_argument('--model', help='whisper.cpp model file (default: first model in ~/.local/share/private-flow/models), or the Qwen3-ASR MLX model folder')
    parser.add_argument('--whisper-cli', help='Path to whisper-cli (default: found on PATH)')
    parser.add_argument('--language', help="whisper.cpp language code, or 'auto' (default: auto; 'en' for .en models); Qwen3-ASR language name (default: English)")
    parser.add_argument('--config', help='Voxtype only: override the config path (default: your normal Voxtype configuration)')
    args = parser.parse_args()
    address = ipaddress.ip_address(args.bind)
    if not address.is_loopback and address not in ipaddress.ip_network('100.64.0.0/10'):
        parser.error('Bind only to loopback or your encrypted Tailscale IP')
    try:
        engine = make_engine(args.engine, args.config, args.model, args.whisper_cli, args.language)
    except EngineError as error:
        parser.exit(1, f'Cannot start: {error}\n')
    BridgeServer((args.bind, args.port), args.state_dir, engine=engine).serve_forever()
