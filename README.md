# ForgeDeck

A native macOS app for running a portfolio of your own software products from one place.
It tracks where each product's code lives, what is deployed and how that is known, health, leads, and scoped secrets, and it opens a project in your terminal in one click.
Everything stays on this Mac: no account, no server, no telemetry.

Status: version 0.1, built and tested on 2026-11-15. It is signed for local use and not notarized. See the status table below for what is real and what is not.

## Requirements

- macOS 26 or later
- Xcode command line tools with Swift 6.2 or later (verified with macOS 27.0.1, Xcode 27.2, Swift 6.4.2)
- `git`
- `node` for the acceptance walkthroughs (optional)

## Quick start

```sh
./build.sh --open          # build, sign, install ~/Applications/ForgeDeck.app, open it
```

1. On the welcome screen press "Add 3 Demo Products" to look around. Everything marked Demo comes from a fixture and connects to nothing.
2. Press Cmd+N to add a real product: a local folder, a GitHub repository, an SSH host, or just a name.
3. Open a product and press Cmd+O to open its folder in your terminal.
4. Link the command line tool:

```sh
./build.sh --link-cli      # links ~/.local/bin/forgedeck to the app binary
forgedeck list
forgedeck status <product>
```

Add `~/.local/bin` to your `PATH` if it is not there. The same link can be made in Settings > Command Line.

Your data is in `~/Library/Application Support/ForgeDeck` (`portfolio.json`, `cache.json`, `audit.jsonl`). Secret values are in the macOS Keychain. Set `FORGEDECK_HOME` to use another folder.

## Test

```sh
scripts/test.sh            # kit tests, acceptance walkthroughs, build + in-app self-test, grid lint
scripts/test.sh --unit     # kit tests only
scripts/lint.sh            # grid, raw colors, shell strings, SSH host-key rule
tools/snap.sh              # light and dark snapshots of every page into /tmp/ForgeDeck-shots
scripts/package.sh         # signed zip in dist/
```

Results today: 353 kit tests in 45 suites pass, `SELFTEST PASS 35 checks`, lint PASS.

## Layout

| Path | What |
| --- | --- |
| `Sources/ForgeDeckKit` | Domain, storage, services, connectors, security, CLI logic. No SwiftUI |
| `Sources/ForgeDeck` | The app. The same binary is the `forgedeck` CLI |
| `Tests/ForgeDeckKitTests` | Swift Testing tests for the kit |
| `Companions/` | Optional read-only endpoint packages for your own apps (Node, Python, WordPress) and their contract |
| `scripts/`, `tools/` | Build, test, lint, snapshot, package |
| `docs/` | The documents below |
| `design/KIT.md` | The design kit spec |

## Documentation

| Document | Covers |
| --- | --- |
| [docs/USER_MANUAL.md](docs/USER_MANUAL.md) | Using the app and the CLI, troubleshooting |
| [docs/PRODUCT_SPEC.md](docs/PRODUCT_SPEC.md) | What it is, the model, the screens |
| [docs/UX_FLOWS.md](docs/UX_FLOWS.md) | The main flows step by step |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Targets, data flow, storage, concurrency, connector contract |
| [docs/SECURITY_MODEL.md](docs/SECURITY_MODEL.md) | Trust boundaries, Keychain, CLI model, known limits, security check report |
| [docs/INTEGRATIONS.md](docs/INTEGRATIONS.md) | Each connector and the companion contract |
| [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) | The 12 acceptance walkthroughs and their caveats |
| [docs/TEST_REPORT.md](docs/TEST_REPORT.md) | Commands, counts, coverage, bugs found |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Milestones, completion table, blockers, risks, next steps |
| [docs/RELEASE.md](docs/RELEASE.md) | Build, package, signing, notarization steps |
| [Companions/README.md](Companions/README.md) | Companion packages, rollout, rollback |

## Status

| Area | Status |
| --- | --- |
| Product registry, local discovery, import review | Works |
| Local Git state and stage comparison | Works, exercised on real repositories |
| Open in Terminal.app and iTerm2 | Works. iTerm2 needs a second attempt on a cold launch |
| Ghostty, Warp, Zed | Listed when installed; not verified |
| Evidence chain (Local, GitHub, Staging, Production) | Works |
| GitHub, public repositories without a token | Works, exercised on one repository |
| GitHub with a token | Built; not exercised against a live account |
| HTTP health, companion status, metrics, leads | Works against the local example server |
| SSH | Doctor exercised to the host-key gate; probes on a trusted host not exercised |
| Docker | CLI detection works; no daemon was running |
| Keychain vault, scoped variables | Works, exercised with real Keychain items |
| `forgedeck` CLI and `exec` | Works, exercised with a real child process |
| Production secret confirmation (Touch ID) | Built; needs a person to exercise |
| Alerts, activity, menu bar | Works in the app; no macOS notifications |
| Action recipes with hold-to-confirm | Works for user-written local commands and fixed SSH probes |
| Stripe, WooCommerce, analytics, error tracking, deploy providers, GitLab, Bitbucket | Not built |
| OAuth device flow, MCP adapter, embedded terminal, global hotkey, cloud sync, auto-update | Not built |
| Notarization | Not done: no Developer ID on this Mac |
| UI tests (XCUITest), VoiceOver audit | Not done |

No production system, real private repository, DNS record, or remote data was touched while building or testing.


Agent context across repositories: [docs/AGENT_CONTEXT.md](docs/AGENT_CONTEXT.md).
Toolbox of token-saving and repository tools: [docs/TOOLBOX.md](docs/TOOLBOX.md).
Link WordPress plugins and themes into local sites: [docs/INSTALL_LINKS.md](docs/INSTALL_LINKS.md).
Mobile app recipes (Xcode, simulators, emulators): [docs/MOBILE_RECIPES.md](docs/MOBILE_RECIPES.md).
In-app terminal and session indicators: [docs/TERMINAL.md](docs/TERMINAL.md).
CI failure logs and one-click fix prompts: [docs/CI_FAILURES.md](docs/CI_FAILURES.md).
AI usage panel (Claude Code, Codex, OpenCode): [docs/AI_USAGE.md](docs/AI_USAGE.md).
