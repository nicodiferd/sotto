"""Builds the recordings `Sotto --selftest --voice-eval` scores, from the AMI Meeting Corpus.

    uv run --with pyarrow --with soundfile --with numpy --with scipy \
        scripts/voice_eval_prepare.py

The AMI Meeting Corpus is CC BY 4.0 (https://groups.inf.ed.ac.uk/ami/corpus/).
Audio comes from two copies on Hugging Face (`diarizers-community/ami`, whole
meetings; `edinburghcstr/ami`, each headset cut into utterances), word timings
from the corpus's manual annotations 1.6.2. Needs ffmpeg with libopus.

Everything is written under ~/Library/Caches/sotto-eval, never into the repo.
See docs/voice-evaluation.md for what each situation stands for.
"""
import concurrent.futures as futures
import io
import json
import pathlib
import re
import subprocess
import sys
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf
from scipy.signal import fftconvolve

ROOT = pathlib.Path.home() / "Library/Caches/sotto-eval"
HF = ROOT / "ami/hf"
ANNOTATIONS = ROOT / "ami/annotations"
OUT = ROOT / "ami/audio"
RATE = 16_000
NITE = "{http://nite.sourceforge.net/}"
# The corpus files give IB4002 the wrong people: its "female" FIO093 speaks at 110 Hz and
# its "male" MIO091 at 186 Hz, and all four voices match IB4001 in this shuffled order.
RELABEL = {"IB4002": {"MIO091": "FIE038", "MIO092": "MIO091", "FIE038": "FIO093", "FIO093": "MIO092"}}
MANUAL = "https://groups.inf.ed.ac.uk/ami/AMICorpusAnnotations/ami_public_manual_1.6.2.zip"


def download():
    HF.mkdir(parents=True, exist_ok=True)
    ANNOTATIONS.mkdir(parents=True, exist_ok=True)
    wanted = [
        ("diarizers-community/ami", f"{c}/{s}-0000{i}-of-00003.parquet", "full")
        for c in ("sdm", "ihm") for s in ("validation", "test") for i in range(3)
    ]
    wanted += [("edinburghcstr/ami", f"ihm/validation-0000{i}-of-00005.parquet", "utt") for i in range(5)]
    wanted += [("edinburghcstr/ami", f"ihm/test-0000{i}-of-00004.parquet", "utt") for i in range(4)]
    jobs = [(f"https://huggingface.co/datasets/{r}/resolve/main/{p}", HF / f"{k}-{p.replace('/', '-')}")
            for r, p, k in wanted]
    jobs.append((MANUAL, ANNOTATIONS / "ami_public_manual_1.6.2.zip"))

    def fetch(job):
        url, path = job
        if not path.exists():
            part = path.with_suffix(".part")
            urllib.request.urlretrieve(url, part)
            part.rename(path)

    with futures.ThreadPoolExecutor(4) as pool:
        list(pool.map(fetch, jobs))
    if not (ANNOTATIONS / "manual/words").exists():
        zipfile.ZipFile(ANNOTATIONS / "ami_public_manual_1.6.2.zip").extractall(ANNOTATIONS / "manual")


def speakers():
    """meeting -> {annotation letter: person}"""
    tree = ET.parse(ANNOTATIONS / "manual/corpusResources/meetings.xml")
    return {m.get("observation"): {s.get("nxt_agent"): person(m.get("observation"), s.get("global_name"))
                                   for s in m.findall("speaker")}
            for m in tree.iter("meeting")}


def person(meeting, label):
    return RELABEL.get(meeting, {}).get(label, label)


def words(meeting, people):
    out = []
    for letter, person in people.items():
        path = ANNOTATIONS / f"manual/words/{meeting}.{letter}.words.xml"
        if not path.exists():
            continue
        for w in ET.parse(path).getroot().findall("w"):
            if w.get("punc") == "true" or not w.text or not w.get("starttime") or not w.get("endtime"):
                continue
            out.append({"w": w.text, "s": float(w.get("starttime")), "e": float(w.get("endtime")), "p": person})
    return sorted(out, key=lambda w: w["s"])


def room_sound(audio, seed, distance=0.5):
    """What a microphone about a metre away hears: a short synthetic room tail."""
    rng = np.random.default_rng(seed)
    t = np.arange(int(0.35 * RATE)) / RATE
    tail = rng.standard_normal(len(t)) * np.exp(-6.9 * t / 0.35)
    tail *= distance / np.sqrt((tail**2).sum())
    tail[0] = 1
    return fftconvolve(audio, tail)[: len(audio)].astype(np.float32)


def through_a_call(audio):
    """A round trip through Opus at 20 kbit/s, wideband, as call apps send speech."""
    level = np.abs(audio).max() + 1e-9
    pcm = (audio / max(level, 1) * 32767).astype("<i2").tobytes()
    ogg = subprocess.run(
        ["ffmpeg", "-v", "error", "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-i", "-", "-c:a", "libopus",
         "-b:a", "20k", "-application", "voip", "-f", "ogg", "-"], input=pcm, capture_output=True, check=True).stdout
    back = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", "-", "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-"],
        input=ogg, capture_output=True, check=True).stdout
    out = np.frombuffer(back, "<i2").astype(np.float32) / 32768 * max(level, 1)
    return np.pad(out, (0, max(0, len(audio) - len(out))))[: len(audio)]


def save(path, audio, seed):
    # A real microphone is never digitally silent.
    noise = np.random.default_rng(seed).standard_normal(len(audio)).astype(np.float32) * 0.0004
    audio = audio + noise
    peak = np.abs(audio).max()
    sf.write(path, audio / peak * 0.95 if peak > 0.95 else audio, RATE, subtype="PCM_16")


