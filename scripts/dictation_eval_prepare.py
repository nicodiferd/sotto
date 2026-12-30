"""Builds the clips `Sotto --selftest --bench dictation` scores.

    uv run --with pyarrow --with soundfile --with numpy --with scipy \
        scripts/dictation_eval_prepare.py

About 590 clips of public or made-up speech, half to tune on and half for a final
number, written as 16 kHz mono WAV with a manifest under
~/Library/Caches/sotto-eval/dictation, never into the repo.

Sources, each pinned to a commit and all usable without an account:
- Claude-Dictations, AI-Interactions-Sentences, Dev-Stack-Sentences and
  Whispered-Sentences by Daniel Rosehill, CC BY 4.0. One Irish speaker, on a phone.
  Only the clips that are used are fetched (the index names each clip's bytes).
- VoiceCodeBench by BeSimple AI: text MIT, audio free to use but never for voice cloning.
- AMI Meeting Corpus headset clips, CC BY 4.0, from `voice_eval_prepare.py`.
- DEMAND noise (Thiemann, Ito, Vincent), CC BY 4.0, zenodo.org/records/1227121.
- Sentences in `dictation_eval_sample.py`, read by the voices that come with macOS.
See docs/dictation-evaluation.md for what each set stands for.
"""
import concurrent.futures as futures
import io
import json
import pathlib
import random
import re
import subprocess
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf
from scipy.signal import resample_poly

from dictation_eval_sample import FORMS, PAIRS, SWEARING

EVAL = pathlib.Path.home() / "Library/Caches/sotto-eval"
ROOT = EVAL / "dictation"
RAW = ROOT / "raw"
OUT = ROOT / "audio"
RATE = 16_000
HUB = "https://huggingface.co/datasets"
READ_ALOUD = {
    "talk": ("Hebrish/Claude-Dictations", "3e33c4cc5bac7a7deec6e05d47fccca7d5a4aa58"),
    "ai": ("danielrosehill/AI-Interactions-Sentences", "1711293f1caeb05114e449b42bffcb7a738b9137"),
    "stack": ("Hebrish/Dev-Stack-Sentences", "ec30d23dc8db2e53ef7a66333738007316327d31"),
    "whisper": ("Hebrish/Whispered-Sentences", "30f7625d1397cd7f1df29bf83eae2a5d730bf5e4"),
}
# Only its words are used, to fill the Directory with terms nobody says.
MORE_WORDS = ("danielrosehill/Personal-Vocabulary-Sentences", "f5b09c6456c899f7d2b67a3d841aedd85d7aa2e5")
CODE = ("besimple-ai/voice-code-bench", "8edfa398aa5575816d940793e4e2b8c6430184da")
NOISE = {"cafe": "PCAFETER", "kitchen": "DKITCHEN"}
VOICES = ["Samantha", "Daniel", "Karen", "Rishi", "Moira", "Tessa", "Aman", "Tara"]
SPLITS = ("tuning", "final")
# Clips per split.
COUNT = {"talk": 25, "jargon": 70, "code": 35, "accents": 45, "whisper": 30, "quiet": 20, "noise": 20, "silence": 12}
DISTRACTORS = 200


def fetch(url, path, span=None):
    if path.exists():
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url)
    if span:
        request.add_header("Range", f"bytes={span[0]}-{span[0] + span[1] - 1}")
    with urllib.request.urlopen(request, timeout=120) as reply:
        data = reply.read()
    if span and len(data) != span[1]:
        raise RuntimeError(f"asked {url} for {span[1]} bytes, got {len(data)}")
    part = path.with_suffix(".part")
    part.write_bytes(data)
    part.rename(path)
    return path


