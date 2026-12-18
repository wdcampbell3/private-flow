import contextlib
import io
import json
from pathlib import Path
import tempfile
import threading
import types
import unittest
from unittest.mock import patch
import urllib.request
import wave
from server import (BridgeServer, apply_replacements, clean_pause_ellipses, custom_word_spelling, echoes_custom_words, emoji_ends_sentence,
                    load_settings, remove_fillers, spoken_emoji, spoken_punctuation)
try:
    import emoji
except ImportError:
    emoji = None

# Synthetic fixture: repeated pause groups within and between sentences.
RAW="Test robot's... ...sample. And... ...it's still... ...counting widgets."
CLEAN="Test robot's sample. And it's still counting widgets."

class ReplacementTests(unittest.TestCase):
    def test_spoken_phrase_becomes_emoji(self):
        with tempfile.TemporaryDirectory() as state:
            (Path(state)/'replacements.json').write_text(json.dumps({'smiley face': '🙂'}))
            self.assertEqual(apply_replacements('That works, Smiley face.', state),'That works 🙂')
            self.assertEqual(apply_replacements('smiley-face, see you', state),'🙂 see you')
            self.assertEqual(apply_replacements('smileyfaces stay', state),'smileyfaces stay')
            self.assertEqual(apply_replacements('See you! Smiley! Face!', state),'See you! 🙂')
            self.assertEqual(apply_replacements('It works now, smiley face. If so', state),'It works now 🙂 If so')

    def test_no_file_leaves_text_alone(self):
        with tempfile.TemporaryDirectory() as state:
            self.assertEqual(apply_replacements('smiley face', state),'smiley face')

class SettingsTests(unittest.TestCase):
    def test_defaults_and_overrides(self):
        with tempfile.TemporaryDirectory() as state:
            self.assertEqual(load_settings(state)['words'], [])
            (Path(state)/'settings.json').write_text(json.dumps({'words': ['Acme.io'], 'spoken_emoji': False}))
            settings = load_settings(state)
            self.assertEqual((settings['words'], settings['spoken_emoji'], settings['remove_fillers']), (['Acme.io'], False, True))

    def test_longest_replacement_wins(self):
        with tempfile.TemporaryDirectory() as state:
            (Path(state)/'replacements.json').write_text(json.dumps({'ship emoji': '🚢', 'rocket ship emoji': '🚀'}))
            self.assertEqual(apply_replacements('Off we go, rocket ship emoji.', state), 'Off we go 🚀')

class FillerTests(unittest.TestCase):
    def test_fillers_and_their_commas_go(self):
        self.assertEqual(remove_fillers('Um. So I was thinking, uh, we could try it.'), 'So I was thinking we could try it.')
        self.assertEqual(remove_fillers('Done. Um, next one.'), 'Done. Next one.')
        self.assertEqual(remove_fillers('That is it, um.'), 'That is it.')
        self.assertEqual(remove_fillers('Line one.\nUm, line two.'), 'Line one.\nLine two.')

    def test_words_containing_fillers_stay(self):
        self.assertEqual(remove_fillers('umbrella and uhaul stay'), 'umbrella and uhaul stay')

class EchoTests(unittest.TestCase):
    words = ['Alpha Team', 'Acme.io', 'VPS', 'Claude', 'Codex']

    def test_word_list_read_back_is_dropped(self):
        self.assertTrue(echoes_custom_words('Alpha Team, Acme.io, VPS, Claude, Codex', self.words))
        self.assertTrue(echoes_custom_words('Alpha Team, Acme.io, VPS.', self.words))

    def test_real_dictation_is_kept(self):
        self.assertFalse(echoes_custom_words('Claude and Codex', self.words))
        self.assertFalse(echoes_custom_words('Claude, Codex', self.words))
        self.assertFalse(echoes_custom_words('I asked Claude, Codex, and Alpha Team to help.', self.words))