GROUPS = {
    "validation": ["ES2011", "IB40", "IS1008", "TS3004"],
    "test": ["EN2002", "ES2004", "IS1009", "TS3003"],
}


def group(meeting):
    return "IB40" if meeting.startswith("IB40") else meeting[:-1]


def prepare(split, only=()):
    people_of = speakers()
    room = {"sdm": {}, "ihm": {}}
    for kind in room:
        for f in sorted(HF.glob(f"full-{kind}-{split}-*.parquet")):
            for batch in pq.ParquetFile(f).iter_batches(batch_size=1, columns=["audio"]):
                a = batch.to_pylist()[0]["audio"]
                name = a["path"].split(".")[0]
                if only and name not in only:
                    continue
                room[kind][name] = sf.read(io.BytesIO(a["bytes"]), dtype="float32")[0]
    tracks = {m: {} for m in room["sdm"]}
    clips = {m: {} for m in room["sdm"]}
    for f in sorted(HF.glob(f"utt-ihm-{split}-*.parquet")):
        for batch in pq.ParquetFile(f).iter_batches(
                batch_size=200, columns=["meeting_id", "audio", "begin_time", "end_time", "speaker_id"]):
            for r in batch.to_pylist():
                if r["meeting_id"] not in tracks:
                    continue
                who = person(r["meeting_id"], r["speaker_id"])
                audio = sf.read(io.BytesIO(r["audio"]["bytes"]), dtype="float32")[0]
                length = max(len(a) for a in (room["sdm"][r["meeting_id"]], audio))
                track = tracks[r["meeting_id"]].setdefault(who, np.zeros(length, np.float32))
                at = int(round(r["begin_time"] * RATE))
                piece = audio[: max(0, len(track) - at)]
                track[at: at + len(piece)] = piece
                clips[r["meeting_id"]].setdefault(who, []).append((r["begin_time"], audio))

    manifest = []
    groups = GROUPS[split]
    for meeting in sorted(tracks):
        folder = OUT / meeting
        folder.mkdir(parents=True, exist_ok=True)
        everyone = sorted(tracks[meeting])
        turn = groups.index(group(meeting))
        # The same person holds the microphone in every session of a group.
        owner = everyone[turn % len(everyone)]
        beside = everyone[(turn + 1) % len(everyone)]
        t = tracks[meeting]
        length = min(len(room["sdm"][meeting]), len(room["ihm"].get(meeting, room["sdm"][meeting])))
        t = {p: np.pad(a, (0, max(0, length - len(a))))[:length] for p, a in t.items()}
        far = np.sum([t[p] for p in everyone if p != owner], axis=0)
        two = np.sum([t[p] for p in everyone if p not in (owner, beside)], axis=0)
        call = through_a_call(far)
        seed = turn * 100 + ord(meeting[-1])
        save(folder / "far-table.wav", room["sdm"][meeting][:length], seed)
        save(folder / "near-table.wav", room["ihm"][meeting][:length], seed)
        save(folder / "headset.wav", t[owner], seed)
        save(folder / "call.wav", call, seed + 1)
        save(folder / "pair.wav", room_sound(t[owner] + t[beside], seed), seed)
        save(folder / "call-two.wav", through_a_call(two), seed + 1)
        # Speakers instead of headphones: the call comes back 80 ms later, quieter, with the room on it.
        late = np.concatenate([np.zeros(int(0.08 * RATE), np.float32), call])[:length]
        save(folder / "headset-leak.wav", t[owner] + 0.18 * room_sound(late, seed, 0.8), seed)
        # Short solo recordings, standing in for dictations.
        solo = []
        for i, (_, audio) in enumerate(sorted((c for c in clips[meeting][owner] if 5 <= len(c[1]) / RATE <= 25),
                                              key=lambda c: c[0])[:8]):
            save(folder / f"dictation-{i}.wav", audio, seed + i)
            solo.append(f"dictation-{i}.wav")
        ref = words(meeting, people_of[meeting])
        (folder / "words.json").write_text(json.dumps(ref))
        known = {w["p"] for w in ref}
        assert set(everyone) <= known, (meeting, everyone, known)
        # The headset cuts must sit where the whole-meeting recording has them.
        mix, own = room["ihm"][meeting][:length], np.sum(list(t.values()), axis=0)
        a, b = mix[: 600 * RATE], own[: 600 * RATE]
        lag = np.argmax(fftconvolve(a, b[::-1])) - (len(b) - 1)
        manifest.append({"id": meeting, "split": split, "group": group(meeting), "owner": owner, "beside": beside,
                         "people": everyone, "seconds": length / RATE, "dictations": solo, "lag": int(lag)})
        print(split, meeting, f"{length / RATE / 60:.0f} min", everyone, "owner", owner, "lag", lag, len(solo), flush=True)
    return manifest


def main():
    download()
    OUT.mkdir(parents=True, exist_ok=True)
    only = tuple(sys.argv[1:])  # meeting ids, to rebuild just those
    splits = [s for s in GROUPS if not only or any(group(m) in GROUPS[s] for m in only)]
    with futures.ProcessPoolExecutor(2) as pool:
        parts = list(pool.map(prepare, splits, [only] * len(splits)))
    path = OUT / "manifest.json"
    built = {e["id"]: e for e in (json.loads(path.read_text()) if only and path.exists() else [])}
    built.update({e["id"]: e for part in parts for e in part})
    path.write_text(json.dumps([built[k] for k in sorted(built)], indent=1))


if __name__ == "__main__":
    main()
