#!/usr/bin/env python3
import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("den_audiobooks", ROOT / "templates/audiobooks.py")
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)


class AudiobookTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.args = argparse.Namespace(
            root=self.root, inbox=self.root / "inbox", output=self.root / "audio",
            work=self.root / "work", voice="af_heart", lang="en-us",
            device="cpu", settle=120, retry=False,
        )
        for directory in (self.args.inbox, self.args.output, self.args.work):
            directory.mkdir()

    def book(self, name="A Book.txt", content="Hello from DEN."):
        source = self.args.inbox / name
        source.write_text(content)
        os.utime(source, (time.time() - 180, time.time() - 180))
        return source

    @staticmethod
    def convert(command, **_):
        destination = Path(command[command.index("--destination") + 1])
        (destination / "0001-book.mp3").write_bytes(b"mock mp3")
        worker.write_json(destination / "den-narration.json", {"device": "cpu", "tracks": 1})
        return subprocess.CompletedProcess(command, 0)

    def test_phrases_are_bounded_and_preserve_words(self):
        for text in ("hello " * 100, "x" * 1000, "A short sentence.", "",
                     "a" * 80 + " b", "a" * 79 + ", " + "b" * 90):
            parts = list(worker.phoneme_phrases(text))
            self.assertTrue(all(0 < len(part) <= worker.MAX_PHONEME_CHARS for part in parts))
            self.assertEqual("".join(text.split()), "".join("".join(parts).split()))

    def test_fingerprint_includes_voice_language_and_narration_version(self):
        source = self.book()
        self.assertNotEqual(worker.fingerprint(source, "af_heart", "en-us"),
                            worker.fingerprint(source, "bf_emma", "en-gb"))
        original = worker.fingerprint(source, "af_heart", "en-us")
        with patch.object(worker, "NARRATION_VERSION", "future"):
            self.assertNotEqual(original, worker.fingerprint(source, "af_heart", "en-us"))

    def test_phoneme_chunks_use_exact_gpu_bound(self):
        phonemes = ("a" * 500 + " b" * 100)
        parts = list(worker.phoneme_phrases(phonemes))
        self.assertEqual(max(map(len, parts)), worker.MAX_PHONEME_CHARS)
        self.assertEqual("".join(phonemes.split()), "".join("".join(parts).split()))

    def test_sentence_boundaries_respect_dialogue_abbreviations_and_numbers(self):
        text = 'Dr. Smith paid 3.14 credits. "Really?" she asked. "Yes!" He nodded.'
        self.assertEqual(list(worker.sentences(text)), [
            "Dr. Smith paid 3.14 credits.", '"Really?" she asked.', '"Yes!"', "He nodded.",
        ])
        self.assertEqual(list(worker.sentences("J. R. Smith left the U.S. Navy. Next.")),
                         ["J. R. Smith left the U.S. Navy.", "Next."])
        self.assertEqual(list(worker.sentences("...")), ["..."])
        self.assertEqual(list(worker.sentences("")), [])
        self.assertEqual(list(worker.sentences("Wait... not yet. Go.")), ["Wait... not yet.", "Go."])

    def test_phoneme_phrases_prefer_punctuation_including_closing_quotes(self):
        first = "a " * 20 + 'b,"'
        text = first + " " + "c " * 40
        parts = list(worker.phoneme_phrases(text))
        self.assertEqual(parts[0], first)
        self.assertEqual("".join(text.split()), "".join("".join(parts).split()))

    def test_short_opening_clause_is_not_skipped_for_a_later_word_boundary(self):
        phonemes = (
            '"dˈoʊnt biː dʒˈɛləs, ðə ɹˈiːfɪts ðə spˈɑːɹk ɪz ɹᵻsˈiːvɪŋ '
            'ɑːɹ nˈʌθɪŋ kəmpˈɛɹd tə ðɪ ˈʌpɡɹeɪd juː ɡˈɑːt," '
            'stˈɔːɹmɹæsk sˈɛd, smˈaɪlɪŋ æt hɜː.'
        )
        parts = list(worker.phoneme_phrases(phonemes))
        self.assertEqual(parts[0], '"dˈoʊnt biː dʒˈɛləs,')
        self.assertTrue(all(part.endswith((",", ',"', ".")) for part in parts))
        self.assertTrue(any("tə ðɪ ˈʌpɡɹeɪd" in part for part in parts))
        self.assertTrue(all(0 < len(part) <= worker.MAX_PHONEME_CHARS for part in parts))
        self.assertEqual("".join(phonemes.split()), "".join("".join(parts).split()))

    def test_short_punctuation_boundaries_take_priority_over_filling_chunks(self):
        for punctuation in (",", ";", ":", "\u2014", "\u2013"):
            for closing in ("", '"', "\u201d"):
                with self.subTest(punctuation=punctuation, closing=closing):
                    opening = "Hello" + punctuation + closing
                    parts = list(worker.phoneme_phrases(opening + " " + "word " * 30))
                    self.assertEqual(parts[0], opening)
                    self.assertTrue(all(0 < len(part) <= worker.MAX_PHONEME_CHARS for part in parts))

    def test_narration_preserves_context_and_assigns_structural_pauses(self):
        tokenizer = MagicMock()
        tokenizer.phonemize.side_effect = lambda text, **_: text
        segments = list(worker.narration_segments("Hello. Goodbye!\n\nNext paragraph.", tokenizer, "en-us"))
        self.assertEqual(segments, [
            ("Hello.", "Hello.", 0.30), ("Goodbye!", "Goodbye!", 0.60),
            ("Next paragraph.", "Next paragraph.", 0.60),
        ])
        self.assertEqual(tokenizer.phonemize.call_count, 3)
        text = "a " * 20 + "b, " + "c " * 60 + "d."
        tokenizer.reset_mock()
        segments = list(worker.narration_segments(text, tokenizer, "en-us"))
        tokenizer.phonemize.assert_called_once_with(text.strip(), lang="en-us")
        self.assertEqual(segments[0][2], 0.12)
        self.assertEqual(segments[-1][2], 0.60)
        self.assertTrue(any(pause == 0 for _, _, pause in segments))
        self.assertEqual("".join(text.split()), "".join("".join(p.split()) for _, p, _ in segments))
        tokenizer.phonemize.return_value = ""
        tokenizer.phonemize.side_effect = None
        self.assertEqual(list(worker.narration_segments("   \n", tokenizer, "en-us")), [])

    def test_clause_pause_lengths_and_empty_phonemes(self):
        tokenizer = MagicMock()
        tokenizer.phonemize.side_effect = lambda text, **_: text
        for punctuation, pause in ((",", 0.12), (";", 0.20), (":", 0.20),
                                   ("\u2014", 0.20), ("\u2013", 0.20)):
            with self.subTest(punctuation=punctuation):
                text = "a " * 20 + "b" + punctuation + " " + "c " * 40 + "d."
                segments = list(worker.narration_segments(text, tokenizer, "en-us"))
                self.assertEqual(segments[0][2], pause)
                self.assertTrue(all(0 < len(p) <= worker.MAX_PHONEME_CHARS for _, p, _ in segments))
        tokenizer.phonemize.side_effect = None
        tokenizer.phonemize.return_value = ""
        self.assertEqual(list(worker.narration_segments("...", tokenizer, "en-us")), [])

    def test_pdf_layout_wraps_are_joined_without_losing_blank_line_paragraphs(self):
        source = self.root / "layout.pdf"
        pymupdf = MagicMock()
        document = pymupdf.open.return_value.__enter__.return_value
        document.needs_pass = False
        page = MagicMock()
        page.get_text.return_value = "A wrapped\nsentence.\n\nNext paragraph."
        document.__iter__.return_value = [page]
        with patch.dict("sys.modules", {"pymupdf": pymupdf}):
            self.assertEqual(list(worker.chapters(source)),
                             [("Page 1", "A wrapped sentence.\n\nNext paragraph.")])

    def test_generation_writes_exact_pauses_and_records_narration_version(self):
        source = self.book(content="Hello. Goodbye.\nNext.")
        destination = self.root / "sample"
        destination.mkdir()
        model = MagicMock()
        model.get_voices.return_value = ["af_heart"]
        model.get_languages.return_value = ["en-us"]
        model.tokenizer.phonemize.side_effect = lambda text, **_: text
        model.create.return_value = ([0.1] * 240, 24000)
        numpy = MagicMock()
        soundfile = MagicMock()
        stream = soundfile.SoundFile.return_value.__enter__.return_value
        stream.frames = 1
        (destination / "track.wav").write_bytes(b"wav")

        def encode(command, **_):
            Path(command[-1]).write_bytes(b"mp3")

        with patch.dict("sys.modules", {"numpy": numpy, "soundfile": soundfile}), \
                patch.object(worker, "create_model", return_value=model), \
                patch.object(worker, "NarrationTokenizer", return_value=model.tokenizer), \
                patch.object(worker.subprocess, "run", side_effect=encode):
            worker.generate(source, destination, self.root, "af_heart", "en-us", "cpu")
        self.assertEqual([call.args[0] for call in numpy.zeros.call_args_list], [7200, 14400, 14400])
        self.assertEqual(stream.write.call_count, 6)
        self.assertEqual([call.kwargs["phonemes"] for call in model.create.call_args_list],
                         ["Hello.", "Goodbye.", "Next."])
        metadata = json.loads((destination / "den-narration.json").read_text())
        self.assertAlmostEqual(metadata["audio_seconds"], 1.53)
        self.assertEqual(metadata["narration_version"], worker.NARRATION_VERSION)
        self.assertLessEqual(metadata["max_phoneme_characters"], worker.MAX_PHONEME_CHARS)

    def test_narration_reuses_one_espeak_backend(self):
        backend_module = MagicMock()
        config_module = MagicMock()
        config_module.VOCAB = set("Hello. Next!")
        tokenizer = MagicMock()
        tokenizer.normalize_text.side_effect = lambda text: text.strip()
        backend = backend_module.EspeakBackend.return_value
        backend.phonemize.side_effect = lambda texts, **_: texts
        with patch.dict("sys.modules", {
            "phonemizer.backend": backend_module, "kokoro_onnx.config": config_module,
        }):
            persistent = worker.NarrationTokenizer(tokenizer, "en-us")
            for _ in range(1000):
                self.assertEqual(persistent.phonemize(" Hello. ", "en-us"), "Hello.")
            self.assertEqual(persistent.phonemize("   ", "en-us"), "")
            with self.assertRaises(ValueError):
                persistent.phonemize("Hello.", "en-gb")
        backend_module.EspeakBackend.assert_called_once_with(
            "en-us", preserve_punctuation=True, with_stress=True)
        self.assertEqual(backend.phonemize.call_count, 1000)
        backend.phonemize.assert_called_with(["Hello."], strip=True)

    def test_persistent_phonemizer_preserves_kokoro_corrections(self):
        phonemes = (
            "k\u0259k\u02c8o\u02d0\u0279o\u028a k\u0259k\u02c8\u0254\u02d0\u0279\u0259\u028a "
            "\u02b2 r x \u026c ah\u02c8\u028cnd\u0279\u026ad z! n\u02c8a\u026anti"
        )
        expected = (
            "k\u02c8o\u028ak\u0259\u0279o\u028a k\u02c8\u0259\u028ak\u0259\u0279\u0259\u028a "
            "j \u0279 k l a h\u02c8\u028cnd\u0279\u026adz! n\u02c8a\u026andi"
        )
        persistent = worker.NarrationTokenizer.__new__(worker.NarrationTokenizer)
        persistent.tokenizer = MagicMock()
        persistent.tokenizer.normalize_text.return_value = "normalized"
        persistent.backend = MagicMock()
        persistent.backend.phonemize.return_value = [phonemes + "\u2603"]
        persistent.vocab = set(phonemes + expected)
        persistent.lang = "en-us"
        self.assertEqual(persistent.phonemize("input", "en-us"), expected)
        persistent.tokenizer.normalize_text.assert_called_once_with("input")
        persistent.backend.phonemize.assert_called_once_with(["normalized"], strip=True)
        persistent.lang = "en-gb"
        self.assertEqual(persistent.phonemize("input", "en-gb"), expected[:-2] + "ti")

    def test_publication_and_idempotence(self):
        source = self.book()
        with patch.object(worker.subprocess, "run", side_effect=self.convert) as convert:
            self.assertEqual(worker.queue(self.args), 0)
            self.assertEqual(worker.queue(self.args), 0)
            self.assertEqual(convert.call_count, 1)
        self.assertTrue(source.exists())
        output = next(self.args.output.iterdir())
        self.assertTrue((output / "0001-book.mp3").exists())
        self.assertEqual(list(self.args.work.iterdir()), [])
        state = json.loads(next((self.root / "state").glob("*.json")).read_text())
        self.assertEqual(state["status"], "done")
        self.assertEqual(state["device"], "cpu")

    def test_recent_upload_symlink_and_subfolder_are_ignored(self):
        source = self.book()
        os.utime(source, None)
        (self.args.inbox / "nested").mkdir()
        (self.args.inbox / "nested/book.txt").write_text("nested")
        (self.args.inbox / "link.txt").symlink_to(source)
        self.book(".hidden.txt")
        with patch.object(worker.subprocess, "run") as convert:
            self.assertEqual(worker.queue(self.args), 0)
            convert.assert_not_called()

    def test_failed_conversion_is_not_published_or_repeated(self):
        self.book()
        with patch.object(worker.subprocess, "run", return_value=subprocess.CompletedProcess([], 1)) as convert:
            self.assertEqual(worker.queue(self.args), 1)
            self.assertEqual(worker.queue(self.args), 1)
            self.assertEqual(convert.call_count, 1)
        self.assertEqual(list(self.args.output.iterdir()), [])
        self.args.retry = True
        self.assertEqual(worker.queue(self.args), 0)
        self.assertEqual(list((self.root / "state").glob("*.json")), [])

    def test_changed_upload_is_deferred(self):
        source = self.book()
        original_copy = worker.shutil.copyfile

        def changed_copy(src, dst):
            original_copy(src, dst)
            source.write_text("Changed during copy.")

        with patch.object(worker.shutil, "copyfile", side_effect=changed_copy), \
                patch.object(worker.subprocess, "run") as convert:
            self.assertEqual(worker.queue(self.args), 0)
            convert.assert_not_called()
        self.assertEqual(list(self.args.output.iterdir()), [])
        self.assertEqual(list((self.root / "state").glob("*.json")), [])

    def test_busy_gpu_is_deferred_not_failed(self):
        self.book()
        with patch.object(worker, "select_device", side_effect=worker.Deferred("GPU busy")), \
                patch.object(worker.subprocess, "run") as convert:
            self.assertEqual(worker.queue(self.args), 0)
            convert.assert_not_called()
        self.assertEqual(list((self.root / "state").glob("*.json")), [])

    def test_gpu_memory_exact_threshold(self):
        class Runtime:
            @staticmethod
            def get_available_providers():
                return ["CUDAExecutionProvider", "CPUExecutionProvider"]

        with patch.dict("sys.modules", {"onnxruntime": Runtime}), \
                patch.object(worker.shutil, "which", return_value="/usr/bin/nvidia-smi"):
            with patch.object(worker, "gpu_free", return_value=2559):
                with self.assertRaises(worker.Deferred):
                    worker.select_device("auto")
            with patch.object(worker, "gpu_free", return_value=2560):
                self.assertEqual(worker.select_device("auto"), "cuda")
            with patch.object(worker, "gpu_free", side_effect=AssertionError("CPU must not probe GPU")):
                self.assertEqual(worker.select_device("cpu"), "cpu")

    def test_removed_output_is_regenerated(self):
        self.book()
        with patch.object(worker.subprocess, "run", side_effect=self.convert) as convert:
            worker.queue(self.args)
            output = next(self.args.output.iterdir())
            for file in output.iterdir():
                file.unlink()
            output.rmdir()
            self.assertEqual(worker.queue(self.args), 0)
            self.assertEqual(convert.call_count, 2)


if __name__ == "__main__":
    unittest.main()
