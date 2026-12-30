"""Made-up sentences in which a tool's name and an ordinary word sound alike.

    uv run scripts/sound_pairs_prepare.py

150 pairs, one sentence that means the name and one that means the word, each read
by a voice that comes with macOS. `Sotto --selftest --bench sound-pairs` scores them.
Written to ~/Library/Caches/sotto-eval/sound-pairs, never into the repo.
"""
import concurrent.futures as futures
import json
import pathlib
import subprocess

OUT = pathlib.Path.home() / "Library/Caches/sotto-eval/sound-pairs"
VOICES = ["Samantha", "Daniel", "Karen", "Rishi", "Moira", "Tessa", "Aman", "Tara"]
# (name, how a voice has to read it, word it sounds like, only in this half, pairs "name | word")
PAIRS = [
    ("Claude", "Claude", "cloud", None, """
        Ask Claude to fix it. | Move it to the cloud and fix it there.
        Tell Claude to stop. | The cloud bill went up again.
        Have Claude write the tests first. | Run the tests in the cloud first.
        Open Claude and paste the error. | Open the cloud console and paste the error.
        Claude wrote most of this function. | Cloud storage is most of this bill.
        Let Claude review the pull request. | Let the cloud provider handle the backups.
        I asked Claude for a shorter version. | I asked for a cheaper cloud region.
        Claude keeps changing the wrong file. | Cloud costs keep changing every month.
        Can Claude read the log file? | Can the cloud function read the log file?
        Start Claude in the other folder. | Start the cloud instance in the other region.
        Claude should not touch the database. | Cloud backups should not touch the database.
        Give Claude the whole error message. | Give the cloud account a better name.
        We should let Claude plan this first. | We should plan the cloud migration first.
        Claude forgot the second step. | The cloud deploy forgot the second step.
        Check what Claude did last night. | Check the cloud logs from last night.
        Claude is waiting for an answer. | The cloud server is waiting for an answer.
        Paste this into Claude and run it. | Push this to the cloud and run it.
        Stop Claude before it deletes the branch. | Stop the cloud job before it deletes the bucket.
        Claude suggested a smaller model. | A cloud vendor suggested a smaller machine.
        Use Claude for the release notes. | Use a cloud drive for the release notes.
        Why did Claude skip that test? | Why did the cloud build skip that test?
        Claude can explain the regular expression. | A cloud can hold thousands of tons of water.
        Send the screenshot to Claude. | Send the screenshot to the cloud folder.
        Claude and I rewrote the parser. | Cloud and local builds use the same parser.
        Ask Claude why the build is slow. | Ask support why the cloud is slow.
        I want Claude to rename the class. | I want to rename the cloud project.
        Claude made a plan with five steps. | There is a cloud icon with five steps.
        Restart Claude and try again. | Restart the cloud sync and try again.
        Did Claude commit the change? | Did the cloud version get the change?
        Tell Claude the tests are green. | The cloud tests are green."""),
    ("Codex", "Codex", "codecs", None, """
        Open Codex and start a new task. | Install the codecs and start the player.
        Codex opened a pull request. | The codecs are missing on that machine.
        Ask Codex to review the diff. | Which audio codecs do we support?
        Run it in Codex instead. | Try other codecs instead.
        Codex is still working on the login bug. | Old video codecs are still in the build.
        Let Codex write the migration. | Let the browser choose the codecs.
        Give Codex the failing test. | List the codecs in the settings.
        Codex finished in two minutes. | Hardware codecs save battery life.
        Tell Codex not to touch the config. | Two codecs need a license.
        I had Codex check the types. | We had to check the codecs by hand.
        Codex changed the wrong branch. | The codecs changed with the last update.
        Start Codex in this folder. | Put the codecs in this folder.
        Compare what Codex wrote with mine. | Compare the codecs by file size.
        Codex says the test is flaky. | The page says which codecs work."""),
    ("Traefik", "Traffic", "traffic", None, """
        Put Traefik in front of the two containers. | We get traffic from two countries.
        Restart Traefik after changing the labels. | The traffic doubled after the launch.
        Traefik renews the certificate by itself. | Traffic to the site is down today.
        Add a route in Traefik for the new service. | Send half the traffic to the new service.
        The Traefik config has a wrong port. | The traffic comes in on the wrong port.
        Update Traefik to version three. | Traffic was terrible on the bridge.
        Check the Traefik dashboard for errors. | Check the traffic numbers for errors.
        Is Traefik running on the server? | Is there much traffic on the server?"""),
    ("Nuxt", "Nuckst", "next", None, """
        The Nuxt app needs a new layout. | The next app needs a new layout.
        Upgrade Nuxt before the release. | The next upgrade comes before the release.
        We built the shop with Nuxt. | We build the shop next.
        Nuxt cannot find the component. | Next we look for the component.
        Move the page to Nuxt. | Move on to the next page.
        Nuxt renders this on the server. | The next step runs on the server."""),
    ("Bazel", "Basil", "basil", "tuning", """
        Build it with Bazel. | Cook it with basil.
        Bazel cached the whole build. | Basil grows well by the window.
        Clean the Bazel cache and try again. | Wash the basil leaves and chop them.
        The Bazel target is missing. | The basil plant is dying.
        Switch the project to Bazel. | Add some basil to the sauce.
        Bazel says the rule is not defined. | The recipe says fresh basil only.
        Run Bazel with four jobs. | Buy basil and four tomatoes.
        Why does Bazel rebuild everything? | Why does the basil turn brown?"""),
    ("Solr", "Solar", "solar", None, """
        Index the documents in Solr. | Put the documents about solar in a folder.
        Solr returns no results for that query. | Solar power covers most of the bill.
        Restart Solr on the search server. | The solar panels are on the south roof.
        The Solr schema needs another field. | The solar inverter needs another cable.
        Query Solr from the back end. | We want solar on the garage.
        Replace Solr with a smaller search engine. | Replace the solar battery next year.
        Is Solr using too much memory? | Is solar worth it in this climate?
        Send the new products to Solr every hour. | Read the solar output every hour."""),
    ("Sentry", "Sentry", "century", None, """
        Look at the error in Sentry. | Look at maps from the last century.
        Sentry shows forty new crashes. | The century began with a crash.
        Add Sentry to the back end. | It was the hottest day of the century.
        Mute that issue in Sentry. | That issue is a century old.
        Sentry has the full stack trace. | A century is a long time.
        Send the exception to Sentry. | The house is from the eighteenth century."""),
    ("Caddy", "Caddy", "caddie", None, """
        Caddy serves the static files. | The caddie carried both bags.
        Reload Caddy with the new config. | Tip the caddie after the round.
        Put the site behind Caddy. | The caddie stood behind the green.
        Caddy got a new certificate. | My caddie got lost twice.
        The Caddy file has a typo. | The caddie picked the wrong club.
        Use Caddy as the reverse proxy. | He worked as a caddie in college."""),
    ("Pino", "Peeno", "pinot", "final", """
        Pino writes the logs as lines. | The pinot goes with the fish.
        Switch the logger to Pino. | Open the pinot before dinner.
        Turn on debug output in Pino. | She ordered a glass of pinot.
        Pino is faster than the old logger. | The pinot is better than the red.
        Add Pino to the server. | Bring a bottle of pinot.
        Format the Pino output. | The pinot was too cold."""),
    ("Vercel", "Ver-sell", "vessel", None, """
        Deploy the site to Vercel. | The vessel left the harbor at nine.
        Vercel failed the last build. | A vessel blocked the canal.
        Check the logs in Vercel. | Check the vessel for leaks.
        Add the secret in Vercel. | Pour it into a clean vessel.
        Vercel gives every branch a preview. | Every vessel needs a license.
        Point the domain at Vercel. | Point the camera at the vessel."""),
    ("Ghostty", "Ghosty", "ghostly", "tuning", """
        Open a new tab in Ghostty. | There was a ghostly light in the hall.
        Change the font in Ghostty. | The photo has a ghostly look.
        Ghostty starts faster than the old terminal. | A ghostly figure stood by the door.
        Set Ghostty as the default terminal. | It was a ghostly quiet night.
        Ghostty crashed when I split the window. | The ghostly outline is a bug in the shader.
        Update Ghostty tonight. | The fog looked ghostly tonight."""),
    ("Ruff", "Rough", "rough", None, """
        Run Ruff on the whole project. | Give me a rough plan for the project.
        Ruff complains about the import order. | That was a rough week.
        Add Ruff to the pre-commit hook. | Add a rough estimate to the ticket.
        Fix everything Ruff found. | The rough edges are the hard part.
        Replace the old linter with Ruff. | Start with a rough draft.
        Ruff wants double quotes. | The surface feels rough.
        Configure Ruff in the project file. | Write a rough outline in the file.
        Does Ruff check the tests too? | Is a rough number good enough?"""),
    ("Tuist", "Twist", "twist", None, """
        Run Tuist to generate the project. | Add a twist to the story.
        Tuist cannot find the manifest. | The cable has a twist in it.
        Install Tuist on the build machine. | Give the handle a twist.
        Move the targets into Tuist. | The plot has one more twist.
        Tuist changed the scheme names. | A twist of lime is enough.
        Update Tuist before you open Xcode. | Twist the cap before you open it."""),
    ("Miro", "Meero", "mirror", "final", """
        Put the diagram in Miro. | Put the mirror in the hall.
        Share the Miro board with the team. | Mirror the image for the team.
        I drew the flow in Miro. | I saw it in the mirror.
        Open Miro and find the sticky notes. | Clean the mirror and the window.
        Export the Miro board as a picture. | The mirror makes the room look bigger.
        Miro is slow with a large board. | The mirror is cracked at the edge."""),
    ("Arc", "Ark", "ark", None, """
        Open the link in Arc. | The story of the ark is very old.
        Arc keeps my tabs on the left. | They built an ark out of wood.
        Test the page in Arc too. | The animals went into the ark.
        Arc does not show the extension. | The ark is on the museum wall.
        Move the bookmarks from Arc. | The children painted an ark.
        Is the bug only in Arc? | Is the ark in the first chapter?"""),
    ("Pydantic", "Pie-dantic", "pedantic", None, """
        Validate the request with Pydantic. | Do not be so pedantic about commas.
        The Pydantic model needs a default. | The review was a bit pedantic.
        Upgrade Pydantic to version two. | He is pedantic about the version number.
        Pydantic rejects the empty string. | A pedantic reader would object.
        Turn the dictionary into a Pydantic model. | It sounds pedantic but it matters.
        Pydantic raised a validation error. | She gave a pedantic answer."""),
    ("Prisma", "Prisma", "prism", "tuning", """
        Run the Prisma migration again. | The prism splits the light.
        Prisma generated the wrong type. | Hold the prism up to the window.
        Add the column in Prisma. | A glass prism lay on the desk.
        Update the Prisma client. | We see it through the prism of history."""),
    ("Raycast", "Ray cast", "recast", "final", """
        Open Raycast and search for the window. | They recast the main role.
        Write a Raycast extension for this. | Recast the value as a number.
        Raycast has a clipboard history. | We recast the question for the survey.
        Set a hot key in Raycast. | The bell was melted and recast."""),
    ("Tokio", "Tokyo", "Tokyo", "final", """
        Spawn the task on Tokio. | The flight to Tokyo takes eleven hours.
        Tokio runs the tasks on four threads. | Tokyo is ahead of us by nine hours.
        Add Tokio to the dependencies. | Add Tokyo to the list of cities.
        The Tokio runtime panicked. | The Tokyo office is closed.
        Replace the thread pool with Tokio. | We moved the meeting to Tokyo.
        Use the Tokio channel here. | The team in Tokyo sent the file."""),
]