class CustomWordTests(unittest.TestCase):
    WORDS = ['Acme.io', 'Acme', 'NorthStar', 'PaperTrail', 'Sky Bot', 'Sky', 'n8n', 'queue']

    def test_spelling_and_spacing_are_fixed(self):
        self.assertEqual(custom_word_spelling('North Star is on Paper Trail.', self.WORDS), 'NorthStar is on PaperTrail.')
        self.assertEqual(custom_word_spelling('Skybot uses sky and N8N on acme io', self.WORDS), 'Sky Bot uses Sky and n8n on Acme.io')

    def test_lowercase_words_and_longer_words_are_left(self):
        self.assertEqual(custom_word_spelling('Queue it up.', self.WORDS), 'Queue it up.')
        self.assertEqual(custom_word_spelling('northstars stays', self.WORDS), 'northstars stays')

class SpokenPunctuationTests(unittest.TestCase):
    # Raw Qwen3-ASR output for dictated punctuation words.
    def test_word_and_model_punctuation_become_one_mark(self):
        self.assertEqual(spoken_punctuation("That's awesome! Exclamation mark. See you tomorrow. Period."),"That's awesome! See you tomorrow.")
        self.assertEqual(spoken_punctuation('Are you coming? Question mark. I hope so. Comma. Maybe.'),'Are you coming? I hope so, maybe.')
        self.assertEqual(spoken_punctuation('Love you, heart! Exclamation mark.'),'Love you, heart!')

    def test_mid_sentence_marks_and_line_breaks(self):
        self.assertEqual(spoken_punctuation('Here is the plan colon call the team semicolon then send the deck period.'),'Here is the plan: call the team; then send the deck.')
        self.assertEqual(spoken_punctuation('Thanks for the update. Period. New paragraph. See you on Monday. Question mark.'),'Thanks for the update.\n\nSee you on Monday?')
        self.assertEqual(spoken_punctuation('First item. New line. Second item.'),'First item.\nSecond item.')
        self.assertEqual(spoken_punctuation('She had a new line of products ready.'),'She had a new line of products ready.')

    def test_word_after_a_spoken_comma_is_lowercased(self):
        self.assertEqual(spoken_punctuation("I'd love to get in touch. Comma. Let's see if it works next week."),"I'd love to get in touch, let's see if it works next week.")
        self.assertEqual(spoken_punctuation('Thanks. Comma. I think so. Semicolon. We agree.'),'Thanks, I think so; we agree.')
        self.assertEqual(spoken_punctuation("Sure. Comma. I'll call. Comma. VPS is up. Colon. NorthStar works."),"Sure, I'll call, VPS is up: NorthStar works.")
        self.assertEqual(spoken_punctuation('Ask him. Comma. Claude knows.', ['Claude']),'Ask him, Claude knows.')
        self.assertEqual(spoken_punctuation('Done. Period. Next one.'),'Done. Next one.')

    def test_word_used_in_a_sentence_is_kept(self):
        self.assertEqual(spoken_punctuation('My trial period ends Friday. Period.'),'My trial period ends Friday.')

