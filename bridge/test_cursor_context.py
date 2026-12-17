import contextlib
import io
import json
import tempfile
import threading
import unittest
import urllib.parse
import urllib.request
import wave
from server import BridgeServer, cursor_context, fit_to_cursor, spoken_punctuation

def fit(text, before=None, after=None, keep=()):
    context = {side: value for side, value in (('before', before), ('after', after)) if value is not None}
    return spoken_punctuation(fit_to_cursor(text, context, keep), keep)

class FitToCursorTests(unittest.TestCase):
    def test_inserting_inside_a_sentence(self):
        # "Let's also| look at this." -> "Let's also and also the look at this."
        self.assertEqual(fit('And also the.', before="Let's also", after=' look at this.'), 'and also the')

    def test_final_period_is_kept_before_a_new_sentence(self):
        self.assertEqual(fit('I agree with you on that.', before='Hello. ', after=' Look at this.'), 'I agree with you on that.')

    def test_short_dictation_loses_its_period(self):
        self.assertEqual(fit('For example.', before='', after=''), 'For example')
        self.assertEqual(fit('For example.', after=''), 'For example')
        self.assertEqual(fit('For example.'), 'For example')

    def test_longer_dictation_at_the_end_keeps_its_period(self):
        self.assertEqual(fit('I think we should meet next week.', before='Notes: ', after=''), 'I think we should meet next week.')
        self.assertEqual(fit('I think we should meet next week.', after='\nNext line'), 'I think we should meet next week.')

    def test_spoken_period_is_always_kept(self):
        self.assertEqual(fit('For example. Period.', after=''), 'For example.')
        self.assertEqual(fit('For example period.', after=''), 'For example.')
        self.assertEqual(fit('And also the. Period.', before='also', after=' look'), 'and also the.')

    def test_abbreviations_keep_their_period(self):
        self.assertEqual(fit('In the U.S.', after=''), 'In the U.S.')
        self.assertEqual(fit('Like apples, e.g.', before='fruit ', after=' and more'), 'like apples, e.g.')

    def test_question_and_exclamation_marks_are_kept(self):
        self.assertEqual(fit('Really?', before='I said ', after=' and left'), 'really?')
        self.assertEqual(fit('Wow!', after=''), 'Wow!')

    def test_capital_is_kept_at_a_sentence_start(self):
        self.assertEqual(fit('And then we left.', before='Done. ', after=''), 'And then we left.')
        self.assertEqual(fit('And then we left.', before='Done.\n', after=''), 'And then we left.')
        self.assertEqual(fit('And then we left.', before='', after=''), 'And then we left.')
        self.assertEqual(fit('And then we left.', before='"Done." ', after=''), 'And then we left.')

    def test_names_acronyms_and_I_keep_their_capitals_mid_sentence(self):
        self.assertEqual(fit("I'm not sure.", before='and ', after=' yet'), "I'm not sure")
        self.assertEqual(fit('VPS is up.', before='the ', after=' now'), 'VPS is up')
        self.assertEqual(fit('Claude said so.', before='and ', after=' too', keep=['Claude']), 'Claude said so')

    def test_header_parsing(self):
        header = 'before=' + urllib.parse.quote("Let's also") + '&after=' + urllib.parse.quote(' look & see')
        self.assertEqual(cursor_context(header), {'before': "Let's also", 'after': ' look & see'})
        self.assertEqual(cursor_context('unknown=1'), {})
        self.assertIsNone(cursor_context(None))

class FakeEngine:
    name = 'fake'
    def describe(self):
        return 'fake'
    def transcribe(self, source, directory):
        return 'And also the.'

class CursorContextHttpTests(unittest.TestCase):
    def test_header_reaches_the_rules_and_its_absence_changes_nothing(self):
        with tempfile.TemporaryDirectory() as state:
            with contextlib.redirect_stdout(io.StringIO()):
                server = BridgeServer(('127.0.0.1', 0), state, engine=FakeEngine())
            worker = threading.Thread(target=server.serve_forever, daemon=True); worker.start()
            base = f'http://127.0.0.1:{server.server_port}'
            try:
                request = urllib.request.Request(base + '/pair', data=json.dumps({'code': server.pair_code}).encode(), headers={'Content-Type': 'application/json'})
                with urllib.request.urlopen(request) as reply: token = json.load(reply)['token']
                audio = io.BytesIO()
                with wave.open(audio, 'wb') as w:
                    w.setparams((1, 2, 16000, 0, 'NONE', 'not compressed')); w.writeframes(b'\0' * 6400)
                def transcribe(extra):
                    headers = {'Authorization': 'Bearer ' + token, 'Content-Type': 'audio/wav', **extra}
                    request = urllib.request.Request(base + '/transcribe', data=audio.getvalue(), headers=headers)
                    with urllib.request.urlopen(request) as reply: return json.load(reply)['text']
                self.assertEqual(transcribe({}), 'And also the.')
                self.assertEqual(transcribe({'X-Cursor-Context': 'before=' + urllib.parse.quote("Let's also") + '&after=' + urllib.parse.quote(' look at this.')}), 'and also the')
            finally:
                server.shutdown(); server.server_close(); worker.join()

if __name__ == '__main__':
    unittest.main()
