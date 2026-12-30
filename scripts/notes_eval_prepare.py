#!/usr/bin/env python3
"""Turns the AMI meetings with human summaries into one file for `--bench notes`.

AMI corpus, manual annotations 1.6.2, CC BY 4.0 (University of Edinburgh and
partners). Reads only what is already in ~/Library/Caches/sotto-eval/ami and
writes ~/Library/Caches/sotto-eval/notes/ami.json. Nothing of it belongs in the
repository. Run with: python3 -I scripts/notes_eval_prepare.py
"""
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path.home() / "Library/Caches/sotto-eval"
AMI = ROOT / "ami/annotations/manual"
NITE = "{http://nite.sourceforge.net/}"
# AMI speakers are codes and its minutes name roles, so each role gets a made-up name.
NAMES = {"PM": "Paula", "ID": "Ivan", "UI": "Uma", "ME": "Martin"}
SPARE = ["Paula", "Ivan", "Uma", "Martin", "Olga"]
ROLES = {
    "PM": r"project manager",
    "ID": r"industrial designer",
    "UI": r"user interface(?: designer| specialist)?|interface (?:designer|specialist|expert)",
    "ME": r"marketing (?:expert|specialist|manager)",
}


def words_of(meeting, agent):
    """The words one person said, by id, in order."""
    path = AMI / f"words/{meeting}.{agent}.words.xml"
    found = []
    for node in ET.parse(path).getroot():
        text = node.text if node.tag == "w" else None
        start, end = node.get("starttime"), node.get("endtime")
        found.append((node.get(NITE + "id"), float(start) if start else None, float(end) if end else None, text, node.get("punc") == "true"))
    return found


def lines_of(words, speaker):
    """Cut the way Sotto hears it: at a pause, or once a sentence is long enough."""
    lines, text, start, last = [], "", 0.0, 0.0

    def close():
        nonlocal text
        if text:
            lines.append({"speaker": speaker, "start": start, "end": last, "text": text})
        text = ""

    for _, begin, end, word, is_mark in words:
        if word is None or begin is None:
            continue
        if is_mark:
            text += word
            if word in ".?!" and len(text.split()) > 25:
                close()
            continue
        if text and begin - last > 1.0:
            close()
        if not text:
            start = begin
        text = f"{text} {word}" if text else word
        last = end or begin
    close()
    return lines


def ids(href):
    file, _, rest = href.partition("#")
    found = re.findall(r"id\(([^)]+)\)", rest)
    return file, found[0], found[-1]


def spans(meeting, words):
    """Where in the meeting each human sentence comes from, by sentence id."""
    path = AMI / f"extractive/{meeting}.summlink.xml"
    if not path.exists():
        return {}
    acts = {}
    for agent, own in words.items():
        order = {word[0]: at for at, word in enumerate(own)}
        file = AMI / f"dialogueActs/{meeting}.{agent}.dialog-act.xml"
        if not file.exists():
            continue
        for act in ET.parse(file).getroot():
            for child in act.findall(NITE + "child"):
                _, first, last = ids(child.get("href"))
                if first in order and last in order:
                    part = [w for w in own[order[first]:order[last] + 1] if w[1] is not None]
                    if part:
                        acts[act.get(NITE + "id")] = [part[0][1], part[-1][2] or part[-1][1]]
    found = {}
    for link in ET.parse(path).getroot():
        said, human = None, None
        for pointer in link.findall(NITE + "pointer"):
            _, target, _ = ids(pointer.get("href"))
            if pointer.get("role") == "extractive":
                said = target
            else:
                human = target
        if human and said in acts:
            found.setdefault(human, []).append(acts[said])
    return found