@unittest.skipUnless(emoji, 'emoji package not installed')
class SpokenEmojiTests(unittest.TestCase):
    def test_named_emoji_replaces_phrase(self):
        self.assertEqual(spoken_emoji('Great job! Thumbs up emoji.'),'Great job! 👍️')
        self.assertEqual(spoken_emoji('This is on fire! Fire emoji.'),'This is on fire! 🔥')
        self.assertEqual(spoken_emoji('so funny laughing emoji'),'so funny 😆')
        self.assertEqual(spoken_emoji('Sorry, crying emoji, see you'),'Sorry 😢 see you')
        self.assertEqual(spoken_emoji('Nice! Rocket! Emoji!'),'Nice! 🚀')
        self.assertEqual(spoken_emoji('Off we go, rocket emoji.'),'Off we go 🚀')
        self.assertEqual(spoken_emoji('so far, so good fire emoji'),'so far, so good 🔥')

    def test_unknown_name_is_left_as_spoken(self):
        self.assertEqual(spoken_emoji('A blorptastic emoji.'),'A blorptastic emoji.')

    def test_emoji_replaces_the_models_period(self):
        self.assertEqual(emoji_ends_sentence('We should hang out sometime. 🙂'), 'We should hang out sometime 🙂')
        self.assertEqual(emoji_ends_sentence('Thanks for your help. 🎉 See you on Friday.'), 'Thanks for your help 🎉 See you on Friday.')
        self.assertEqual(emoji_ends_sentence('We finally shipped it. 🎉 🚀'), 'We finally shipped it 🎉 🚀')
        self.assertEqual(emoji_ends_sentence(spoken_emoji('It went well. Thumbs up emoji.')), 'It went well 👍️')

    def test_other_marks_and_text_are_kept(self):
        for text in ('Great! 👍', 'Are you free? 🙂', 'Back in the U.S. 🙂', '🙂', 'Let us meet at noon.', 'Wait, 🙂'):
            self.assertEqual(emoji_ends_sentence(text), text)

    def test_spoken_period_is_kept(self):
        text = emoji_ends_sentence('We should hang out sometime. Period. 🙂')
        self.assertEqual(spoken_punctuation(text), 'We should hang out sometime. 🙂')

class PauseCleanupTests(unittest.TestCase):
    def test_synthetic_repeated_pause_groups(self):
        self.assertEqual(clean_pause_ellipses(RAW),CLEAN)

    def test_unicode_and_adjacent_words(self):
        self.assertEqual(clean_pause_ellipses('Well… …this...works.'),'Well this works.')

    def test_ordinary_punctuation_is_unchanged(self):
        text='Dr. Chen paid $3.14 at example.com using v0.2.2. Really? Yes!'
        self.assertEqual(clean_pause_ellipses(text),text)

    def test_line_breaks_and_unrelated_spacing_are_preserved(self):
        self.assertEqual(clean_pause_ellipses('First...\n\n  Second … thought.'),'First\n\n  Second thought.')
        self.assertEqual(clean_pause_ellipses('Indented:\n  one\n  two'),'Indented:\n  one\n  two')

    def test_does_not_leave_spaces_before_punctuation(self):
        self.assertEqual(clean_pause_ellipses('Wait..., really...?'),'Wait, really?')
        self.assertEqual(clean_pause_ellipses('(...hello...)'),'(hello)')

    def test_does_not_rewrite_speech(self):
        self.assertEqual(clean_pause_ellipses('Um, I, I think... yes.'),'Um, I, I think yes.')

    def test_authenticated_http_response_is_cleaned(self):
        with tempfile.TemporaryDirectory() as state:
            with contextlib.redirect_stdout(io.StringIO()):
                server=BridgeServer(('127.0.0.1',0),state,str(Path(__file__).parent/'testdata'/'voxtype.toml'))
            worker=threading.Thread(target=server.serve_forever,daemon=True);worker.start()
            base=f'http://127.0.0.1:{server.server_port}'
            try:
                req=urllib.request.Request(base+'/pair',data=json.dumps({'code':server.pair_code}).encode(),headers={'Content-Type':'application/json'})
                with urllib.request.urlopen(req) as r:token=json.load(r)['token']
                audio=io.BytesIO()
                with wave.open(audio,'wb') as w:
                    w.setparams((1,2,16000,0,'NONE','not compressed'));w.writeframes(b'\0'*6400)
                output='Loading audio file: fixture.wav\nAudio format: 16000 Hz\nProcessing 3200 samples...\n\n'+RAW+'\n'
                with patch('server.subprocess.run',return_value=types.SimpleNamespace(returncode=0,stdout=output)):
                    req=urllib.request.Request(base+'/transcribe',data=audio.getvalue(),headers={'Authorization':'Bearer '+token,'Content-Type':'audio/wav'})
                    with urllib.request.urlopen(req) as response:self.assertEqual(json.load(response),{'text':CLEAN})
            finally:server.shutdown();server.server_close();worker.join()

if __name__=='__main__':unittest.main()
