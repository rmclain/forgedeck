# ForgeDeck user manual

This guide is for the person using the app. It is organized by task: getting started, daily use, secrets, the command line, and troubleshooting.
It describes version 0.1 as built on 2026-11-15. Things the app does not do yet are named where you would look for them.

## Getting started

### Install

1. In the repository, run `./build.sh --open`. This builds the app, installs it at `~/Applications/ForgeDeck.app`, and opens it.
2. Optional: run `./build.sh --link-cli`, or use Settings > Command Line > "Install in ~/.local/bin", to get the `forgedeck` command.

ForgeDeck needs macOS 26 or later. It asks for no Automation, Accessibility, or Full Disk Access permission. It has no account and sends no telemetry.

### Look around with demo data

On first launch press "Add 3 Demo Products". Everything marked **Demo** comes from a fixture and connects to nothing. Demo products cannot be opened in a terminal, refreshed, or acted on. Remove them in Settings > Privacy & Data > Demo products > Remove.

### Where your data is

| What | Where |
| --- | --- |
| Products, environments, variable names, settings | `~/Library/Application Support/ForgeDeck/portfolio.json` |
| Observed state (Git, deployments, health, leads, alerts) | `~/Library/Application Support/ForgeDeck/cache.json` |
| Audit log | `~/Library/Application Support/ForgeDeck/audit.jsonl` |
| Secret values | The macOS Keychain, service `com.forgedeck.vault` |

Settings > Privacy & Data shows the folder and opens it in Finder.

## The window

- **Sidebar.** Nine pages, Settings, then your products grouped under Favorites and your own groups. The dot beside a product repeats its status. The footer shows the sync state; click it to refresh.
- **Toolbar.** Back and forward, the page title, the search field (Cmd+K), the Local / Staging / Production picker, a health-check summary, the alert bell, and one primary button for the page.
- **Environment picker.** Sets what variable previews and new recipes are aimed at. In Production the picker turns to the production color and a banner appears. Cmd+Shift+E switches between Production and Staging.
- **Command palette (Cmd+K).** Type to find products, checkouts, approved actions, SSH hosts, links, and pages. Arrow keys move, Return runs, Escape closes. Secrets never appear in it.

## Add a product

Press Cmd+N or the "Add Product" button, or drop folders on the window.

| Mode | Use it for | What you do |
| --- | --- | --- |
| Local Folder | Code on this Mac | "Choose Folders…", review the list, press "Add N" |
| GitHub Repository | A repository without a checkout | Type `owner/repo` or a URL, or list repositories and tick some |
| Server / SSH | A host you reach over SSH | Type or choose an alias from `~/.ssh/config`, say whether it is Staging, Production, or Other |
| Manual | An idea with nothing connected | Type a name |

Notes:

- The local scan reads project metadata only. It never opens `.env` files, key files, `.npmrc`, or `wp-config.php`.
- If a folder's repository already belongs to a product, the review list says "Adds a checkout to <product>" instead of creating a duplicate.
- Scanning the same folder again says "Already in <product>: refreshes metadata". Your name, tagline, tags, and group are kept.
- Add Product > GitHub Repository clones as you add: "Clone to this Mac" is on, and **Into** shows the folder (the last one you used, else your usual code folder) and the repository's local folder inside it. Press **Add Repository and Clone**. The clone uses your own Git sign-in and becomes the product's local folder. A folder that already exists is never overwritten. Turn the box off to add the repository only.
- To clone a GitHub-only product later: Development tab > Repositories > "Clone…", then choose the parent folder.
- To attach more folders to a product: Development tab > "Link Folder…".
- From a terminal or an agent: `forgedeck product add <folder> [--name <name>] [--group <group>]`, or the MCP tool `add_product`. ForgeDeck must be open. It follows the same rules as the sheet, adds one folder at a time, and refuses your home folder, system folders, and a folder that holds other products. A paired Mac cannot use it.

## Start a new project

Choose **File › New Project…** (⌘⇧N), or **Create a project from an idea** at the top of Add Product.

