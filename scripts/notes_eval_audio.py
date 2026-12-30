"""Fetches the recordings behind `--bench notes --input heard`: 11 of the AMI test meetings.

    uv run --with pyarrow --with numpy --with soundfile --with scipy scripts/notes_eval_audio.py

A small stand-in for voice_eval_prepare.py, which needs far more room on the
disk (this takes 0.6 GB). AMI Meeting Corpus, CC BY 4.0
(https://groups.inf.ed.ac.uk/ami/corpus/), from the copy `diarizers-community/ami`
on Hugging Face: all headsets of a meeting mixed into one recording. Where only
the owner talks it is the microphone, everything else is the call, through Opus.
Also writes the manifest notes_eval_prepare.py takes the split and the owner from.
Everything goes to ~/Library/Caches/sotto-eval, never into the repo. After it:

    Sotto --selftest --bench notes --step hear --cutting close
    python3 -I scripts/notes_eval_prepare.py
"""
import io
import json
import subprocess
import zipfile

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf

import voice_eval_prepare as voice

COPY = "https://huggingface.co/datasets/diarizers-community/ami/resolve/main/ihm/test-0000{}-of-00003.parquet"


def fetch(url, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        part = path.with_suffix(".part")
        subprocess.run(["curl", "-sSfL", "--retry", "3", "-o", part, url], check=True)
        part.rename(path)


def manifest():
    """Every meeting of the two splits, with the owner voice_eval_prepare.py gives it."""
    entries = []
    for meeting, people in sorted(voice.speakers().items()):
        for split, groups in voice.GROUPS.items():
            if voice.group(meeting) in groups:
                everyone = sorted(people.values())
                turn = groups.index(voice.group(meeting))
                entries.append({
                    "id": meeting, "split": split, "group": voice.group(meeting), "owner": everyone[turn % len(everyone)],
                    "beside": everyone[(turn + 1) % len(everyone)], "people": everyone, "seconds": 0, "dictations": []})
    return entries


def talking(spoken, length):
    mask = np.zeros(length, bool)
    for word in spoken:
        mask[max(0, int((word["s"] - 0.2) * voice.RATE)): int((word["e"] + 0.2) * voice.RATE)] = True
    return mask


def main():
    fetch(voice.MANUAL, voice.ANNOTATIONS / "ami_public_manual_1.6.2.zip")
    if not (voice.ANNOTATIONS / "manual/words").exists():
        zipfile.ZipFile(voice.ANNOTATIONS / "ami_public_manual_1.6.2.zip").extractall(voice.ANNOTATIONS / "manual")
    voice.OUT.mkdir(parents=True, exist_ok=True)
    entries = manifest()
    path = voice.OUT / "manifest.json"
    if not path.exists():
        path.write_text(json.dumps(entries, indent=1))
    owners = {e["id"]: e["owner"] for e in entries}
    for number in (0, 1):
        shard = voice.HF / f"full-ihm-test-0000{number}-of-00003.parquet"
        fetch(COPY.format(number), shard)
        for batch in pq.ParquetFile(shard).iter_batches(batch_size=1, columns=["audio"]):
            one = batch.to_pylist()[0]["audio"]
            meeting = one["path"].split(".")[0]
            folder = voice.OUT / meeting
            if (folder / "call.wav").exists():
                continue
            folder.mkdir(parents=True, exist_ok=True)
            audio = sf.read(io.BytesIO(one["bytes"]), dtype="float32")[0]
            said = voice.words(meeting, voice.speakers()[meeting])
            owner = talking([w for w in said if w["p"] == owners[meeting]], len(audio))
            others = talking([w for w in said if w["p"] != owners[meeting]], len(audio))
            voice.save(folder / "headset.wav", np.where(owner & ~others, audio, 0).astype(np.float32), 1)
            voice.save(folder / "call.wav", voice.through_a_call(np.where(others, audio, 0).astype(np.float32)), 2)
            print(meeting, f"{len(audio) / voice.RATE / 60:.0f} min", flush=True)


if __name__ == "__main__":
    main()
