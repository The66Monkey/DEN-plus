#!/usr/bin/env python3
"""Serial, offline Kokoro audiobook queue for DEN."""

import argparse
import fcntl
import hashlib
import json
import logging
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zipfile


LOG = logging.getLogger("den-audiobooks")
FORMATS = {".epub", ".txt", ".pdf"}
GPU_LIMIT_MIB = 1536
GPU_START_FREE_MIB = 2560
MAX_PHONEME_CHARS = 96
NARRATION_VERSION = "sentence-pauses-v2"
ABBREVIATIONS = {"mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "e.g", "i.e"}


class Deferred(RuntimeError):
    pass


def write_json(path, value):
    temporary = path.with_suffix(".tmp")
    with temporary.open("w") as stream:
        json.dump(value, stream, indent=2)
        stream.flush()
        os.fsync(stream.fileno())
    temporary.replace(path)


def signature(path):
    info = path.stat()
    return [info.st_size, info.st_mtime_ns]


def fingerprint(path, voice, lang):
    digest = hashlib.sha256(f"{NARRATION_VERSION}\0{voice}\0{lang}\0".encode())
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def slug(text):
    return re.sub(r"[^a-zA-Z0-9._-]+", "-", text).strip(".-")[:100] or "book"


def sentences(text):
    start = 0
    for boundary in re.finditer(r"""[.!?]+["'\u2019\u201d)\]]*(?=\s|$)""", text):
        end = boundary.end()
        following = text[end:].lstrip()
        if following and following[0].islower():
            continue
        if boundary.group().startswith(".") and not boundary.group().startswith(".."):
            preceding = re.search(r"[A-Za-z.]+$", text[:boundary.start()])
            word = preceding.group() if preceding else ""
            if word.lower() in ABBREVIATIONS or re.fullmatch(r"(?:[A-Z]\.)*[A-Z]", word):
                continue
        yield text[start:end].strip()
        start = end
    if text[start:].strip():
        yield text[start:].strip()


def phoneme_phrases(phonemes):
    remaining = phonemes.strip()
    while len(remaining) > MAX_PHONEME_CHARS:
        window = remaining[:MAX_PHONEME_CHARS + 1]
        boundaries = list(re.finditer(r"""[,;:\u2014\u2013]["'\u2019\u201d)\]]*(?=\s)""", window))
        preferred = [match.end() for match in boundaries if match.end() <= MAX_PHONEME_CHARS]
        split = preferred[-1] if preferred else remaining.rfind(" ", 0, MAX_PHONEME_CHARS + 1)
        if split <= 0:
            split = MAX_PHONEME_CHARS
        yield remaining[:split].strip()
        remaining = remaining[split:].strip()
    if remaining:
        yield remaining


def narration_segments(text, tokenizer, lang):
    # EPUB and exported prose commonly use one newline per paragraph.
    for paragraph in text.splitlines():
        paragraph = paragraph.strip()
        if not paragraph:
            continue
        parts = list(sentences(paragraph))
        for index, sentence in enumerate(parts):
            phonemes = tokenizer.phonemize(sentence, lang=lang)
            phrases = list(phoneme_phrases(phonemes))
            for phrase_index, phrase in enumerate(phrases):
                ending = phrase.rstrip("\"'\u2019\u201d)] ")
                pause = 0.0
                if ending.endswith(","):
                    pause = 0.12
                elif ending.endswith((";", ":", "\u2014", "\u2013")):
                    pause = 0.20
                if phrase_index == len(phrases) - 1:
                    pause = 0.30
                    if index == len(parts) - 1:
                        pause = 0.60
                yield sentence, phrase, pause


class NarrationTokenizer:
    def __init__(self, tokenizer, lang):
        from phonemizer.backend import EspeakBackend
        from kokoro_onnx.config import VOCAB

        self.tokenizer = tokenizer
        self.lang = lang
        self.vocab = VOCAB
        # The convenience phonemize API loads a new shared library per sentence.
        self.backend = EspeakBackend(lang, preserve_punctuation=True, with_stress=True)

    def phonemize(self, text, lang):
        if lang != self.lang:
            raise ValueError(f"Narration language changed from {self.lang} to {lang}.")
        text = self.tokenizer.normalize_text(text)
        if not text:
            return ""
        phonemes = self.backend.phonemize([text], strip=True)[0]
        # Preserve kokoro-onnx's pronunciation corrections and vocabulary filtering.
        phonemes = phonemes.replace("k\u0259k\u02c8o\u02d0\u0279o\u028a", "k\u02c8o\u028ak\u0259\u0279o\u028a")
        phonemes = phonemes.replace("k\u0259k\u02c8\u0254\u02d0\u0279\u0259\u028a", "k\u02c8\u0259\u028ak\u0259\u0279\u0259\u028a")
        for before, after in (("\u02b2", "j"), ("r", "\u0279"), ("x", "k"), ("\u026c", "l")):
            phonemes = phonemes.replace(before, after)
        phonemes = re.sub(r"(?<=[a-z\u0279\u02d0])(?=h\u02c8\u028cnd\u0279\u026ad)", " ", phonemes)
        phonemes = re.sub(r' z(?=[;:,.!?\u00a1\u00bf\u2014\u2026"\u00ab\u00bb\u201c\u201d ]|$)', "z", phonemes)
        if lang == "en-us":
            phonemes = re.sub(r"(?<=n\u02c8a\u026an)ti(?!\u02d0)", "di", phonemes)
        return "".join(character for character in phonemes if character in self.vocab).strip()


def chapters(source):
    if source.suffix.lower() == ".txt":
        yield source.stem, source.read_text(encoding="utf-8-sig")
    elif source.suffix.lower() == ".epub":
        from kokoro_tts import extract_chapters_from_epub

        extracted = extract_chapters_from_epub(str(source))
        for chapter in extracted:
            yield chapter["title"], chapter["content"]
    elif source.suffix.lower() == ".pdf":
        import pymupdf

        with pymupdf.open(source) as document:
            if document.needs_pass:
                raise ValueError("Encrypted PDF: provide an unlocked, DRM-free input.")
            text_found = False
            for index, page in enumerate(document, 1):
                text = page.get_text().strip()
                if text:
                    text_found = True
                    yield f"Page {index}", re.sub(r"(?<!\n)\n(?!\n)", " ", text)
                else:
                    LOG.warning("PDF page %s has no extractable text; it may need OCR.", index)
            if not text_found:
                raise ValueError("PDF has no extractable text: OCR is needed for scanned pages.")
    else:
        raise ValueError(f"Unsupported format: {source.suffix}")


def gpu_free():
    result = subprocess.run(
        ["nvidia-smi", "--id=" + os.environ.get("NVIDIA_GPU_ID", "0"),
         "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
        check=True, capture_output=True, text=True,
    )
    return int(result.stdout.strip())


def select_device(requested):
    if requested == "cpu":
        return "cpu"
    import onnxruntime as ort
    if "CUDAExecutionProvider" not in ort.get_available_providers() or not shutil.which("nvidia-smi"):
        if requested == "cuda":
            raise RuntimeError("CUDA requested but its runtime or NVIDIA driver is unavailable.")
        LOG.warning("CUDA unavailable: using explicitly allowed CPU fallback.")
        return "cpu"
    available = gpu_free()
    if available < GPU_START_FREE_MIB:
        raise Deferred(f"GPU has {available} MiB free; waiting for {GPU_START_FREE_MIB} MiB. AI remains running.")
    return "cuda"


def create_model(models, device, profile_directory=None):
    import onnxruntime as ort
    from kokoro_onnx import Kokoro

    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    if profile_directory:
        options.enable_profiling = True
        options.profile_file_prefix = str(profile_directory / "onnx-profile")
    providers = ["CPUExecutionProvider"]
    if device == "cuda":
        index = subprocess.run(
            ["nvidia-smi", "--id=" + os.environ.get("NVIDIA_GPU_ID", "0"),
             "--query-gpu=index", "--format=csv,noheader,nounits"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
        providers.insert(0, ("CUDAExecutionProvider", {
            "device_id": index,
            "gpu_mem_limit": GPU_LIMIT_MIB * 1024 * 1024,
            "arena_extend_strategy": "kSameAsRequested",
            "cudnn_conv_algo_search": "HEURISTIC",
            "cudnn_conv_use_max_workspace": "0",
        }))
    class NarrationSession(ort.InferenceSession):
        def run(self, output_names, input_feed, run_options=None):
            if device == "cuda":
                run_options = run_options if run_options is not None else ort.RunOptions()
                # Release temporary CUDA buffers between differently sized text chunks.
                run_options.add_run_config_entry("memory.enable_memory_arena_shrinkage", f"gpu:{index}")
            return super().run(output_names, input_feed, run_options)

    session = NarrationSession(str(models / "kokoro-v1.0.onnx"), options, providers=providers)
    session.disable_fallback()
    if device == "cuda" and "CUDAExecutionProvider" not in session.get_providers():
        raise RuntimeError("CUDA initialization failed. Choose AUDIOBOOKS_DEVICE=cpu explicitly and rerun setup.")
    return Kokoro.from_session(session, str(models / "voices-v1.0.bin"))


def generate(source, destination, models, voice, lang, device, probe=False):
    import numpy as np
    import soundfile as sf

    model = create_model(models, device, destination if probe else None)
    if voice not in model.get_voices():
        raise ValueError(f"Unknown Kokoro voice: {voice}")
    if lang not in model.get_languages():
        raise ValueError(f"Unknown Kokoro language: {lang}")
    tokenizer = NarrationTokenizer(model.tokenizer, lang)
    count = 0
    duration = 0.0
    max_phonemes = 0
    for title, text in chapters(source):
        if not text.strip():
            continue
        count += 1
        LOG.info("Narrating track %s: %s (%s)", count, title, device)
        wav = destination / "track.wav"
        with sf.SoundFile(wav, mode="w", samplerate=24000, channels=1, subtype="PCM_16") as stream:
            for sentence, phonemes, pause in narration_segments(text, tokenizer, lang):
                max_phonemes = max(max_phonemes, len(phonemes))
                if device == "cuda" and gpu_free() < 512:
                    raise Deferred("GPU headroom fell below 512 MiB; restarting this book later.")
                audio, rate = model.create(sentence, voice=voice, speed=1.0, lang=lang, phonemes=phonemes)
                if rate != 24000 or len(audio) == 0 or not np.isfinite(audio).all():
                    raise ValueError("Kokoro produced invalid or empty audio.")
                stream.write(audio)
                silence_frames = round(pause * rate)
                if silence_frames:
                    stream.write(np.zeros(silence_frames, dtype=np.float32))
                duration += (len(audio) + silence_frames) / rate
            if stream.frames == 0:
                raise ValueError(f"Track {title} has no pronounceable text.")
        target = destination / f"{count:04d}-{slug(title)}.mp3"
        subprocess.run(
            ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
             "-i", str(wav), "-codec:a", "libmp3lame", "-b:a", "96k",
             "-metadata", f"title={title}", "-metadata", f"album={source.stem}",
             "-metadata", f"track={count}", str(target)],
            check=True,
        )
        wav.unlink()
        if target.stat().st_size == 0:
            raise ValueError("MP3 encoding produced an empty track.")
    if count == 0:
        raise ValueError("Book has no readable text or chapters.")
    executed = []
    if probe:
        profile = Path(model.sess.end_profiling())
        events = json.loads(profile.read_text())
        executed = sorted({event["args"]["provider"] for event in events
                           if event.get("args", {}).get("provider")})
        profile.unlink()
        if device == "cuda" and "CUDAExecutionProvider" not in executed:
            raise RuntimeError("GPU probe generated audio but executed no CUDA kernels.")
    write_json(destination / "den-narration.json", {
        "voice": voice, "language": lang, "device": device,
        "tracks": count, "audio_seconds": duration, "executed_providers": executed,
        "max_phoneme_characters": max_phonemes,
        "narration_version": NARRATION_VERSION,
    })
    LOG.info("Generated %s tracks, %.1f audio seconds using %s.", count, duration, device)


def queue(args):
    state = args.root / "state"
    state.mkdir(parents=True, exist_ok=True)
    with (state / "queue.lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Deferred("Another audiobook worker owns the queue.")
        if args.retry:
            for record in state.glob("*.json"):
                if json.loads(record.read_text()).get("status") == "failed":
                    record.unlink()
            LOG.info("Cleared failed records for retry; completed books are unchanged.")
            return 0
        records = []
        for source in sorted(args.inbox.iterdir()):
            if source.is_symlink() or not source.is_file() or source.name.startswith(".") or source.suffix.lower() not in FORMATS:
                continue
            before = signature(source)
            if time.time() - before[1] / 1e9 < args.settle:
                continue
            key = fingerprint(source, args.voice, args.lang)
            record = state / f"{key}.json"
            target = args.output / f"{slug(source.stem)}-{key[:12]}"
            if record.exists():
                saved = json.loads(record.read_text())
                if saved["status"] == "failed":
                    records.append(saved)
                    continue
                if saved["status"] == "done" and Path(saved["output"]).is_dir():
                    continue
            if target.is_dir() and (target / "den-narration.json").is_file():
                write_json(record, {"status": "done", "source": source.name, "output": str(target)})
                continue
            try:
                device = select_device(args.device)
                if shutil.disk_usage(args.work).free < 2 * 1024 ** 3:
                    raise Deferred("Less than 2 GiB output-disk space remains.")
                with tempfile.TemporaryDirectory(prefix="book-", dir=args.work) as temporary:
                    staging = Path(temporary)
                    copied = staging / source.name
                    shutil.copyfile(source, copied)
                    if signature(source) != before or fingerprint(copied, args.voice, args.lang) != key:
                        raise Deferred(f"{source.name} changed during copying; waiting for a completed upload.")
                    result = staging / "result"
                    result.mkdir()
                    command = [sys.executable, str(Path(__file__).resolve()), "--convert", str(copied),
                               "--destination", str(result), "--root", str(args.root),
                               "--voice", args.voice, "--lang", args.lang, "--device", device]
                    child = subprocess.run(command, check=False)
                    if child.returncode == 75:
                        raise Deferred(f"GPU became busy while narrating {source.name}.")
                    if child.returncode:
                        error_file = result / "den-error.json"
                        if error_file.is_file():
                            raise RuntimeError(json.loads(error_file.read_text())["error"])
                        raise RuntimeError(f"Conversion exited {child.returncode}; see journal for the exact error.")
                    result.rename(target)
                    write_json(record, {"status": "done", "source": source.name, "output": str(target), "device": device})
                    LOG.info("Published %s", target)
            except Deferred as error:
                LOG.warning("%s", error)
                return 0
            except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
                saved = {"status": "failed", "source": source.name, "error": str(error)}
                write_json(record, saved)
                records.append(saved)
                LOG.error("Failed %s: %s", source.name, error)
        if records:
            LOG.error("%s failed book(s); run sudo den-plus audiobooks-status and audiobooks-retry.", len(records))
            return 1
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("/srv/den/audiobooks"))
    parser.add_argument("--inbox", type=Path, default=Path("/srv/den/media/ebook-inbox"))
    parser.add_argument("--output", type=Path, default=Path("/srv/den/media/audiobooks"))
    parser.add_argument("--work", type=Path, default=Path("/srv/den/media/.audiobooks-work"))
    parser.add_argument("--voice", default=os.environ.get("AUDIOBOOKS_VOICE", "af_heart"))
    parser.add_argument("--lang", default=os.environ.get("AUDIOBOOKS_LANG", "en-us"))
    parser.add_argument("--device", choices=["auto", "cpu", "cuda"], default=os.environ.get("AUDIOBOOKS_DEVICE", "auto"))
    parser.add_argument("--settle", type=int, default=120)
    parser.add_argument("--convert", type=Path)
    parser.add_argument("--destination", type=Path)
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--retry", action="store_true")
    args = parser.parse_args()
    if args.convert:
        if args.destination is None:
            parser.error("--convert requires --destination")
        try:
            generate(args.convert, args.destination, args.root / "models", args.voice, args.lang,
                     select_device(args.device), args.probe)
        except Deferred:
            raise
        except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
            write_json(args.destination / "den-error.json", {"error": str(error)})
            raise
        return 0
    return queue(args)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(levelname)s: %(message)s")
    os.umask(0o022)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        sys.exit(main())
    except Deferred as error:
        LOG.warning("%s", error)
        sys.exit(75)
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        LOG.exception("Audiobook operation failed: %s", error)
        sys.exit(1)