1. **What are we building?** Give it a name and describe the idea in your own words, start from a kit, or paste a kickoff prompt.
   - **Start from a kit.** A kit is a kickoff prompt, a set of skills, and well-known GitHub projects for the agent to learn from, for one kind of project. Ten kits in four groups:
     - **Apps:** **Mac App** (the bama plugin and swift-lsp; the app updates itself from GitHub releases the way ForgeDeck does) and **Mobile App** (Expo, with Expo's and Callstack's React Native skills).
     - **Web:** **Web App** (Next.js 16), **SaaS** (Next.js, Supabase, and Stripe, with tests for every row level security policy and the Stripe webhook), and **WordPress Plugin** (WordPress's own agent skills and Plugin Check).
     - **AI:** **AI Agent** (the Claude Agent SDK, with the `claude-api` skill and evals) and **MCP Server** (MCP TypeScript SDK v2, tested with the MCP Inspector).
     - **Games:** **Roblox Game** (Luau with Rojo 7.7 and Rokit in Git, roblox-brain's Roblox skills, tests, and playtests through Studio's built-in MCP server), **Unity Game** (Unity 6.3 LTS with Unity's own plugin), **Web Game** (Phaser 4 with Phaser's own skills), and **Learning Game** (a browser game that teaches a topic through its rules, made with [Game-Anything](https://github.com/HKUDS/Game-Anything)'s guided workflow: `npx game-anything init`, its `ga-*` skills, a style mock-up you approve, and `ga spec-check` and `ga verify` before it is done; it never runs `ga publish`).

     If your idea names another kit's platform (Roblox with the Unity kit, say), the sheet says so and offers **Use Roblox Game**. Every kit's prompt also tells the agent to stop and ask when the idea names a different engine or language.

     Web App and SaaS let you pick the design skill: **Impeccable** (pbakaus/impeccable), **Taste Skill** (Leonxlnx/taste-skill), or **Hallmark** (Nutlope/hallmark). The choice's skill joins the kit's skills, and its approach goes into the prompt.

     Describe the idea and the kit puts it into its prompt. Under the idea, **The agent learns from** lists the reference projects; the prompt tells the agent to read them before it plans, and to take their structure and conventions, not their code. **Edit Prompt** opens the whole prompt so you can change it; the kit's skills still come with the project unless you press **Leave Out the Kit**. The kit's skills go into `.forgedeck/skills.json` and wait on the Plans tab. Install the ones you want, then press **Start Planning**. No agent runs to suggest them, and nothing installs until you press Install. Plugins that add hooks or an MCP server say so before they install.
   - **Files.** Under the idea, **Add Files…** (or drag files and folders onto the field) adds specs, designs, screenshots, or notes for the agent. When the project is made they are copied into `.forgedeck/attachments`, which is added to `.gitignore`; the originals stay where they are. The planning prompt and the kickoff brief list them and tell the agent to read them first. Up to 20 items and 200 MB; links are left out. A starter whose generator needs an empty folder skips them.
2. **Where should it live?** Pick the folder that holds it. ForgeDeck shows the full path and refuses a name that's taken, a link, a file, or a folder another product already uses. To set up in a folder that already has files, tick the box: nothing in it is changed or overwritten.
3. **How should it be set up?**
   - **Your agent recommends.** ForgeDeck makes the folder, a Git repository, and the product, then starts your agent to plan. The agent researches the stack and writes `.forgedeck/blueprint.json`, which holds the recommended stack and why, alternatives, structure, tools, build steps, a production plan, and the variables it will need (names only). It also suggests skills for that stack in `.forgedeck/skills.json`; the blueprint lists them, and **Choose Skills…** opens Development › Skills so you can install them before the build. It builds nothing yet.
   - **I'll pick a starter.** Next.js, Vite + React, FastAPI, Python, Swift Package, Node.js, Go, Rust, WordPress Plugin, or an empty folder. The generator runs in a terminal you can see, from a fixed command. Its run, test, and build commands are proposed for Play.

The new product opens with a **Project setup** checklist on its Overview. The checklist covers the folder and Git, the plan, the build, run and test commands, environments, skills, and GitHub. It's worked out from what is on disk, so after a restart or an interrupted agent it shows where things stopped and offers **Continue** or **Run Generator Again**.

**Review Blueprint…** shows the plan. Pick the recommended stack, an alternative, or something else, and add a note if you like. You can also choose to:
- add Production (and Staging) environments with no checks yet. They show Unknown until a check answers, so a planned host is never shown as live.
- add the variable names to Secrets without values.

**Approve and Plan the Build** makes a ForgeDeck plan for the build, the same kind of plan a kickoff prompt makes. Its brief holds your idea, the stack you chose, the blueprint's architecture, structure and build outline, the production plan, the variable names, the skills you chose, and the rules every task follows. The agent's planning session closes, and a fresh one loads the skills you picked and writes the plan's tasks. You review the plan under Plans (or with **Review Plan…** on the Build row), then start it, one task at a time or unattended. The Build row follows the plan and lists its tasks as each reports done. The tasks write run commands, propose environments that already exist, and update the skill suggestions if you picked a different stack, which you review as usual. They never create a GitHub repository, push, or deploy. If you discard the build plan, **Continue** has the agent write a new one from the blueprint. A build approved before 0.30.1 still reports its steps in the blueprint and resumes the old way. **Create Private Repository…** is a separate press-and-hold step that runs `gh repo create --private` and pushes nothing.

`forgedeck blueprint check <product>` checks the blueprint and changes nothing. The project's idea and the chosen stack stay in the agent's context for later sessions.

## Open a project

| To | Do |
| --- | --- |
| Open the terminal at the first checkout | Cmd+O on the product page, the "Open Terminal" toolbar button, or the terminal icon on a card |
| Open another checkout | Development tab, terminal icon on that checkout's row |
| Use a different terminal once | The "more" menu on the checkout row |
| Open the editor | Cmd+Shift+O |
| Reveal in Finder | Cmd+Shift+R |
| Start an AI agent in the folder | Development tab, sparkle icon on the checkout row |
| Copy a safe `cd` line | The "more" menu > "Copy cd Command" |

Choose the default terminal, editor, and AI agent in Settings > Launching. Terminal.app and iTerm2 are tested. Ghostty, Warp, and Zed are listed when installed and marked "not verified".

If the terminal could not be opened, the toast says why and a safe `cd` command is on your clipboard.

**Quitting.** Quitting ends every terminal inside ForgeDeck and everything started in it, including dev servers and agent helpers in their own process groups; whatever ignores the hang-up is stopped after a second and a half. ForgeDeck asks first only when a session you started is busy (an agent or a running command). Idle shells and Forge Remote just end, and a logout, restart, or shutdown never asks.

Drop a file, folder, or image on a built-in terminal to type its path, escaped the way Terminal.app escapes it. Claude Code attaches a dropped image. An image with no file behind it (from a browser or a screenshot preview) is saved to a temporary file first.

## Read what is deployed

Open a product > Development. The "Source of truth" card shows four stages: Local, GitHub, Staging, Production.

| Badge | Meaning | What to do |
| --- | --- | --- |
| Verified | The target itself reported it | Nothing |
| Reported | A CI or provider record says so; the running system did not confirm | Add a status endpoint to verify |
| Stale | It was true when last seen; that is past its expiry, or a newer check failed | Refresh (Cmd+R); read the reason |
| Unknown | Nothing observed, or only failures | Connect a source, or fix the stated problem |

ForgeDeck never shows production as current because `main` moved or CI is green. To get Verified evidence for an environment, do one of these:

- Add a **version URL** (simplest, any website or WordPress site): Environments tab > the environment's add menu > "Add Version, Status, or Health Check…" > "Version URL". Have your build write `forgedeck-release.json` (commit, version, build time; never secrets, see `Companions/contract/deployment-fingerprint.md`) into what it publishes, for example the static site's output folder or `wp-content/` on WordPress, and give its URL. A page that sends an `X-Release` or `X-Commit-Sha` header works too. No plugin, no token.
- Add a **status endpoint**: the same menu > "Status endpoint". Your app must serve the companion `/status` route (see `Companions/`). It adds health checks and can require a token.
- Add an **SSH host with a release file**: "Add SSH Host…" and give the path of a file your deploy writes, such as `/srv/app/forgedeck-release.json`.

To get Reported evidence from GitHub deployment records, give the environment a GitHub environment name when you add it.

The sentences under the chain compare stages. "Not enough history to count commits" means one of the commits is not in your local checkout. Press the Fetch button on the checkout, then refresh.

## Health checks and alerts

- Add a health check from the same menu as a status endpoint. It passes when the URL answers with HTTP 200.
- Checks run on the polling interval (Settings > General, default 5 minutes) and on Cmd+R.
- Three failures in a row open one alert. The next pass closes it. An offline Mac does not count as a failure.
- Alerts show on the bell, in the Activity page, in "Needs attention" on the Overview, and in the menu bar popover.
- On an alert, press "Acknowledge", or snooze it for 1, 8, or 24 hours.
- Other alerts: failed pipeline on the default branch, GitHub token rejected, failed deployment record, a metrics source that stopped answering for over an hour, production measurably behind staging, a secret that expires within 7 days or whose rotation reminder is due.

ForgeDeck does not post macOS notifications.

## Leads and metrics

Numbers appear only when a product's own endpoint reports them.

1. Serve the companion `/metrics` route (and optionally `/leads`) from your app. Example packages are in `Companions/`.
2. Environments tab > add menu > "Add Metrics Source…". Enter the site root, or a URL ending in `/v1`. Choose a bearer token variable if the endpoint needs one.
3. Open Leads & Metrics, or the product's Metrics tab.

The page shows a funnel of event counts for the chosen window, the counters each source reports with their age, and a lead inbox where you can mark events read, flagged, or handled. Contacts are masked when they arrive; ForgeDeck never stores the full value.

If a source stops answering, its numbers stay and turn Stale. They do not drop to zero.

### Let your agent set up leads

Choose **Set Up Leads…** on a product (right-click menu, Product menu, the palette, or the empty Metrics tab). Pick the environment leads come from, usually Production, and press Start.

1. ForgeDeck makes a token for that environment and keeps it in the Keychain as `FORGEDECK_TOKEN_PRODUCTION` (or the environment's tier). The agent never sees it; its prompt carries only the token's SHA-256, which is what the server stores.
2. The agent looks first and changes nothing. It finds what the product collects (contact and quote forms, signups and trials, WooCommerce, Stripe, or other orders, subscriptions, bookings) and where each is stored. It shows you a short table.
3. It asks which ones ForgeDeck should see and whether to set up the check now, and waits for your answer.
4. With your yes, it adds the companion routes to the product in a change you review, tests them locally, and proposes the metrics source in `.forgedeck/environments.json` (`metricsURL` and `metricsToken`, the variable's name). It does not deploy.
5. Once it is live, press Review… on Proposed environments. ForgeDeck reads counts and leads from then on.

`forgedeck leads <product>` shows each source, when it last answered, its counters, and the newest lead, so an agent can confirm leads are coming in. Contacts are never sent: only ids, kinds, times, and a source name. If an existing token's hash never reached the server, open Set Up Leads again and tick Make a new token.

Revenue is shown only when a source reports a counter named `mrr_cents`. ForgeDeck does not calculate revenue. There is no Stripe, WooCommerce, or analytics connector yet.

## Secrets and variables

### Add one

Secrets Vault > "Add Secret" (or a product's Secrets tab). Every value goes to the Keychain; nothing is kept in `portfolio.json`. Values saved as Plain by an earlier version move to the Keychain the next time ForgeDeck opens.

1. Name it, for example `DATABASE_URL`.
2. Choose what it holds: **One value**, or **Several fields** for values that belong together (a secret named `AWS` with `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`). Each field reaches a command as its own environment variable, and shows as its own row tagged with the secret's name.
3. Choose the scope: **Shared** (tick the products that use it), Global, Organization, Product, or Environment. Shared is for an account token several sites use, such as a Vercel or Coolify token: one value, only the products you tick receive it, and a product's own value of the same name still wins.
4. Tick the environments it may be used in. Keep one secret per environment: a production secret should list Production only.
5. Optionally set a rotation reminder.

### Secrets for agents

Agents never see a value. They use the `forgedeck` command line, and the context file and the forgedeck skill tell them how:

| Command | Does |
| --- | --- |
| `forgedeck secret list <product> [--env <environment>]` | Names, fields, scope, and environments. Never a value. Also the `list_secrets` MCP tool |
| `forgedeck secret run <product> [--env <environment>] -- <program> …` | Starts the program with every secret the product has for that environment (default development), no profile needed. Every value, and its base64 form, prints as `••••••` in the program's output. Production asks for Touch ID or your password at this Mac |
| `<command> \| forgedeck secret put <product> NAME [--env …] [--replace]` | Stores a value the agent already has, read from stdin, never a command line. `--fields` reads `NAME=value` lines into one secret with several fields. An existing name needs `--replace`; a production secret is stored for production alone. ForgeDeck must be open |

The program itself can read the values it is given, so run only programs you would trust with them. The audit log records each store and run with names only.

### Use, reveal, rotate, delete

| To | Do |
| --- | --- |
| See what a process would get | The "What a process would receive" panel: pick a product and a tier |
| Reveal a value | The eye icon. It hides again after the reveal timeout |
| Copy a value | The copy icon. The clipboard is cleared after the reveal timeout |
| Rotate | The pencil icon, enter a new value, Save |
| Delete | The trash icon, then press and hold to confirm. The Keychain item is deleted too |

Revealing or copying a production secret asks for Touch ID or your password. You can turn that off in Settings > Privacy & Data, but it is on by default.

States in the preview: **Inherited** (from a wider scope), **Overridden** (a narrower scope replaced a wider one), **Direct** (defined at the environment), **Blocked** (defined, but not allowed in this tier), **Expired**, **Missing**, **Not granted** (the profile does not list it).

## Actions

Product > Actions.

- **Recipes** are reviewed commands. Detected ones (tests, dev server, Compose) arrive as "Suggested"; press "Approve" after reading the command. Add your own with "Add Recipe".
- A recipe is a program and its arguments, not a shell line. Pipes, redirects, and `&&` are refused; put them in a script and run the script.
- "Run" captures the output in a sheet, redacted. "Run in Terminal" opens a terminal window; that mode passes no variables.
- Recipes marked Remote write or Production critical, and any recipe aimed at a production environment, ask you to press and hold for one second after showing the target, command, and variables.
- SSH recipes can only use the five built-in read-only probes.

## Command line

Install the command once (Settings > Command Line, or `./build.sh --link-cli`). It is a link at `~/.local/bin/forgedeck` to the app's own binary. Your shell profile is not changed; add `~/.local/bin` to `PATH` yourself if it is not there.

`<product>` is the slug shown by `forgedeck list` (right-click a product > "Copy CLI Name"). The first 8 or more characters of a product id also work.

### Commands

| Command | What it does |
| --- | --- |
| `forgedeck list [--json]` | One line per product: slug, status, name |
| `forgedeck find [<words> \| <number>] [--json]` | Products with a folder on this Mac, by group and numbered; with words or a number, the one product they mean (exit 2 and a short list when several fit) |
| `forgedeck status <product> [--json]` | Checkouts, the four evidence stages, the relations between them, open incidents |
| `forgedeck open <product> [--checkout <name>] [--terminal <name>] [--editor]` | Opens a checkout in the preferred terminal, a named app, or the preferred editor |
| `forgedeck doctor [--product <product>] [--ssh <host-alias>] [--json]` | Checks data, integrity, tools, and credential references; optionally a product's folders and evidence, or an SSH host |
| `forgedeck env list <product> --environment <name> [--profile <name>] [--json]` | Variable names, states, and scopes for an environment. Never values |
| `forgedeck actions list <product> [--json]` | Recipes with their safety class and approval state |
| `forgedeck exec --product <product> --environment <name> --profile <name> -- <program> [args...]` | Starts a program with the variables its profile grants |
| `forgedeck context <product>` | Prints a short project description without secrets, for an AI agent |
| `forgedeck status [--json]` | What is being worked on, short enough for a phone: each running plan's product, task N/M and its title, the agent and its state, a progress bar, other agent sessions, and usage left. With ForgeDeck closed it lists the plans without live states |
| `forgedeck agents [--json]` | The plan tasks the app's agents are on, why any stopped, usage left per agent, and the queue |
| `forgedeck request switch\|queue\|start-queue\|groups\|answer …` | Asks the open app to act, as if you pressed the button (see [The overseer](#the-overseer-agents-on-overview)) |
| `forgedeck help`, `forgedeck version` | Help text, version |

`--environment` accepts the environment's name, its tier (`development`, `staging`, `production`, `preview`, `custom`), or `local`.

`--terminal` matches the start of an app name: `term`, `iterm`, `ghostty`, `warp`, `visual`, `cursor`, `xcode`, `zed`.

### Examples

```sh
forgedeck list
forgedeck status my-app
forgedeck status my-app --json | jq '.stages[] | {stage, commit, evidence}'
forgedeck open my-app
forgedeck open my-app --checkout api --terminal iterm
forgedeck open my-app --editor
forgedeck doctor
forgedeck doctor --product my-app
forgedeck doctor --ssh my-server
forgedeck env list my-app --environment development --profile tests
forgedeck actions list my-app --json
forgedeck exec --product my-app --environment development --profile tests -- npm test
forgedeck context my-app > /tmp/my-app-context.md
```

### `exec` in detail

Before `exec` can run anything you need a terminal profile: product > Actions > "Add Profile". The profile names one environment, the programs it may start, and the variables it may receive.

- The program must be a bare name that the profile lists. A path such as `/bin/sh` is refused.
- The program is found in `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/bin`, in that order. Your shell's `PATH` is not used to find it.
- A profile made for one environment cannot be used with another.
- A variable that is not allowed in the environment's tier stops the run.
- Production secrets ask for Touch ID or your password.
- `exec` prints the names of what it granted on stderr, runs the program in the profile's checkout folder, and exits with the program's exit code.
- Values are passed through the program's environment in memory. They are not printed or written to a file. The program and anything it starts can read them, so grant only what it needs, and think twice before listing a shell.
- When stdout is not a terminal (a pipe or a file), the program's output is redacted for the granted values and common token shapes.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | OK |
| 1 | Failed: unknown product, missing folder, a failed doctor step, unreadable data |
| 64 | Wrong usage: unknown command, missing flag |
| 77 | Denied by a rule: `exec` did not run and no secret was read |
| other | For `exec`, the exit code of the program it started |

### JSON output

`--json` output uses stable keys; keys are only added. Secret values never appear in any output.

## The overseer: agents on Overview

**ForgeMaster** in the sidebar (⌘0) is its home: the agents on plan tasks, the queue and the plans ready to join it, usage left per agent, how it is set to behave, and what it did lately. The **Agents** card on Overview lists every plan task an agent is working on, in every product, with its state in words: Working, Waiting on you, Out of usage, Blocked, Checking, In review. The sidebar has two live views, **Waiting on you** and **Agents working**. Settings › Overseer sets how it behaves.

- **Out of usage.** When an agent stops at its usage limit, ForgeDeck commits the work so far as a WIP commit on the plan's own branch (`forgedeck/<plan>-<id>`, never the default branch, never pushed, never files that look private) and continues the task with the next agent in your order that has at least the minimum usage left. Plans set to Continue automatically and queued plans do this on their own. For other plans the card suggests it: press **Continue with …** or **Wait for Reset**. You can choose per plan (Plan › More › When the Agent Runs Out) to switch, wait for the reset, or ask.
- **Check before done.** When a task reports done, ForgeDeck runs the product's check command (Product › Settings › Check Command, or an approved action named test or check). A failed check keeps the task open; **Send Back** gives the agent the output.
- **Review.** Another agent reviews each finished task and writes its findings. Important findings become a fix step right after the task. Turn it off per plan or in Settings.
- **Answers from what you decided.** When a task stops with a question, ForgeMaster (a cheap model, Haiku by default, run without tools) checks your earlier answers in the plan and the product's memory. If they settle it, it types the answer, with its source, into the task. Otherwise the task waits for you. It runs at most the daily limit you set.
- **Overnight queue.** Add plans with Plan › More › Add to Queue, then **Start Tonight** or **Start Now** (⌥⌘Q). Queued plans run one after another (or more at once if you allow it), each with the agent that has the most usage left.
- **Sidebar groups.** Settings › Overseer › Suggest Groups asks ForgeMaster for groups. Nothing moves until you accept the suggestions.

The overseer never deploys, pushes, changes production, reads a secret, or skips a press-and-hold confirmation. It supervises agents in ForgeDeck's built-in terminals only: a task opened in an outside terminal app is not watched.

From a terminal or a Forge Remote session, `forgedeck agents` shows the same board, and `forgedeck request` asks the open app to switch an agent, queue a plan, start the queue, answer a task, or suggest groups. Every request is checked and written to the audit log.

## Settings

| Tab | What is there |
| --- | --- |
| General | Appearance (Match the Mac, Light, Dark), workspace name, menu bar switch, background checks and interval, shortcut list |
| Launching | Preferred terminal, editor, AI agent; project folders |
| Privacy & Data | Production authentication switch, reveal timeout, how long observations are kept, data folder, Export, Import, Clear Cache, demo products |
| Command Line | Install the `forgedeck` link, examples |
| Diagnostics | Tools on this Mac, integrity check, schema version, audit log, version |

- **Export** writes your products, environments, and variable names. Every credential becomes a placeholder to enter again. Demo products are left out.
- **Import** adds products that are not already present. Existing ones are kept as they are.
- **Clear Cache** removes observed state. Products and settings are untouched.
- **Updates** are manual: rebuild with `./build.sh`.

## Troubleshooting

### macOS asks to allow Keychain access after a rebuild

**Why:** Keychain items remember which app created them. A rebuild signed differently is a different app to the Keychain. Ad hoc signing (when no Apple Development certificate is found) gives every build a new signature.

**Fix:** Allow the access, or choose "Always Allow". To stop the prompts, sign every build with the same identity: keep an Apple Development certificate in your login keychain (Xcode > Settings > Accounts), or set `SIGN_IDENTITY` when running `./build.sh`. If a secret can no longer be read, edit the variable and enter the value again.

### `forgedeck: command not found`

**Why:** The link is missing, or `~/.local/bin` is not on your `PATH`.

**Fix:** Settings > Command Line > "Install in ~/.local/bin" (or `./build.sh --link-cli`). Then add this to your shell profile and open a new terminal:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

You can also call the binary directly: `~/Applications/ForgeDeck.app/Contents/MacOS/ForgeDeck list`. After moving or deleting the app, reinstall the link.

### A folder moved

**Symptom:** The checkout shows "Folder missing".

**Fix:** Press "Find It" on the checkout row. ForgeDeck tries the bookmark it saved when the folder was added. If that fails, use "Link Folder…" to add the folder at its new place, then remove the old checkout from the "more" menu. Removing a checkout never touches the folder.

### Evidence is Stale

**Why:** An observation expires 15 minutes after it was made, or a newer check failed.

**Fix:** Press Cmd+R. If it stays Stale, hover the badge or open the Development tab for the reason, then run "Doctor" on the endpoint. Common reasons: the Mac is offline, the token was rotated on the server, the endpoint now reports a different environment. Background checks can be turned on and their interval set in Settings > General.

### GitHub says "Rate limited"

**Why:** Without a token GitHub allows few requests per hour. With a token the limit is much higher.

**Fix:** Connect a token: Infrastructure > Connections > GitHub > "Connect". Use a fine-grained token with read-only access to Contents, Metadata, Pull requests, Actions, and Deployments. The GitHub Doctor shows how many requests are left. The last known head stays on screen while you wait. You can also lengthen the polling interval.

### SSH says "Unknown host key"

**Why:** The host is not in your `known_hosts`. ForgeDeck never accepts a host key for you.

**Fix:** Connect once in a terminal (`ssh my-server`), check the fingerprint with the server's owner, and accept it there. Then run the Doctor again. If the message is "Host key changed", stop: verify the new fingerprint before you update `known_hosts` yourself.

### A terminal did not open the folder

**Fix:** The toast says why, and a `cd` command is on your clipboard. With iTerm2, the first launch from a cold start may not open the folder; try again once iTerm2 is running. For Ghostty and Warp, which are not verified, use "Copy cd Command".

### A status endpoint is rejected as "Malformed response"

**Why:** The endpoint answered, but not with what ForgeDeck expects. The detail says which: the body is not the status contract, it reports another environment than the one you added it to, or it has no commit and no version.

**Fix:** Run "Doctor" on the check and read the Capability step. Make sure the server's configured environment matches (`production`, `staging`, `development`).

### `exec` says "denied"

Read the reason after `denied:`. The usual ones:

| Message | Fix |
| --- | --- |
| The profile does not allow "x" | Add the program name to the profile, or run an allowed one |
| Profile "x" belongs to another environment | Use the profile's own environment, or make a profile for this one |
| Denied: KEY may not be used in this environment | The variable is not ticked for this tier. Add a separate variable for it |
| Missing: KEY | Define the variable, or remove it from the profile |
| Authentication was cancelled or failed | Run it again and confirm with Touch ID or your password |
| x was not found on this Mac | Install the program in one of the searched folders |

### ForgeDeck could not read its data

**Symptom:** An error state instead of the pages, naming the data folder.

**Why:** `portfolio.json` is damaged or was written by a newer version. ForgeDeck does not overwrite it in this state.

**Fix:** Restore the file from a backup, or move it aside to start empty. `forgedeck doctor` prints the same error.


## Releases: plugins and packages

For something you ship rather than host, such as a WordPress plugin or an npm or PyPI package, the question is which version is out. The Releases card on the product's Overview shows:

- **In the code**: the plugin header `Version:`, the `Stable tag:` in readme.txt, and the version in package.json or pyproject.toml, read from the primary checkout on refresh.
- **Published**: each registry you track ("Track a Registry…", or "Track" on a suggestion) and the latest GitHub release. Registry lookups are public, read-only requests that send only the package name. They are Reported evidence: the registry says what it publishes.
- **Findings** in words: not released yet, the registry is ahead of your checkout, or readme.txt's Stable tag does not match the plugin header (WordPress.org installs the Stable tag).

Detected packages are only suggestions. Nothing is looked up until you track it, because a private package can share a name with an unrelated public one. A new published version appears in Activity.

## Agent context for related repositories

Link related products under Development > Agent context, then start your agent from there or with `forgedeck agent <product>`. See [AGENT_CONTEXT.md](AGENT_CONTEXT.md) for what the agent receives and what it costs.

**Each product can start its own agent and model.** The Agent row under Development > Agent context picks one (Claude Code, Codex, OpenCode, Gemini CLI, Antigravity, or Grok CLI) and a model for it. "Settings" follows the agent and model in Settings; a model chosen for one agent never goes to another. Open with, Set Up Run, Suggest Skills, plans, issues, CI fixes, and `forgedeck agent` all use the product's choice.

**Install an agent from Settings.** Settings › Launching › Agents on this Mac lists every agent, and where it is installed. **Install** on a missing one (Claude Code, Codex, Antigravity, or Grok CLI) downloads the vendor's own script and runs it in a terminal in ForgeDeck, where you can read its output and answer its questions. OpenCode and Gemini CLI link to their pages. The palette has the same commands, like "Install Grok CLI". Start the agent once afterwards to sign in.

In the in-app terminal, the agent starts under a short header that shows the context file, the related products, and where the pointer went (Claude Code gets it in its system prompt, which is otherwise invisible).

CONTEXT.md also lists the product's **variable names** per environment (never values) and the exact `forgedeck exec` line for each terminal profile. An agent that needs a secret runs the command through a profile: the program gets the value in its environment, the agent sees only the redacted output, and a production secret still asks you for Touch ID. Variables never reach the agent's prompt on their own.

If an agent reports that `forgedeck exec` was refused with "no profile", open the product's Secrets tab. Under "What a process would receive", pick the environment and press **Create Agent Profile…**. It opens a profile filled in with the variables delivered there and the programs the project uses (never a shell). Review it and press Save Profile. Saving rewrites CONTEXT.md, so a running agent can read it again and use the profile. No shell runs, so `$NAME` in an argument stays literal: the program has to read the value from its environment.

## Forge Remote: work on any product from your phone

Settings › Forge Remote › **Turn on Forge Remote** starts Claude Code's Remote Control server (`claude remote-control`) in a terminal named Forge Remote. It runs in a folder of its own, `remote/` in the data folder, which holds:

- `CLAUDE.md`, a few lines every session loads: one product per session, no deploys or pushes unless asked, and "read nothing until asked; use the forgedeck skill".
- `.claude/skills/forgedeck/SKILL.md`, the forgedeck skill. A session loads only its one-line description up front. When you name a product, it reads the skill, finds the product with `forgedeck find <your words>` (it asks when several fit), and reads only what the task needs: `forgedeck context <slug> --write` for code work, `status --json` for what is deployed, `ci --brief` for a failing build, `links` for dashboards.
- `.claude/skills/products` and `.claude/skills/product`, two commands you type: `/products` lists your products by group, numbered, with their folders; `/product 7` or `/product cloud` finds one by number or part of its name, loads its context, moves into its folder, and keeps the session on it. When several products fit, it lists them and asks.
- `.claude/settings.json`, which makes every product folder and the context folder working directories, so a session can `cd` into any product.

ForgeDeck rewrites these files when products change. On your phone, open the Claude app (or claude.ai/code), start a new session on this Mac, and name a product. Forge Remote makes no session ahead of time, so there is no long-lived session that piles up old context: every session is one you start, and it starts clean. Its name starts with the Session names setting ("Forge Session" unless you change it). The session reads that product's CONTEXT.md and works in its folder.

**Switching products.** Every session you start from the app begins in the Forge Session folder with empty context, so start a new session for each product. A session asked to switch suggests exactly that, or `/clear`. If you continue in the same session anyway, it re-reads the new context and treats earlier work as belonging to the other product.

- **Approvals** (Ask before every change, Edit files without asking, Plan only, Auto) apply to every session. Prompts come to your phone. Modes that skip every question are not offered. Changing approvals or the session names restarts Forge Remote, which ends open sessions.
- **Keep this Mac awake while it runs** prevents idle sleep. Closing the lid still sleeps the Mac.
- Forge Remote runs while ForgeDeck is open and starts again when ForgeDeck opens. If it stops on its own, ForgeDeck restarts it, at most three times in ten minutes. Claude Code allows one Remote Control server per folder, so when a server from the last time ForgeDeck ran (or one still shutting down after a restart) holds the Forge Session folder, ForgeDeck stops it and waits for it to exit before starting; Settings shows "Waiting for the previous Forge Remote to stop…" meanwhile.
- The first time, Claude Code may ask in the Forge Remote terminal whether to trust the folder. Answer it at the Mac.
- Production secrets need Touch ID at this Mac, so a remote session cannot use them.
- Only Claude Code has Remote Control. Other agents still start from product pages.

### The forgedeck skill everywhere

Settings › Command Line › Agent skill › **Install** puts the same skill in `~/.claude/skills/forgedeck`, so any Claude Code session on this Mac can find a product and its context when you mention it, without loading anything first, along with the `/products` and `/product` commands. ForgeDeck updates its own copy when it opens. It never replaces a `forgedeck` skill that ForgeDeck did not write, skips a `products` or `product` skill of yours, and Remove deletes only its own copies.

### Answer your agents while you are away

When an agent in one of ForgeDeck's terminals stops to ask something (a permission prompt, a multiple-choice question, or a question in words) and you are not at the Mac, start a Forge Session on your phone and ask "what needs me?".

- `forgedeck attention` lists everything waiting on you. A `question` row shows the agent's question, its numbered choices, and the command that answers it. `your_turn` is an agent that finished and waits for its next message. It also lists plans ready to approve, failed checks, and alerts.
- `forgedeck reply <terminal id | product> <answer>` answers. On a menu, give the choice's number or its words ("yes", "no"); it is pressed as that key. Anything else is typed and sent with Return. `--esc` leaves a menu first so you can type instead. By product name it picks the one terminal of that product waiting on you; when two are, it asks which. Answers that look like a secret are refused.
- `forgedeck plan show <product> <plan>` numbers a plan's questions (Q2.1 is step 2's first question) with the agent's prediction. `forgedeck request approve <product> <plan> --answer "2.1=WCAG AAA"` approves it with your answers; unanswered questions keep the prediction.
- Ask the session to "tell me when an agent needs me". It runs `forgedeck attention --wait`, which returns as soon as something new waits on you (up to 9 minutes by default, `--timeout` for another limit), so the Claude app notifies you when the turn ends.
- The same works over MCP: `get_attention` (with `wait_seconds`), `reply_to_agent`, and `control_plan` with `answers`.

Production actions and remote writes still wait for you at the Mac.

## Remote Mac: offload work to another Mac

Offload work to any other Mac you own: a desktop that stays on, a second laptop, whichever has the time, the power or the tools. Run plans and agents there, send it prompts, secrets and whole projects, and follow it from the Mac in front of you. Either Mac can be either role; the one doing the work is the host. The two talk over SSH; nothing goes through a server.

**Set up.** Settings › Remote Mac lists the steps on each Mac with a live check:

- On the Mac that runs the plans (the host): turn on Remote Login (the button opens Sharing settings), link the command line, and note the host key fingerprint.
- On the Mac you send from: create an SSH key and connect it to the host. Create Key and Connect run `ssh-keygen` and `ssh-copy-id` in ForgeDeck's terminal, where you answer the passphrase, the fingerprint and the host password yourself. Compare the fingerprint with the one the host shows.

**Pair.** On the host, pick what a new Mac may do, then show a pairing code. Type the code on the other Mac. A code works once, for 10 minutes, with 5 tries. The paired Mac gets a token kept in its Keychain; the host stores only its hash. Revoke a Mac on the host at any time.

**What a paired Mac may do.** The host chooses, per Mac:

| Level | Allows |
| --- | --- |
| See only | Products, plans, tasks, issues, terminals, and what agents print, with anything that looks like a secret masked (a shell's output is never sent) |
| Add work | Also add issues and plans (ready to review), and add, edit, move and remove plan steps |
| Run plans | Also receive projects transferred from that Mac, approve, start, pause and restart plans and tasks, have an agent there draft a plan from a goal and start it (unattended if you choose), start an agent with a prompt, type into a product's running agent, answer a waiting agent, plan or close issues, and run approved local actions |

No level reads secrets, deletes plans or products, types into a shell, or runs production or remote-write actions. A Mac paired before 0.28.1 has Add work until you change it.

**Send secrets to the host.** So plans on the host can use your secrets, turn on **Accept Secrets** for the sending Mac in the host's Settings › Remote Mac (off by default). Then, on the sending Mac, Secrets Vault › Move Keys › Send to <host>, or `forgedeck remote secrets push [<product>…]`. It asks for Touch ID, reads each value from the Keychain, and sends them over SSH in the request body; the host writes them into its own Keychain for the same products (matched by slug; a product it doesn't have is skipped and named). Values replace the ones there unless you add `--keep`. Shared secrets reach the same products there. The host never sends secrets back, and both audit logs record names only.

**Transfer a project to the other Mac.** Right-click a product › **Transfer to <host>…** (or `forgedeck remote transfer <product>`). ForgeDeck lists what goes and what stays, then asks you to press and hold. It copies each code folder with its git history and uncommitted work, and the product's ForgeDeck record (plans, issues, actions, environments), into the other Mac's projects folder (a free name: `app`, else `app-2`). Left out: folders a build makes again (`node_modules`, `.build`, `DerivedData`, `.next`, `.venv`, …), `.env` files (templates such as `.env.example` go; add `--include-env` on the command line to send them), and git worktrees, whose branches travel with the main folder. Each folder is packed with `tar`, sent over SSH to `forgedeck remote receive` with a one-time ticket from the other Mac, checked byte for byte (SHA-256) and unpacked with tar's guards before it moves into place. The other Mac refuses a product it already has. The copy on this Mac stays as it is; when it's in, ForgeDeck offers to send the product's secrets (Touch ID). It needs Run plans on the other Mac.

**From the command line and MCP.** On the sending Mac, the same things work without the window:

| Command | MCP tool | Does |
| --- | --- | --- |
| `forgedeck remote status`, `remote list` | `remote_status` | The host, your access, its products |
| `forgedeck remote open <product>` | `remote_open_product` | One product: status, each plan with its tasks, the running agent's last lines, issues |
| `forgedeck remote terminals <product>` | `remote_terminals` | Its terminals there: each agent's id, state and last lines; shells by title |
| `forgedeck remote plan new <product> "<goal>" [--start \| --unattended]` | `remote_create_plan` (goal, start_when_ready, unattended) | An agent on the host reads the code and writes the plan. `--start` approves it as written and starts the first task; `--unattended` also runs every task after it |
| `forgedeck remote plan add <product> plan.json` | `remote_create_plan` (plan_json) | Adds a plan you wrote, ready to review there |
| `forgedeck remote plan approve\|start\|pause\|resume\|restart <product> [<plan>] [--auto-continue]` | `remote_control_plan` | Runs the plan there |
| `forgedeck remote prompt <product> "<prompt>"` | `remote_prompt` (to=new) | Starts an agent in that product there with your prompt |
| `forgedeck remote send <product> "<text>" [--terminal <id>]`, `remote reply <product> <answer>` | `remote_prompt` (to=running, terminal; reply) | Types into that product's running agent (or the one with this id), or answers its question |
| `forgedeck remote issue <product> "<text>"` | `remote_add_issue` | Adds an issue |
| `forgedeck remote secrets push [<product>…] [--keep]` | `remote_sync_secrets` | Sends secrets, as above |
| `forgedeck remote transfer <product> [--include-env]` | `remote_transfer_product` | Copies a product's code folders and record to the other Mac, as above |

Any text argument can be `-` to read it from stdin. ForgeDeck needn't be open on the sending Mac; it must be open on the host.

**Use it.** The host appears above Products in the sidebar, collapsible, with each product's plan progress (2/5), a waiting-on-you icon and its status. Click a product for its page, which refreshes every 8 seconds: Now (the task, the agent's last lines, an answer field, Pause, Restart, Mark Task Done or Start Next Task, Continue automatically), Prompt (Make a Plan, then Review, Start or Unattended once it's written; New Agent; or Running Agent to type into one; ⌘↩ sends), Terminals (each terminal with its agent, its id and, for agents, its last lines; Prompt types into that agent), Plans (each step with ⋯ to edit, move, mark done or remove, Add Step, Approve and Run), Backlog (add, Plan, Done), and Actions.

## Let a repository propose its environments

An agent (or you) can describe where a product runs in `.forgedeck/environments.json` in its folder:

```json
{"environments": [{"tier": "production", "name": "Production", "domains": ["example.com"],
  "versionURL": "https://example.com/forgedeck-release.json", "healthURL": "https://example.com/health",
  "github": "production", "note": "Deploys from .github/workflows/deploy.yml"}]}
```

Tiers are production, staging, development (or local), preview, and custom. Domains are host names only. URLs must be https, except on localhost. `forgedeck env check <product>` prints what ForgeDeck would add and every problem, and changes nothing.

On refresh, the product's Overview shows **Proposed environments**. **Review…** lists each one with what it adds; production is drawn in red. Tick the ones you want and press Add. A proposal for an environment that exists (same name, or the same production, staging, or local tier) only adds missing domains, a Version URL, a health check, or the GitHub environment name. Nothing is removed or replaced. Proposals with problems cannot be added until the file is fixed. The card disappears once everything in the file is set up.

The forgedeck skill has the steps, so you can ask an agent, even from your phone through Forge Remote, to "set up production for this plugin". It reads the repository's deploy files, writes the file, runs `env check`, and asks you to review it. A product with no production environment says so in its CONTEXT.md.

## Organizing products

- **Rename**: right-click a product in the sidebar › Rename…, or use the palette. The display name changes; the CLI name stays the same.
- **Groups**: right-click a group header › Rename Group…. Renaming onto another group's name merges the two. Drag a product onto a group to move it, or right-click › Move to Group › New Group….
- **Remove**: right-click › Remove from ForgeDeck…. The folders, repositories, and servers are not touched. Secrets scoped to the product are deleted from the Keychain, and the sheet says how many.

## Editor

Open in Editor (⌘⇧O) opens the current product's checkout. Cursor, VS Code, VSCodium, Windsurf and Zed get it through their own command line tool, so it opens in its own window, or the window that already has it comes forward. A single `.code-workspace` file at the top is opened instead of the folder. Xcode gets the `.xcworkspace`, `.xcodeproj`, or `Package.swift`.

## Play

Play (⌘⇧P, in the product header, the right-click menu, and the palette) launches what the product builds, best option first:

1. Mobile: a "Build and Run on … Simulator/Emulator" recipe.
2. Desktop: `./build.sh --open`, `npx tauri dev`, `swift run`, or an Electron start script.
3. Web: the Start Dev Server recipe, then the page opens in the browser once the server answers. The address comes from the Local environment's domain, the script's `--port`, `vite.config`, or the framework's default.
4. Site: a WordPress plugin or theme inside a Local site opens that site's admin. Local's `sites.json` is only read.

A recipe that is not approved opens for review first. Saving approves it, and Play runs it right away.

### Issues for a product

The **Issues** tab is a to-do list for the product, kept on this Mac. Type a short note and press Return; the first line is the title and any further lines are notes. File › New Issue (⌘⇧I) jumps to the field.

**GitHub issues.** Open issues in the product's GitHub repositories show under **On GitHub** at the bottom of the Open list, and count in the tab's number. They are read with the rest of the repository at each refresh (pull requests are left out; a repository with issues turned off is not asked). **Add to List** brings one into the list with its description and a link back (`#318`), so Plan, Implement, and the agent's done report work on it; **Implement with** adds it and starts the agent at once. Once in the list it is not shown under On GitHub again. The agent never writes to GitHub. When a done item's GitHub issue is still open, the Done list says so and offers **Close on GitHub…**: after you confirm (press and hold), ForgeDeck runs `gh issue close` with your gh login for each one, as completed, with the item's done note as the comment. The palette has **Close Done Issues on GitHub** too.

**Issue Notes.** While you try a product or talk it through on a call, press ⌃⌥⌘I in any app (or File › Issue Notes, the palette, the note button beside Add on the Issues tab, or the menu bar). A small panel floats above every app and window without taking focus from the app you are reviewing until you click into it. Type a note and press Return (⌥Return for a new line): it becomes an item in the product's Issues list at once, the first line its title. Notes go to the product you last pressed Play on, or to the one picked at the top of the panel. The panel lists what it added this session; the trash button takes a note back. Open Issues shows the list in ForgeDeck.

From a terminal: `forgedeck issue add <product> "Export drops the last row" --notes "Seen on Safari."` adds an item (text `-` reads it from stdin), and `forgedeck issue list <product>` shows the open items and the GitHub issues not in the list yet (`--all` includes done ones, `--json` for scripts). The CLI never writes ForgeDeck's data file: it queues the item in the data folder's `inbox/issues`, and ForgeDeck moves it into the list within a few seconds while it is open, or when it next starts. Until then `issue list` shows it as `queued`. An open item with the same title is not added twice. The forgedeck skill tells agents to note follow-ups this way.

**Implement with Claude Code** opens your agent in the product's folder with the item. Items are usually quick notes, not prompts, so the agent first reads the code, says what it thinks the item asks for, and asks up to four questions. It starts only after you answer. It does not push, deploy, or touch GitHub issues.

When the agent finishes an item and its tests pass, it writes the item's ID and a one-sentence summary to `.forgedeck/issues-done.json` in the product's folder. ForgeDeck sees the file within a second while the session runs (or on the next refresh), moves the item to Done, and shows the summary and "done by Claude Code" on it, so nobody starts on it again. Only items an agent was started on can be closed this way. If you reopen one, an older report doesn't close it again; a new one after the reopen does. **Mark Done** by hand still works.

**Plan** on an item, or **Plan with Claude Code** beside the add field (Product › Plan a Feature…, ⌘⇧L), asks your agent for a plan first. It reads the code, may ask you questions in its terminal, and writes `.forgedeck/plan.json`. It changes nothing else. The plan shows up under **Plans** in the Issues tab. **Review Plan…** opens it as a checklist of steps, with the files each one touches, plus open questions and risks.

- Untick steps you don't want, and use **Note** to add a note to any step. There is also a note field for the whole plan.
- Each step can come with up to three **predictions**: decisions the step will make on its own while it runs unattended (what the user sees, naming, a library, a trade-off), each with the answer the agent will go with. The prediction is picked; choose another answer or **Other…** to write your own, or leave it. The header counts how many you changed. Approving writes every outcome into the step's task file under **Decisions**, and the agent follows them. **Revise** sends your answers back, and a new version that asks the same question keeps your answer.
- **Execute Plan** sends the ticked steps and your notes to the agent. If its terminal is still open, ForgeDeck types the go-ahead there; otherwise it starts a new session with the whole plan. Steps you unticked become open issues, so they aren't lost.
- **Revise** sends your notes back and waits for a new version. **Discard Plan** deletes it.
- As the agent finishes each step, it reports it in `.forgedeck/issues-done.json` and the step ticks off. When the last one is done, the plan, and the issue it came from, move to Done. If you tell the agent to go ahead in its terminal instead of pressing Execute, it still reports each step, and the plan moves to executing on the first one. Each plan's menu also has **Mark Done**, which moves every item the plan covers to Done as well, and **Delete**.

ForgeDeck checks the plan file before showing it: at most 30 steps, file paths inside the project, nothing that looks like a secret, and the plan ID it sent. If the file has a problem, the plan's row says what it is.

The checkbox on each item selects it, GitHub issues under On GitHub included; **Select all** takes everything in the Open list. With items selected, the bar above the list offers **Plan with Claude Code** (one plan covering every selected item, which you review before anything changes; items that already have a plan are left out), **Implement with Claude Code** (one session for every selected item: the agent asks about all of them first, then does them one at a time), **Mark Done**, and **Delete**. There is no limit on how many you select. Selected GitHub issues are added to the list first, so the agent can report them done. With many items, each one's notes are shortened in the agent's first message to keep it a workable size, and the agent is told where to read them in full. When a plan made from several items finishes, they all move to Done. In the Done list, **Reopen** moves items back.

Double-click an item, or use its ••• menu, to edit the title and notes. Notes help, but they are optional.

**Add to GitHub** is off by default. Turn it on at the bottom of the tab, and each item's menu gets **Add to GitHub…**, which creates an issue in the product's GitHub repository with your `gh` login after a press-and-hold confirmation. ForgeDeck's own GitHub token stays read-only. Deleting an item here does not close the GitHub issue.

### Skills for a product

The **Skills** card on a product's Development tab holds the skills and Claude Code plugins chosen for that product. The active ones are named in the agent's prompt each time it starts there, so the agent knows to use them.

- **Suggest with Claude Code…** (also in the right-click menu, the palette, and Product › Suggest Skills…) starts your agent with a prompt about the product: its folder, stack, top files, and what is already installed. It reads the code and recent commits, looks for skills that fit the work (GitHub skills repositories, skills.sh, Claude Code marketplaces), and writes `.forgedeck/skills.json`. It installs nothing.
- Each suggestion shows why it fits. **Install…** on a skill downloads its repository and opens the same sheet as the Toolbox, so you pick where it goes; nothing in it runs. A skill goes into the product's own folder (`.claude/skills`, or `.agents/skills` for other agents), so only sessions in that project load it. **Install…** on a plugin asks first, then runs `claude plugin install --scope project` in the product's folder, which writes its `.claude/settings.json`; other projects don't load it. A plugin marked **Runs code** includes hooks or an MCP server, which run in this project's Claude Code sessions. Read it first. Skills and plugins you installed for every project outside ForgeDeck still count as installed.
- **Use** chooses a suggestion that is already installed. **×** turns one down; it is not suggested again. **Add Installed** chooses anything already on this Mac.
- Untick **Active** to keep a skill on the list without naming it in the prompt. The trash button takes it off the product; it stays installed.
- `forgedeck skills <product>` lists the chosen skills. `forgedeck skills check <product>` checks the file.

### Set up how a product runs

When Play has nothing to launch, or launches the wrong thing, choose **Set Up Run with Claude Code…** from the Play menu (also in the right-click menu, the palette, and Product › Set Up Run…). With nothing to launch yet, the button itself says **Set Up Run**.

ForgeDeck starts your agent (Settings › Agents) in the product's folder with a prompt that says what ForgeDeck already knows: the folder, the stack, the files at the top (package.json, compose files, Makefile, and so on), the Local site, and the commands already saved. The agent works out what the product is and how people use it, installs what it needs, tries the commands, and writes them to `.forgedeck/run.json`:

```json
{"commands": [
  {"label": "Start Dev Server", "kind": "web", "steps": [["npm", "install"], ["npm", "run", "dev"]], "url": "http://localhost:5173"},
  {"label": "Start with Docker", "kind": "web", "steps": [["docker", "compose", "up", "--build"]], "url": "http://localhost:8080"},
  {"label": "Run Tests", "steps": [["npm", "test"]]}
]}
```

- `kind` web, desktop, mobile, or site puts the command on Play. Without it, the command is an action (tests, builds, seeding) in the Actions tab.
- Each step is a program and its arguments. Shell strings, absolute program paths, folders outside the checkout, pages that are not on this Mac, and anything that deploys, publishes, or pushes are refused.
- `forgedeck run check <product>` shows what would be saved and every problem. Nothing changes.

When the agent finishes, choose **Review Run Setup…** in the Play menu, or press Review… on the Run setup card in Overview. Saving approves the commands you tick. A command with the same name as a saved one replaces it. What run setup saves comes first in Play, in the order the agent proposed.

### Memory for a product

The **Memory** tab keeps rules and key facts for a product, so a new agent session does not start from nothing. Choose **Rule** (something to always or never do) or **Note** (a fact worth knowing), type one sentence, and press Add. Product › Add to Memory (⌘⇧M) jumps there.

- Every agent session ForgeDeck starts reads the memory first. This covers Open with the agent, Implement and Plan from Issues, Set Up Run, CI fixes, and the other agent buttons. The memory is in the agent's prompt and at the top of the product's CONTEXT.md, so Forge Remote and the forgedeck skill read it too. `forgedeck memory <product>` prints it.
- When the agent learns something the next session needs, it writes `.forgedeck/memory.json` in the product's folder. While a session runs, ForgeDeck adds the entries within a second and empties the file; otherwise it does this on the next refresh. A toast says what was added, and each item shows who added it.
- Double-click an item to edit it. Use its menu to switch it between Rule and Note, or to delete it. Repeats are skipped, secrets are removed, and a product keeps up to 100 items.

## Toolbox and agent skills

Skills and plugins load when an agent starts. When you install or choose one while the product's agent runs in the dock (the Suggest Skills session, say), the Skills card shows **Restart Agent**: it closes that session and starts the agent again with the new skills and a fresh context file. The palette has the same command.

The Toolbox lists command-line tools that save AI tokens or check repositories. **Install with Homebrew** (or uv) runs in the background; the card shows Installing… and a failed install opens its output. Tools that run against a repository appear on each product's Overview tab, in the Tools card, with a checkout picker when the product has more than one.

**Agent Skills** are folders with a `SKILL.md` that Claude Code and other agents load when a task needs them. The Toolbox lists popular skill repositories (Anthropic, Impeccable, Superpowers, Vercel, HyperFrames, OpenAI, Trail of Bits, Hugging Face), and **Add a skill repository** takes any public GitHub `owner/repo` or link.

- **Add a skill repository** also takes the command a skill's page tells you to run, like `npx skills add vercel-labs/agent-skills --skill react-best-practices -a claude-code`. ForgeDeck reads it instead of running npx: the repository, a `@tag` or commit, a `/tree/` link, `--skill` names (ticked in the sheet), and `-a` agents (Claude Code, or the shared agents folder for the others). Skills always install for your user, like `-g`.
- **Add Skills…** makes a shallow clone of the repository and lists every skill in it. Skills inside a `skills/` folder are ticked; templates and examples are not. Nothing in the repository runs.
- The Toolbox installs for every project. To add a skill to one product only, use **Install…** on its Skills card, which puts it in that product's folder.
- Choose where they go: Claude Code (`~/.claude/skills`) and the shared agents folder (`~/.agents/skills`, ticked when it exists). When a repository has one copy per agent, each folder gets the copy written for it.
- Each skill ForgeDeck adds gets a `.forgedeck-skill.json` receipt with the repository and commit. **Update…** replaces only those; the old copy goes to the Trash. A folder you added some other way is never replaced. The sheet marks it "Yours, kept".
- **Remove…** moves the skills ForgeDeck added from that repository to the Trash.
- Skills are instructions your agents follow, and some include scripts the agent may run. Add only repositories you trust.

## MCP servers

ForgeDeck shows which products have an MCP server, read only from files on this Mac. It never connects to a server, reads no credential, and runs no AI, so the same files always give the same answer.

- **Connections** come from Claude Code (`~/.claude.json`, every project and per project), Claude Code plugins, Claude Desktop, Codex, Cursor, and each checkout's `.mcp.json`. A server belongs to a product when it is set up for the product's checkout, runs a program from it, comes from a plugin built from the product's repository, has the product's domain as its address, names the product in its address, or is named after it. Local addresses (localhost, `.local`) match only with the same port.
- **In the code**: an MCP SDK dependency, `server.json`, or registered tools (WordPress abilities, FastMCP `@tool`, TypeScript `registerTool`). Tools marked read-only or as writes are told apart. When the server's instructions are one block of text in the code, they are shown; text built at run time is not guessed at. `MCP.md` or `docs/MCP.md` in the repository is shown as the guide.
- **Badge**: products with MCP get an MCP badge in the sidebar, on cards, and in the header. It turns the production color when a connection reaches production: its address is the production domain, or it is on the internet and named prod.
- **MCP card** on the Overview tab: each connection (where it is set up, the host, what it reaches, and why it matched), the tools, and **How to use it**: practices that follow from the facts, and the server's own instructions.
- Only hosts are shown. Headers, env values, and URL paths are never read into ForgeDeck's display, since some servers keep a token in the path.
- The agent's `CONTEXT.md` lists the product's MCP servers and warns when writes change production.
- The product's **MCP** tab lists what its next agent session loads, and **Add a Server** runs the agent's own `claude mcp add` in the product's folder, for **This folder** or the repository's `.mcp.json` only, never every project. Codex keeps one list for every project, so ForgeDeck adds nothing there; Remove still works for servers already in it.
- The Toolbox lists every configured server, including the ones that belong to no product. The refresh button there, Refresh Everything, and ⌘R on a product page read the files again.
