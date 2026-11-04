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
from unittest.mock import patch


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

    def test_chunks_are_bounded_and_preserve_words(self):
        for text in ("hello " * 100, "x" * 1000, "A short sentence.", ""):
            parts = list(worker.chunks(text))
            self.assertTrue(all(0 < len(part) <= 160 for part in parts))
            self.assertEqual("".join(text.split()), "".join("".join(parts).split()))

    def test_fingerprint_includes_voice_and_language(self):
        source = self.book()
        self.assertNotEqual(worker.fingerprint(source, "af_heart", "en-us"),
                            worker.fingerprint(source, "bf_emma", "en-gb"))

    def test_phoneme_chunks_use_exact_gpu_bound(self):
        phonemes = ("a" * 500 + " b" * 100)
        parts = list(worker.chunks(phonemes, worker.MAX_PHONEME_CHARS))
        self.assertEqual(max(map(len, parts)), 80)
        self.assertEqual("".join(phonemes.split()), "".join("".join(parts).split()))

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