def heard(meeting, reference):
    """What Sotto's speech model heard, each word with the person who really said it."""
    chunks = []
    for name in ("headset", "call"):
        # The present speech model and cutting, or else what 0.3 heard.
        path = next((p for p in (ROOT / f"cache/{meeting}/{name}{kind}.words.json" for kind in (".ultra.close", "")) if p.exists()), None)
        if path is None:
            return None
        chunks += json.loads(path.read_text())
    spoken = sorted((w[1], w[2] or w[1], speaker) for speaker, own in reference.items() for w in own if w[1] is not None and w[3] and not w[4])
    lines = []
    at = 0
    for chunk in sorted(chunks, key=lambda c: c["start"]):
        while at < len(spoken) and spoken[at][1] < chunk["start"] - 20:
            at += 1
        near = []
        for one in spoken[at:]:
            if one[0] > chunk["end"] + 1:
                break
            near.append(one)
        if not near:
            continue
        current = None
        for word, time in zip(chunk["text"].split(), chunk["words"]):
            middle = chunk["start"] + (time["start"] + time["end"]) / 2
            who = min(near, key=lambda one: max(one[0] - middle, middle - one[1], 0))[2]
            if current and current["speaker"] == who:
                current["text"] += " " + word
                current["end"] = chunk["start"] + time["end"]
            else:
                current = {"speaker": who, "start": chunk["start"] + time["start"], "end": chunk["start"] + time["end"], "text": word}
                lines.append(current)
    return sorted(lines, key=lambda line: line["start"])


def main():
    if not AMI.exists():
        sys.exit(f"no AMI annotations in {AMI}")
    manifest = {entry["id"]: entry for entry in json.loads((ROOT / "ami/audio/manifest.json").read_text())}
    people = {}
    for node in ET.parse(AMI / "corpusResources/meetings.xml").getroot().iter("meeting"):
        people[node.get("observation")] = (node.get("dateOnly"), [(s.get("nxt_agent"), s.get("global_name"), s.get("role")) for s in node.iter("speaker")])
    result = []
    for path in sorted((AMI / "abstractive").glob("*.abssumm.xml")):
        meeting = path.name.split(".")[0]
        date, speakers = people.get(meeting, ("", []))
        speakers = [s for s in speakers if (AMI / f"words/{meeting}.{s[0]}.words.xml").exists()]
        entry = manifest.get(meeting)
        split = {"test": "test", "validation": "dev"}.get(entry["split"], "text") if entry else "text"
        owner = entry["owner"] if entry else next((s[1] for s in speakers if s[2] == "PM"), speakers[0][1])
        names, keys, spare = {}, {}, list(SPARE)
        number = 0
        for agent, code, role in speakers:
            name = NAMES.get(role) or spare.pop(0)
            if code == owner:
                key = "me"
                name = "Me"
            else:
                number += 1
                key = f"s{number}"
            names[key], keys[agent] = name, key
        words = {agent: words_of(meeting, agent) for agent, _, _ in speakers}
        called = {role: names[keys[agent]] for agent, _, role in speakers if role in ROLES}

        def named(text):
            for role, pattern in ROLES.items():
                if role in called:
                    text = re.sub(rf"\b(?:the )?(?:{pattern})\b", called[role], text, flags=re.I)
            return " ".join(text.split())

        where = spans(meeting, words)
        human = {}
        root = ET.parse(path).getroot()
        for kind in ("abstract", "actions", "decisions", "problems"):
            human[kind] = [
                {"text": named(s.text), "spans": where.get(s.get(NITE + "id"), [])}
                for block in root.iter(kind) for s in block.iter("sentence")
                if s.text and s.text.strip() and not re.fullmatch(r"\W*(\*?na\*?|n/a|none)\W*", s.text.strip(), re.I)]
        lines = sorted((line for agent in words for line in lines_of(words[agent], keys[agent])), key=lambda line: line["start"])
        one = {"id": meeting, "split": split, "date": date, "names": names, "lines": lines, **human}
        if entry:
            one["heard"] = heard(meeting, {keys[a]: w for a, w in words.items()})
        result.append(one)
    out = ROOT / "notes"
    out.mkdir(exist_ok=True)
    (out / "ami.json").write_text(json.dumps(result))
    for split in ("dev", "test", "text"):
        own = [m for m in result if m["split"] == split]
        print(split, len(own), "meetings", {k: sum(len(m[k]) for m in own) for k in ("abstract", "actions", "decisions", "problems")},
              "heard", sum(bool(m.get("heard")) for m in own), "median words", sorted(sum(len(l["text"].split()) for l in m["lines"]) for m in own)[len(own) // 2])


main()
