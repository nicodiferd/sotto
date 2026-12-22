"""Where the limits in `VoiceDecider.Tuning` and `CadenceMatch` come from.

    uv run --with numpy scripts/voice_eval_calibrate.py

Reads what `Sotto --selftest --voice-eval listen --split validation` heard and
compares every voice with the same and with other people in other meetings.
Development meetings only. See docs/voice-evaluation.md.
"""
import collections
import json
import pathlib
import re

import numpy as np

ROOT = pathlib.Path.home() / "Library/Caches/sotto-eval"
FILES = "far-table near-table headset call pair call-two headset-leak".split()
MEASURES = ["speaking rate", "pause length", "pause frequency", "pitch", "pitch range", "pitch movement",
            "loudness spread", "loudness rhythm", "turn length"]


def key(text):
    return re.sub(r"[^a-z0-9]", "", text.lower())


def who_said(heard, reference):
    """Each heard word's speaker: same word, nearest in time, within a second."""
    places = collections.defaultdict(list)
    for i, w in enumerate(reference):
        places[key(w["w"])].append(i)
    pairs = sorted((abs((reference[i]["s"] + reference[i]["e"]) / 2 - middle), h, i)
                   for h, (text, middle) in enumerate(heard) for i in places[key(text)])
    used, out = set(), [None] * len(heard)
    for distance, h, i in pairs:
        if distance < 1 and out[h] is None and i not in used:
            out[h] = reference[i]["p"]
            used.add(i)
    return out


def center(prints):
    x = np.array([p["vector"] for p in prints])
    w = np.array([min(p["end"] - p["start"], 5) for p in prints])
    c = (x * w[:, None]).sum(0)
    c /= np.linalg.norm(c)
    if len(x) >= 4:
        fit = x @ c
        keep = fit >= np.sort(fit)[int(len(fit) * 0.3)]
        c = (x[keep] * w[keep, None]).sum(0)
        c /= np.linalg.norm(c)
    return c


def features(c):
    log = lambda name, low: np.log(max(c[name], low))
    return np.array([c["rate"], log("pauseLength", .05), log("pauseRate", .5), c["pitch"], log("pitchRange", .5),
                     log("pitchMovement", 1), c["loudnessSpread"], c["beat"], log("turnLength", .3)])


def voices():
    for entry in json.loads((ROOT / "ami/audio/manifest.json").read_text()):
        if entry["split"] != "validation":
            continue
        reference = json.loads((ROOT / f"ami/audio/{entry['id']}/words.json").read_text())
        for file in FILES:
            heard = json.loads((ROOT / f"cache/{entry['id']}/{file}.heard.json").read_text())
            chunks = json.loads((ROOT / f"cache/{entry['id']}/{file}.words.json").read_text())
            words = [(t, c["start"] + (w["start"] + w["end"]) / 2) for c in chunks
                     for t, w in zip(c["text"].split(), c["words"])]
            activity = np.array(heard["track"]["activity"], dtype=np.uint8)
            counts = collections.defaultdict(collections.Counter)
            for (_, middle), person in zip(words, who_said(words, reference)):
                frame = int(middle / 0.02)
                if person and activity.size and frame < activity.shape[1] and activity[:, frame].max() >= 128:
                    counts[int(activity[:, frame].argmax())][person] += 1
            for voice, count in counts.items():
                person, most = count.most_common(1)[0]
                cadence, prints = heard["cadence"][voice], heard["track"]["prints"][voice]
                # Voices that are clearly one person, with enough speech to measure.
                if most > 0.85 * sum(count.values()) and cadence["seconds"] >= 30 and prints:
                    yield entry["id"], person, features(cadence), center(prints)


def equal_error(same, different):
    same, different = np.sort(same), np.sort(different)
    limits = np.unique(np.concatenate([same, different]))
    missed = np.searchsorted(same, limits) / len(same)
    wrong = 1 - np.searchsorted(different, limits) / len(different)
    at = np.argmin(np.abs(missed - wrong))
    return (missed[at] + wrong[at]) / 2


def main():
    meetings, people, x, prints = zip(*voices())
    meetings, people, x, prints = np.array(meetings), np.array(people), np.array(x), np.array(prints)
    i, j = np.triu_indices(len(people), 1)
    apart = meetings[i] != meetings[j]
    i, j = i[apart], j[apart]
    same = people[i] == people[j]

    sound = (prints[i] * prints[j]).sum(1)
    print(f"{len(people)} voices of {len(set(people))} people, {same.sum()} pairs of one person, {(~same).sum()} of two")
    print(f"prints: one person at least {sound[same].min():.2f} (1% below {np.percentile(sound[same], 1):.2f}), "
          f"two people at most {sound[~same].max():.2f} (1% above {np.percentile(sound[~same], 99):.2f}), "
          f"equal error {equal_error(sound[same], sound[~same]):.1%}")

    within = np.sqrt(((x[i[same]] - x[j[same]]) ** 2).mean(0) / 2)
    between = np.array([x[people == p].mean(0) for p in sorted(set(people))]).std(0, ddof=1)
    for name, w, b in zip(MEASURES, within, between):
        print(f"{name:16} within one person {w:.3f}, between people {b:.3f}")
    one = 2 * within**2
    two = one + 2 * between**2
    evidence = (0.5 * (np.log(two / one) + (x[i] - x[j]) ** 2 * (1 / two - 1 / one))).sum(1)
    print(f"cadence: equal error {equal_error(evidence[same], evidence[~same]):.1%}")


if __name__ == "__main__":
    main()
