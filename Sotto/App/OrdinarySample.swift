import Foundation

/// A Directory and a project as somebody who builds software might have them,
/// for checking that ordinary English stays as it was said. All made up or
/// public. Many are plain words or sound like some on purpose.
enum OrdinarySample {
    static let people = """
        Will, Mark, Bill, Hope, Grace, Rose, Avery, Adam, Isa, Andi, Ina, Alan, Ana, Ben, Dana, Priya, Siobhan, Saoirse, Joaquin, Anneliese, Nguyen, \
        Katarzyna, Xiomara, Ruaridh, Mateo, Ingrid, Tobias, Yusuf, Mei, Olu, Farah, Dmitri, Kwame, Lucía, Björn, Anika, Theo, Noor, Emre, Petra, \
        Will Hartmann, Priya Raman, Ben Okafor, Dana Lindqvist, Theo Marchetti
        """.names
    static let tools = """
        Claude, Claude Code, Codex, Cursor, Cline, Copilot, Gemini, Qwen, Llama, Mistral, Ollama, LM Studio, Whisper, Parakeet, Vocode, Pipecat, \
        LiveKit, Voiceflow, Deepgram, AssemblyAI, ElevenLabs, OpenAI, Anthropic, OpenRouter, LangChain, LlamaIndex, Hugging Face, PyTorch, MLX, ONNX, \
        CoreML, Xcode, Swift, SwiftUI, Tuist, XcodeGen, TestFlight, Fastlane, Homebrew, iTerm2, Ghostty, Warp, tmux, zsh, Neovim, VS Code, Zed, \
        JetBrains, Linear, Notion, Slack, Discord, Obsidian, Figma, Framer, Miro, Loom, Raycast, Arc, Railway, Vercel, Netlify, Render, Fly.io, \
        Cloudflare, Cloudflare Workers, Supabase, Neon, Convex, PlanetScale, Redis, Postgres, SQLite, DuckDB, Snowflake, BigQuery, Fivetran, dbt, \
        Airflow, Dagster, Prefect, Temporal, Kafka, Looker, Metabase, Grafana, Prometheus, Datadog, Sentry, PostHog, Plausible, Stripe, Paddle, \
        Twilio, Resend, Postmark, Auth0, Clerk, Zod, Prisma, Drizzle, Kysely, tRPC, Hono, Express, Fastify, Next.js, Nuxt, Astro, Remix, Svelte, \
        Vite, Vitest, Playwright, Cypress, ESLint, Prettier, Biome, Turborepo, pnpm, Bun, Deno, Node.js, TypeScript, Tailwind, shadcn, Radix, \
        React, React Native, Expo, Kubernetes, Docker, Podman, Terraform, Pulumi, Ansible, Helm, Traefik, Caddy, Nginx, Tailscale, WireGuard, Proxmox, \
        Home Assistant, Jellyfin, Immich, Nextcloud, Pi-hole, Mosquitto, Zigbee, MQTT, GitHub, GitHub Actions, GitLab, Gitea, Renovate, Dependabot, \
        Bitwarden, 1Password, Mise, uv, Ruff, Polars, NumPy, pandas, FastAPI, Pydantic, Celery, Django, Flask, Rust, Tokio, Axum, WER, Sonner, Sass, \
        F-Droid, Things, Bear, Craft, Keynote, Numbers, Pages, Preview, Calendar, Reminders, Shortcuts, Mail, Messages
        """.names
    @MainActor static var directory: [VocabularyTerm] {
        (people.map { VocabularyTerm(text: $0, fixCase: !English.isEveryday($0), kind: .person) }
            + tools.map { VocabularyTerm(text: $0, fixCase: !English.isEveryday($0), kind: .software) })
    }

    /// The tools somebody like that says every day.
    static let often = Set([
        "Claude", "Claude Code", "Codex", "Xcode", "Swift", "Cursor", "Linear", "Slack", "Notion", "Railway", "Vercel", "Cloudflare", "Supabase", "Postgres", "Redis",
        "Docker", "GitHub", "Sentry", "Traefik", "Caddy", "Tailscale", "Proxmox", "Tuist", "Ruff", "Prisma", "Ghostty", "Arc", "Miro", "Figma", "Stripe",
    ].map(VocabularyText.key))

    /// Unusual words of the project in front, and names seen on screen.
    static let around = """
        Greenhouse, greenhouse-api, PlantStore, WateringPlan, SoilSensor, SensorHub, MoistureReading, LeafScanner, PumpController, ValveDriver, \
        seedling, trellis, Rosalind, Halvorsen, Oakhurst, Birchwood, TidePool, HarborLine, LanternView, QuietHours, DayPlanner, NightMode, \
        zeitwerk, minitest, rspec, capybara, sidekiq, puma, webpacker, esbuild, stimulus, turbo, hotwire, bootsnap, brakeman, rubocop, \
        mapbox, geojson, tippecanoe, protomaps, maplibre, turf, polyline, isochrone, valhalla, osrm, \
        Avery, Isa, Marit, Oona, Teun, Sanne, Wouter, Femke, Joris, Lotte, Bram, Thijs, Anouk, Sem, Daan, Fenna, Jip, Guus, Roos, Pien
        """.names
    static let project = ProjectWords(
        project: "greenhouse", branch: "watering-plan", listen: around,
        types: ["PlantStore", "WateringPlan", "SoilSensor", "SensorHub", "MoistureReading", "LeafScanner", "PumpController", "ValveDriver", "DayPlanner",
            "NightMode", "QuietHours", "MainView", "HomeScreen", "UserList", "TimeLine", "NextStep", "OpenDoor", "LightSwitch", "RemoteControl", "TestRun"],
        files: ["index.ts", "main.py", "README.md", "notes.md", "package.json", "plan.swift", "schedule.rb", "settings.yml", "light.css", "test.sh"])
}

private extension String {
    var names: [String] { split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
}