def main():
    (OUT / "audio").mkdir(parents=True, exist_ok=True)
    clips, jobs = [], []
    for number, (name, sound, word, only, block) in enumerate(PAIRS):
        lines = [line.strip() for line in block.strip().splitlines()]
        for index, line in enumerate(lines):
            meant, plain = (part.strip() for part in line.split("|"))
            split = only or ("tuning", "final")[(index + number) % 2]
            for kind, text, said in (("name", meant, meant.replace(name, sound)), ("word", plain, plain)):
                clip = f"{name.lower()}-{index:02d}-{kind}"
                voice = VOICES[(index * 3 + number + (kind == "word")) % len(VOICES)]
                clips.append({"id": clip, "set": kind, "split": split, "audio": f"audio/{clip}.wav", "wanted": text, "terms": [name, word]})
                jobs.append((voice, OUT / f"audio/{clip}.wav", said))
    with futures.ThreadPoolExecutor(6) as pool:
        list(pool.map(lambda j: j[1].exists() or subprocess.run(
            ["say", "-v", j[0], "-o", j[1], "--file-format=WAVE", "--data-format=LEI16@16000", j[2]], check=True), jobs))
    (OUT / "manifest.json").write_text(json.dumps(clips, indent=1))
    print(len(clips) // 2, "pairs,", {s: sum(c["split"] == s for c in clips) // 2 for s in ("tuning", "final")})


main()
