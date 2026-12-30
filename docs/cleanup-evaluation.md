# How good is cleanup, and how to find out

`--selftest --bench cleanup` cleans made-up and public dictations and marks the results without a judge: the text the speaker wanted is known for each. Run it in a Release build. What the model wrote is kept in `~/Library/Caches/sotto-eval/cache/cleanup` (made-up and public text only), so a change to the guard or the marking needs no model.

| Option | What it does |
| --- | --- |
| `--set tuning,final,habits,wrong-tuning,wrong-final,long,long-final,disfl-tuning,disfl-final` | Which dictations. Tune on `tuning`, never on `final` |
| `--style tidy,rewrite` | Always judge both: a prompt that helps one can hurt the other |
| `--plan 3.0,4.0,old-prompt,/path/tidyX.txt` | 0.3.0, the switches as they are, the old prompt with the new checks, or a prompt from a file |
| `--model id,/folder` | One or more models, one after the other |
| `--app`, `--no-habits`, `--no-guard`, `--pieces 60`, `--skip`, `--cold` | Turn one part on or off |
| `--verbose`, `--fresh` | Print every result, ask the model again |

A prompt file starts with the instructions. Each example follows as `===`, what was said, `---`, what was wanted.

**No harm**: no number, name, "not", swear word or telling word changed, lost or made up, and no statement became a question. **Ready**: no harm, and nothing left to touch. The dictations are in `CleanupSample.swift`, the marking in `CleanupBench.mark`. They were written to be hard, so the shares compare versions; they are not how often a real dictation goes wrong.

`wrong-tuning` and `wrong-final` (`CleanupWrongWords.swift`) are dictations that were heard right, each with something beside it that could turn one word into another: an old correction, a near name in the Directory, a second version that ends like the first, a "should". HARM there is a wrong word nobody would notice. The corrections go through the same rule as in the app (`CleanupHabits.usable`).

`--bench cleanup-speed` times the wait after the text was heard, 3.0 beside 4.0, for 5, 15, 40 and 150 words. Run it when nothing else runs.

Disfl-QA (questions with a slip and without, CC BY 4.0) goes to `~/Library/Caches/sotto-eval/disfl-qa` as `dev.json` and `test.json`, from github.com/google-research-datasets/Disfl-QA.

`--bench cleanup-stress` lets everything ask the everyday model at once. `--bench cleanup-load --stage load|unload|change [--rounds 10]` loads, unloads and changes models while dictations go on. It needs the 26B and the E4B in `~/Library/Caches/sotto-eval/models` and about 20 GB of free memory, and prints every round.
