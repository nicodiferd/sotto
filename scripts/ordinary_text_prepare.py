"""Collects ordinary English for `Sotto --selftest --bench ordinary`.

    uv run scripts/ordinary_text_prepare.py

Nobody in these texts dictates code, so nearly every change a rule makes to them is
wrong. One text per line in ~/Library/Caches/sotto-eval/ordinary, never into the repo:
- meetings: everything said in the AMI Meeting Corpus, with its marks (CC BY 4.0,
  fetched by voice_eval_prepare.py)
- heard: the same kind of talk as Sotto's speech model writes it (from --voice-eval listen)
- questions: Disfl-QA, asked with and without stumbling (CC BY 4.0)
- prompts: sentences dictated to coding agents by Daniel Rosehill (CC BY 4.0, fetched by
  dictation_eval_prepare.py)
"""
import json
import pathlib
import urllib.request
import xml.etree.ElementTree as ET

EVAL = pathlib.Path.home() / "Library/Caches/sotto-eval"
OUT = EVAL / "ordinary"
QUESTIONS = "https://raw.githubusercontent.com/google-research-datasets/Disfl-QA/main/{}.json"


def meetings():
    """Turns end at a pause of a second or at the end of a sentence past 25 words."""
    for path in sorted((EVAL / "ami/annotations/manual/words").glob("*.words.xml")):
        line, last = [], None
        for w in ET.parse(path).getroot().findall("w"):
            if not w.text:
                continue
            if w.get("punc") == "true":
                if line:
                    line[-1] += w.text
                if w.text in ".?" and len(line) >= 25:
                    yield " ".join(line)
                    line = []
                continue
            start = float(w.get("starttime") or 0)
            if line and last is not None and start - last > 1:
                yield " ".join(line)
                line = []
            line.append(w.text)
            last = float(w.get("endtime") or start)
        if line:
            yield " ".join(line)


def heard():
    for path in sorted((EVAL / "cache").glob("*/*.words.json")):
        # The table microphone hears everybody in the room, so one per meeting is enough.
        if path.name.startswith("near-table"):
            for chunk in json.loads(path.read_text()):
                yield " ".join(chunk["text"].split())


def questions():
    for part in ("dev", "test"):
        path = OUT / f"disfl-qa-{part}.json"
        there = EVAL / f"disfl-qa/{part}.json"
        if there.exists():
            path = there
        elif not path.exists():
            with urllib.request.urlopen(QUESTIONS.format(part), timeout=60) as reply:
                path.write_bytes(reply.read())
        for pair in json.loads(path.read_text()).values():
            yield " ".join(pair["original"].split())
            yield " ".join(pair["disfluent"].split())


def prompts():
    seen = set()
    for path in sorted((EVAL / "dictation/raw").glob("*/t*.jsonl")):
        for line in path.read_text().splitlines():
            text = " ".join(json.loads(line)["text"].split())
            if text not in seen:
                seen.add(text)
                yield text


OUT.mkdir(parents=True, exist_ok=True)
for source in (meetings, heard, questions, prompts):
    lines = [line for line in source() if line]
    (OUT / f"{source.__name__}.txt").write_text("\n".join(lines) + "\n")
    print(source.__name__, len(lines), "texts,", sum(len(line.split()) for line in lines), "words")