def lines(path):
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def load(path):
    audio, rate = sf.read(path, dtype="float32", always_2d=True)
    audio = audio.mean(axis=1)
    if rate != RATE:
        divisor = np.gcd(rate, RATE)
        audio = resample_poly(audio, RATE // divisor, rate // divisor).astype(np.float32)
    return audio


def level(audio):
    """Loudness of the speech: the louder half of its 20 ms frames."""
    n = len(audio) // 320
    frames = np.sqrt((audio[: n * 320].reshape(n, 320) ** 2).mean(axis=1))
    return float(np.sqrt((np.sort(frames)[n // 2:] ** 2).mean())) + 1e-9


class Manifest:
    def __init__(self):
        self.rows = []

    def add(self, split, name, index, audio, text, **more):
        clip = f"{split}-{name}-{index:03d}"
        peak = np.abs(audio).max() if len(audio) else 0
        sf.write(OUT / f"{clip}.wav", audio / peak * 0.98 if peak > 0.98 else audio, RATE, subtype="PCM_16")
        self.rows.append({"id": clip, "split": split, "set": name, "text": text,
                          "seconds": round(len(audio) / RATE, 2), **more})


def read_aloud(key):
    """Every usable take of one of Daniel Rosehill's sets, one per sentence."""
    repo, commit = READ_ALOUD[key]
    seen, takes = set(), []
    for part in ("train", "test"):
        for take in lines(fetch(f"{HUB}/{repo}/resolve/{commit}/meta/{part}.jsonl", RAW / key / f"{part}.jsonl")):
            text = take["text"]
            odd = any(take.get(k) for k in ("verbatim_text", "aside_text", "clipped", "notes", "noise_flags", "hebrew_pronunciation"))
            if odd or take["sentence_id"] in seen or re.search(r"[^\x00-\x7f]", text):
                continue
            seen.add(take["sentence_id"])
            takes.append({**take, "repo": repo, "commit": commit, "key": key})
    return takes


def audio_of(take):
    url = f"{HUB}/{take['repo']}/resolve/{take['commit']}/{take['shard']}"
    name = pathlib.Path(take["audio_path"]).name
    return load(fetch(url, RAW / take["key"] / name, (take["audio_offset"], take["audio_length"])))


def native_languages():
    tree = ET.parse(EVAL / "ami/annotations/manual/corpusResources/participants.xml")
    return {p.get("{http://nite.sourceforge.net/}id"): p.get("native_language") for p in tree.getroot()}


def accents(rng, split, count):
    """Spontaneous speech of 3 to 15 s, as even as possible over people."""
    languages, people = native_languages(), {}
    for path in sorted((EVAL / "ami/hf").glob(f"utt-ihm-{'validation' if split == 'tuning' else 'test'}-*.parquet")):
        table = pq.ParquetFile(path)
        at = 0
        for batch in table.iter_batches(500, columns=["meeting_id", "text", "begin_time", "end_time", "speaker_id"]):
            for row in batch.to_pylist():
                length = row["end_time"] - row["begin_time"]
                # IB4002 has the wrong people and poor word times.
                if 3 <= length <= 15 and len(row["text"].split()) >= 6 and row["meeting_id"] != "IB4002":
                    people.setdefault(row["speaker_id"], []).append((path, at, row))
                at += 1
    names = sorted(people)
    rng.shuffle(names)
    for name in names:
        rng.shuffle(people[name])
    picked = [people[name][turn] for turn in range(count) for name in names if turn < len(people[name])][:count]
    by_file = {}
    for path, at, row in picked:
        by_file.setdefault(path, {})[at] = row
    for path, wanted in by_file.items():
        at = 0
        for batch in pq.ParquetFile(path).iter_batches(100, columns=["audio"]):
            for index in range(batch.num_rows):
                if at in wanted:
                    row = wanted[at]
                    sound = batch.column(0)[index].as_py()["bytes"]
                    yield load(io.BytesIO(sound)), row["text"].lower(), row["speaker_id"], languages.get(row["speaker_id"]) or "unknown"
                at += 1


def spoken(text, voice):
    with tempfile.TemporaryDirectory() as folder:
        path = pathlib.Path(folder) / "said.wav"
        subprocess.run(["say", "-v", voice, "-o", path, "--file-format=WAVE", "--data-format=LEI16@22050", text], check=True)
        return load(path)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    manifest, rng = Manifest(), random.Random(20261226)

    # Dictated prompts, whispered sentences, and jargon with the word each sentence is about.
    takes = {key: read_aloud(key) for key in READ_ALOUD}
    for group in takes.values():
        rng.shuffle(group)
    jargon, used = [], set()
    for take in [t for pair in zip(takes["ai"], takes["stack"]) for t in pair] + takes["ai"]:
        terms = [t for t in take["target_terms"] if t.lower() in take["text"].lower()]
        # A word everybody knows how to spell tests nothing: it needs a capital inside, a dot, a digit or a name.
        named = [t for t in terms if re.search(r"[A-Z0-9._-]", t)]
        if named and not used & {t.lower() for t in named}:
            used |= {t.lower() for t in named}
            jargon.append({**take, "terms": named})
    wanted = {"talk": [t for t in takes["talk"] if 5 <= t["duration_s"] <= 60], "jargon": jargon,
              "whisper": takes["whisper"]}
    chosen = {(s, k): v[i * COUNT[k]: (i + 1) * COUNT[k]] for k, v in wanted.items() for i, s in enumerate(SPLITS)}
    # Clean clips that no other set uses, to make quiet and noisy ones from.
    spare = jargon[2 * COUNT["jargon"]:]
    code_url = f"{HUB}/{CODE[0]}/resolve/{CODE[1]}/data"
    code = lines(fetch(f"{code_url}/metadata.jsonl", RAW / "code/metadata.jsonl"))
    everybody = sorted({c["speaker"]["id"] for c in code})
    rng.shuffle(everybody)
    for i, split in enumerate(SPLITS):
        half = set(everybody[i::2])
        pool = [c for c in code if c["speaker"]["id"] in half]
        rng.shuffle(pool)
        chosen[split, "code"] = pool[: COUNT["code"]]
        chosen[split, "spare"] = spare[i::2][: COUNT["quiet"] + COUNT["noise"]]
        if len(chosen[split, "spare"]) < COUNT["quiet"] + COUNT["noise"]:
            raise RuntimeError(f"only {len(spare)} clips left for the quiet and noisy sets")

    print("fetching clips")
    with futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(audio_of, [t for (_, k), v in chosen.items() if k != "code" for t in v]))
        list(pool.map(lambda c: fetch(f"{code_url}/{c['file_name']}", RAW / "code" / pathlib.Path(c["file_name"]).name),
                      [c for (_, k), v in chosen.items() if k == "code" for c in v]))
        places = dict(zip(NOISE, pool.map(
            lambda n: fetch(f"https://zenodo.org/records/1227121/files/{n}_16k.zip?download=1", RAW / "noise" / f"{n}.zip"),
            NOISE.values())))
    noise = {}
    for name, path in places.items():
        with zipfile.ZipFile(path) as archive:
            noise[name] = load(io.BytesIO(archive.read(next(n for n in archive.namelist() if n.endswith("ch01.wav")))))

    terms = {split: [] for split in SPLITS}
    numbers = np.random.default_rng(4)
    for s, split in enumerate(SPLITS):
        print("writing", split)
        for i, take in enumerate(chosen[split, "talk"]):
            manifest.add(split, "talk", i, audio_of(take), take["text"], speaker="read-aloud")
        for i, take in enumerate(chosen[split, "whisper"]):
            manifest.add(split, "whisper", i, audio_of(take), take["text"], speaker="read-aloud")
        for i, take in enumerate(chosen[split, "jargon"]):
            manifest.add(split, "jargon", i, audio_of(take), take["text"], terms=take["terms"], speaker="read-aloud")
            terms[split] += take["terms"]
        for i, clip in enumerate(chosen[split, "code"]):
            audio = load(RAW / "code" / pathlib.Path(clip["file_name"]).name)
            manifest.add(split, "code", i, audio, clip["transcripts"]["canonical"], spoken=clip["transcripts"]["acoustic"],
                         speaker=clip["speaker"]["id"],
                         entities=[{k: e[k] for k in ("type", "acoustic", "canonical")} for e in clip["entities"]])
        for i, (audio, text, who, language) in enumerate(accents(rng, split, COUNT["accents"])):
            manifest.add(split, "accents", i, audio, text, speaker=who, language=language)

        # Half of each noise recording belongs to each split.
        def noise_cut(place, length):
            sound = noise[place]
            half = len(sound) // 2
            start = s * half + int(numbers.integers(0, half - length))
            return sound[start: start + length]

        extra = chosen[split, "spare"]
        for i, take in enumerate(extra[: COUNT["quiet"]]):
            audio, drop = audio_of(take), 30 if i % 2 else 20
            # The voice sinks towards a fixed, quiet room, as it does on a real microphone.
            quiet = audio * (0.05 / level(audio)) * 10 ** (-drop / 20)
            quiet += numbers.standard_normal(len(audio)).astype(np.float32) * 0.00025
            manifest.add(split, "quiet", i, quiet, take["text"], terms=take["terms"], speaker="read-aloud", drop=drop)
            terms[split] += take["terms"]
        for i, take in enumerate(extra[COUNT["quiet"]: COUNT["quiet"] + COUNT["noise"]]):
            audio, place, ratio = audio_of(take), list(NOISE)[i % 2], (10, 5)[i // 2 % 2]
            behind = noise_cut(place, len(audio))
            mixed = audio + behind * (level(audio) / level(behind)) * 10 ** (-ratio / 20)
            manifest.add(split, "noise", i, mixed, take["text"], terms=take["terms"], speaker="read-aloud", place=place, snr=ratio)
            terms[split] += take["terms"]
        for i in range(COUNT["silence"]):
            length = int(RATE * (1, 3, 8)[i % 3])
            if i % 4 == 3:
                audio = numbers.standard_normal(length).astype(np.float32) * 0.0006
            else:
                behind = noise_cut(list(NOISE)[i % 2], length)
                audio = behind * (0.01, 0.03)[i // 2 % 2] / level(behind)
            manifest.add(split, "silence", i, audio, "")

        def said(index, text):
            return spoken(text, VOICES[(index * 3 + s) % len(VOICES)])

        for i, text in enumerate(SWEARING[s::2]):
            manifest.add(split, "swearing", i, said(i, text), text)
        for i, (word, note, with_it, without, sound) in enumerate(PAIRS[s::2]):
            manifest.add(split, "names", i, said(i, with_it.replace(word, sound or word)), with_it, terms=[word])
            manifest.add(split, "alike", i, said(i + 1, without), without, near=[word])
            terms[split].append(word)
        for i, (sound, text, place) in enumerate(FORMS[s::2]):
            manifest.add(split, "forms", i, said(i, sound), text, spoken=sound, app=place)

    # One Directory per split and group: every word its clips are about, filled up with
    # words nobody says in them. 250 is all the app listens for, so big splits get several.
    notes = {word: note for word, note, *_ in PAIRS}
    repo, commit = MORE_WORDS
    others = lines(fetch(f"{HUB}/{repo}/resolve/{commit}/meta/train.jsonl", RAW / "words" / "train.jsonl"))
    bank = sorted({t for take in takes["ai"] + takes["stack"] + others for t in take["target_terms"]
                   if re.search(r"[A-Z]", t) and t.isascii()}
                  - set(terms["tuning"]) - set(terms["final"]))
    said_somewhere = " ".join(r["text"].lower() for r in manifest.rows)
    bank = [t for t in bank if t.lower() not in said_somewhere and len(t) >= 4]
    directories = {}
    for split in SPLITS:
        about = list(dict.fromkeys(terms[split]))
        groups = [about[i::3] for i in range(3)]
        for g, group in enumerate(groups):
            fill = random.Random(g).sample(bank, min(DISTRACTORS, len(bank)))
            directories[f"{split}-{g}"] = [{"text": t, "note": notes.get(t, "")} for t in group + fill]
        home = {t: g for g, group in enumerate(groups) for t in group}
        for i, row in enumerate(r for r in manifest.rows if r["split"] == split):
            about_it = row.get("terms") or row.get("near")
            row["directory"] = f"{split}-{home[about_it[0]] if about_it else i % 3}"
    (ROOT / "manifest.json").write_text(json.dumps({"clips": manifest.rows, "directories": directories}, indent=1))
    for split in SPLITS:
        mine = [r for r in manifest.rows if r["split"] == split]
        print(split, len(mine), "clips", round(sum(r["seconds"] for r in mine) / 60, 1), "min",
              {k: sum(r["set"] == k for r in mine) for k in dict.fromkeys(r["set"] for r in mine)})
    print("Directory sizes", {k: len(v) for k, v in directories.items()}, "distractors to choose from", len(bank))


if __name__ == "__main__":
    main()
