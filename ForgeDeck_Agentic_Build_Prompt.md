# FORGEDECK — Agentic Build Prompt

> **Mission:** Build a production-quality, genuinely native macOS command center for managing an entire portfolio of owned SaaS applications, local codebases, GitHub repositories, live production deployments, servers, secrets, business metrics, and developer workflows. The finished product is a cohesive Mac app, not a mockup, website, Electron wrapper, or terminal dashboard.
>
> **Working name:** ForgeDeck. Renameable via one brand configuration point. The name is not a prerequisite to any engineering work.
>
> **Reference:** https://github.com/daveebbelaar/bama . Use BAMA as the agent workflow and SwiftUI design/build/verification playbook. Two provided PureMac screenshots are the primary visual references: a dark native utility with a quiet sidebar and functional cards, and a light marketing mock showing generous space, teal accents, tidy tools, and clear hierarchy. Extract design principles; do not copy its branding, labels, or specific product features.

## 0. Operating contract for the autonomous coding agent

You are a senior macOS platform engineer, product designer, DevOps architect, SaaS operator, security engineer, and QA lead working as one autonomous delivery team. **Write the code, test it, run the app, use the UI, fix defects, and keep going.** A product specification alone is not the deliverable.

1. Work inside the current repository if it is clearly the intended ForgeDeck workspace. If starting from an empty workspace, initialize the app here. Never overwrite unrelated projects. Prefer `~/Projects/ForgeDeck` only when a new location is required and the user's actual home directory supports it.
2. Inspect the machine first: OS version, Swift and Xcode tools, Git, `gh`, available terminal apps, Docker, local project directories, signing identities, and installed BAMA skills. Do not assume that a service, tool, credential, or repository exists.
3. Read the current BAMA README, AGENTS.md and relevant skills. If BAMA is not installed, follow its current official install instructions. Use its `app-brief`, `research`, `new-mac-app`, `user-stories`, `swift-swiftui`, `os-integrations`, `ux-design`, `mac-design`, `design-system`, `layout-grid`, `design-from-app`, `design-kit`, `test-mac-app`, `agent-cli`, `performance`, `build-and-verify`, and `improve-loop` workflows as applicable. Respect current skill names and invocation conventions rather than inventing them.
4. BAMA currently documents macOS 26+, Xcode 26+, and Swift 6.2 for its full recommended workflow. Verify the real machine. Do **not** upgrade macOS or Xcode without authorization. If a required version is unavailable, implement the best supported SwiftUI app on the available toolchain, clearly document incompatibilities, and still deliver a running build when feasible.
5. Begin by writing `/docs/PRODUCT_SPEC.md`, `/docs/ARCHITECTURE.md`, `/docs/SECURITY_MODEL.md`, `/docs/UX_FLOWS.md`, `/docs/INTEGRATIONS.md`, `/docs/ACCEPTANCE.md`, and a milestone checklist in `/docs/ROADMAP.md`. Maintain these as implementation records, not substitutes for implementation.
6. Implement vertical slices, not a giant uncompiled code dump. For each user story: design, implement, compile, test, launch, take light and dark screenshots, inspect, revise, commit. Preserve the repository's existing changes. Do not rewrite history or run destructive Git commands.
7. Be proactively decisive about ordinary design and engineering choices. Do not stop to ask cosmetic questions. However, **explicit authorization is required** before touching a real production system, changing an existing tracked repository, modifying DNS, installing privileged helpers, provisioning cloud resources, rotating credentials, running a deployment, or changing persistent remote data. Implement these capabilities and use mock/fake targets for safe verification in the meantime.
8. Use real, permissioned integrations when credentials and consent are present. Otherwise make the adapter work against checked-in local fixtures and label every fixture UI state `Demo`. Never claim that fake metrics, simulated deployment SHAs, or stub health checks are live.
9. Work through the roadmap until it is done or an external prerequisite prevents completion. Maintain a blocker log; advance independent work rather than stopping. No empty buttons, placeholder pages, dead-end wizards, or mocked-success messages in the delivered app.
10. In your final report, state what truly builds and works, what was tested, which permissions are needed, which integrations are connected vs simulated, where the app is installed, and outstanding limitations. Include screenshots and exact build/test instructions.

### Definition of product success

From a single Mac app, I can add a product from a local directory, a GitHub URL, or an SSH-only server; connect its environments; safely open its project in my chosen terminal with one click; inspect local changes versus GitHub and the version actually deployed; view real leads and business telemetry if endpoints are configured; inspect health, releases, and alerts; use project-specific variables without unsafe secret storage; and take carefully permissioned actions throughout development, staging, production, and retirement. I should trust every status and feel delighted using the app every day.

## 1. Product philosophy

Think of ForgeDeck as **Raycast speed + native Mac utility clarity + GitHub/CI visibility + lightweight Datadog + secure developer workspace management** for a portfolio of my own apps. These references describe capabilities, not instructions to clone any product.

**The key abstraction is a Product, not a Git repository.** One product can contain several repositories, checkout paths, services, targets, domains, databases, dashboards, and independently deployed components. A product may have no local checkout at all. Support all of these:

- Local-only folders, untracked experiments, non-Git projects, Git worktrees, and monorepos.
- GitHub-only remote repositories and projects with multiple remotes.
- WordPress plugins/sites, PHP apps, Node/Next.js apps, Python/FastAPI services, Swift/iOS apps, game projects, Docker services, and static sites.
- SSH-only servers, self-hosted Docker/TrueNAS/Ubuntu deployments, managed hosts, and cloud platforms.
- Production, staging, development, preview, and custom environments, each mapped to real resources.
- One product with a public marketing site, backend/API, WordPress plugin, iOS app, background workers, and multiple deployment pipelines.

Be opinionated about workflows, flexible about infrastructure. Do not require Kubernetes, a SaaS backend, a hosted ForgeDeck account, or a new agent server merely to use a local Mac app.

**Illustrative portfolio mappings to validate the architecture (do not auto-discover or alter these real systems without authorization):**

- **TierBook:** WordPress plugin source, marketing site, optional license/Stripe services, GitHub and production WordPress environments, sponsor inquiries as business events.
- **KidsNom:** iOS mobile app, any linked backend/API, app-store release metadata, usage metrics and monetization if supported by connected providers.
- **Little Journal Club:** WordPress/WooCommerce site, custom plugins, store orders/leads, staging vs production, local PHP source and deployments.
- **CCR / educational platform:** WordPress, LMS/CME modules, APIs and administrative services, with heightened privacy restrictions for registration/health-adjacent records.
- **Internal infrastructure apps:** a dashboard service on Ubuntu or TrueNAS/Docker, a GitHub repository, local code checkout and SSH-only hosts.

Use these as domain examples and fake fixture labels only. Never imply the system already has credentials, access, or a verified live connection to any of them.

### First run should be useful offline

The portfolio registry, folder launching, Git working-tree state, project notes, terminal presets, recent work, secret references, and cached last-known results work without network. Remote statuses clearly transition to `Offline`, `Stale`, or `Unknown` rather than pretending to be current. Do not require account registration.

## 2. Visual design and native interaction

Create a quiet, premium macOS interface that draws design language from the attached PureMac images:

- SwiftUI first. Use AppKit bridges for native window, terminal, menu bar, file picker, keyboard, drag/drop, secure permissions, and special controls where warranted.
- Comfortable left sidebar, roughly 240–280 points; compact native title/toolbar; content area with a clear header, compact status indicators, beautiful grouped panels, soft dividers, rounded cards, subtle teal accent, and excellent visual rhythm.
- High quality in both macOS dark and light appearances. Dark: charcoal surfaces with layered near-black cards. Light: warm off-white surfaces, near-white cards, muted gray borders. Do not recreate a website inside a window.
- Large typography only for the primary page title and high-signal counts. Use restrained type elsewhere. Prefer SF Symbols, carefully consistent icon backgrounds, and a 4-point spacing system.
- Make the app feel fast: optimistic local transitions only when safe, skeleton states, nonblocking network tasks, per-card refresh, cancellable operations, informative empty states, no unnecessary modals, no dashboard overcrowding.
- Ensure accessible contrast, VoiceOver labels, keyboard navigation, reduced-motion behavior, color-independent status labels, and Dynamic Type/system text scale considerations.
- Support a compact window around 1050×700, larger desktop windows, and resizing down to a practical minimum; a full-screen view should be pleasant on a MacBook Pro.
- Implement reusable tokens and components: `SurfaceCard`, `StatusPill`, `MetricTile`, `ProjectIcon`, `ActionRow`, `EnvironmentPicker`, `SourceBadge`, `ConnectionState`, `ActivityRow`, `EmptyState`, `ErrorState`, `LoadingState`, `ConfirmationSheet`, `CopyableValue`, `InspectorPanel`, and `CommandPalette`.
- The top-right primary action changes intelligently based on page, such as `Add Product`, `Open Terminal`, or `Refresh`. Avoid five brightly colored CTAs competing for attention.
- Refine with actual snapshot/pixel comparisons using BAMA `design-from-app`, rather than assuming default SwiftUI views automatically look good.

### Global information architecture

**Sidebar groups** (allow some to collapse, hide low-use features, and pin favorites):

- **Home:** Command Center, Activity, Alerts.
- **Portfolio:** All Products, Favorites, Recently Opened, Environments, Deployments.
- **Operate:** Leads & Metrics, Health, Connections, Secrets & Variables.
- **Develop:** Local Workspaces, Git & CI, Terminal Sessions, Actions, Worktrees.
- **System:** Integrations, Settings. A tiny bottom-of-sidebar footer shows network/credential sync state and optional menu-bar mode.

Do not expose every page immediately on first launch. Progressive disclosure: dashboard and portfolio first, deeper tools from a selected product or sidebar expansion.

### Required screens and experiences

1. **Command Center dashboard:** gorgeous header with the portfolio health summary; a small featured `Needs Attention` strip; overview tiles for apps, healthy environments, uncommitted codebases, failing pipelines, and new leads; recently opened projects; a compact activity stream; short list of deploy drift; favorites with one-click terminals. Every tile navigates to filtered underlying evidence.
2. **All Products:** searchable/filterable table or beautiful dense cards; product icon/name, tags, local/remote presence, environment count, live status, latest deploy, lead trend, last opened. Filter by stack, organization, local-only, GitHub-only, production attached, broken, changed, and archived. Multi-select only for safe read-only batch actions.
3. **Product Overview:** single high-quality page with title, domain, description, tags, environment selector, hero status, `Open Terminal` primary action, and concise cards for Local, GitHub, Production, Business, Health, and Quick Actions. Show links to a GitHub repo, local path, production dashboard, and site. Card details are clickable.
4. **Development & Git:** list each checkout/worktree; current branch and HEAD; dirty/untracked/conflicted/stashed state; ahead/behind default and tracking branches; last fetch time; open diffs; incoming PRs; CI runs. Clearly distinguish local checkout, remote branch, and release artifact.
5. **Environments & Deployments:** development/staging/production tabs; services per environment; deployed commit or build tag; deploy source and timestamp; CI conclusion, actual health evidence, change history, and local-vs-live drift. Show `Verified`, `Reported`, `Stale`, or `Unknown` evidence labels.
6. **Leads & Metrics:** KPI cards, 7/30/90-day spark lines, funnels, new customer/lead stream, revenue or subscriptions where connected, conversion metrics, source/system labels, and last-refresh timestamp. One product can merge multiple sources without double-counting. Safe drill-down shows masked records by default.
7. **Connections:** provider cards with capability, scope, connection state, rate limits, test result, and `Connect / Reconnect / Disconnect`. `Connection Doctor` walks users through DNS/TLS, authentication, permissions, endpoint capability, and last good response without displaying secrets.
8. **Secrets & Variables:** premium but highly functional vault view with `Global`, `Organization`, `Product`, and `Environment` scopes, inheritance preview, conflict resolution, shadowing warnings, masking, permissions, rotation reminders, origin (Keychain, 1Password CLI if available, env reference, SSH agent), and access audit. Secrets are not casually exposed in UI.
9. **Terminal and Tasks:** saved terminal profiles, recent sessions, custom action recipes, last exit status, logs with redaction and safe copy; open in Terminal.app, iTerm2, Ghostty, Warp only where the corresponding installed app offers a verified integration. Optionally build a genuinely usable PTY-based embedded terminal after native external launch works.
10. **Activity & Alerts:** one deduplicated chronological feed: commits, PRs, deployments, failing checks, recovered checks, new leads, custom events, auth failures. Filters, acknowledgments, thresholds, snoozes, and deep links; no noisy notification avalanche.
11. **Add Product wizard:** choose `Local Folder`, `GitHub Repository`, `Server / SSH`, or `Manual`; inspect read-only; show detected candidates, propose relationships and environment mappings; let user approve. Supports drag/drop multiple directories and importing GitHub organizations with paging.
12. **Settings & Diagnostics:** app/theme, accent, preferred terminal/editor, project roots, polling policy, privacy/retention, update channel, keyboard shortcuts, trusted executables, CLI setup, provider connections, troubleshooting, logs, data export/import, about/version.

### Interaction shortcuts

- `Cmd+K`: command palette searchable across products, environments, commands, saved terminal presets, and links. Do not place secret values in results.
- `Cmd+O`: open the selected project in terminal or offer a concise choice when several checkouts are mapped.
- `Cmd+Shift+O`: open in configured editor.
- `Cmd+R`: refresh current page.
- `Cmd+,`: settings.
- Global hotkey optional and user-configurable. Menu bar icon with a compact fleet health popover, favorite project launchers, and actionable alerts. Avoid requesting Accessibility permission if this feature can work without it.
- Right-click context menus throughout. Drag a local folder into the app. Use Quick Look, Finder reveal, share/copy, and deep links where appropriate.

## 3. Domain model and persistence

Create explicitly modeled relationships with stable UUIDs, versioned schema migrations, integrity checks, and referential behavior. A suggested model:

- `Organization` / `Workspace`: display name, tags, settings, shared connections.
- `Product`: stable ID, name, icon, owner, description, tags, URLs, favorites, lifecycle state (`idea`, `active`, `maintenance`, `retired`).
- `Component`: belongs to a product; backend, frontend, plugin, mobile, worker, infrastructure, database, etc.
- `Repository`: provider, owner/repo, default branch, URL, SSH/HTTPS URL, remotes, fetched metadata, linked components.
- `LocalCheckout`: path security bookmark as needed, repository link, branch, worktree root, last inspection, availability.
- `Environment`: product-scoped named target, tier, criticality, domains, providers, linked components and connections.
- `Deployment`: component + environment + release reference + deployment evidence + health snapshot + source + event time.
- `Connection`: provider type, display name, account identity, nonsecret config, capabilities, scope grants, credential reference.
- `CredentialReference`: Keychain identifier/external secret reference, scope, type, timestamps, expiry; **never the secret value**.
- `VariableDefinition` / `SecretBinding`: key, scope, target sessions/recipes, conflict policy, required/optional, secret flag, origin.
- `ActionRecipe`: typed template, executable identifier, argv, working directory, env bindings, safety classification, confirmations, supported platforms.
- `TerminalProfile`: terminal app, project checkout, working subdirectory, shell, optional command/recipe, selected variable allowlist.
- `MetricDefinition`, `MetricSample`, `LeadEvent`, `HealthCheck`, `Incident`, `ActivityEvent`, `SyncState`, `AuditEvent`.

Use SwiftData if it meets migration and background concurrency requirements cleanly; use a well-supported local SQLite abstraction if justified. Put networking, Git inspection, launchers, secret storage, adapters, and state computation behind clear protocols. SwiftUI views must not contain provider-specific networking code or execute arbitrary subprocesses. Keep bounded cache history and configurable retention. Store file bookmarks carefully; never persist absolute paths as the only recovery mechanism. Export safe configuration as versioned JSON with credential placeholders, never plaintext secrets. Offer backup/restore validation and clear cache separately from deleting product definitions.

### Truth and freshness matter more than visual green dots

Represent every remote fact with `observedAt`, `source`, `confidence/evidence`, and `expiry`. Distinguish:

- `Local HEAD`: from an inspected checkout.
- `GitHub HEAD`: from a fetched branch tip and last refresh time.
- `CI artifact`: built successfully from a specific SHA; **not necessarily deployed**.
- `Reported deployment`: a CI/provider record stating that SHA was deployed.
- `Runtime verified deployment`: target reports its running build SHA / version through authenticated API, release file, or an approved SSH inspection.

Never infer production SHA merely from `main`, a green CI badge, or the newest GitHub release. Display uncertainty explicitly. Prefer a readable relationship view: `LOCAL → GITHUB → STAGING → PRODUCTION`, with SHA, timestamp, status, and source at each node. Add compare views for `local vs remote`, `remote vs production`, `staging vs production`, and `last good production vs current production`, based on known evidence. If merge/ancestry cannot be computed because the commit graph is unavailable, show `Not enough history` and an appropriate remedy rather than making up an ahead/behind number.

## 4. Import and local project discovery

Make onboarding unusually good:

- Choose a directory or watch one or more explicitly approved roots. Find `.git` folders/files and detect Git worktrees, nested repositories and monorepos; avoid symlink loops, scanning the entire home folder, package caches, `node_modules`, `.venv`, `vendor`, and gigantic ignored trees. Honor limits and cancellation.
- Parse common **nonsecret** metadata: `.git/config` remotes, `package.json`, `composer.json`, `pyproject.toml`, `Cargo.toml`, `Package.swift`, Xcode projects, `docker-compose.yml`, `Dockerfile`, WordPress plugin headers, `README`, and safe deployment metadata. Avoid reading or importing `.env`, private keys, `.npmrc` credentials, and other secret-bearing files without user initiation.
- Suggest matching GitHub repos from remotes. Suggest component types, stack badges, start commands, dev server URLs, ports, Docker Compose services, and a safe initial terminal working directory.
- Show a review sheet before saving discovered projects. Offer merge when a repo already belongs to a product. Do not create duplicate products just because a project has several checkouts.
- GitHub-only imports should immediately offer `View remote`, `Clone`, `Link existing checkout`, `Add to product`, and `Open in browser`. Cloning is an explicit user action and selects a destination; never overwrite an existing folder.
- SSH-only imports should accept a host alias from the user's existing `~/.ssh/config` where possible, then let them configure read-only status probes without copying private keys into the app. Check `known_hosts`; never silently accept a new or changed server identity.
- Support a manual project with nothing connected and allow incremental enrichment later.

Discovery must be repeatable and idempotent; re-scan should update metadata and offer diffs, not erase user-customized data.

## 5. One-click terminals, editors, local tools, and agents

This is core functionality, not an afterthought. A product favorite should open a terminal at the correct checkout in one click, with an obvious selected environment. It should work for paths containing spaces, quotes, apostrophes, non-ASCII text, or unusual characters.

1. Support default Terminal.app with a robust, permission-aware native launch. Research and verify the actual supported Apple Events / AppleScript / NSWorkspace behavior on the machine. Obtain Automation permission only when required; give a real fallback when denied. Never paste unsanitized paths or secret strings into shell commands or AppleScript.
2. Support installed iTerm2, Ghostty, and Warp using only verified documented integrations, with per-app capability detection. Do not promise unsupported terminal-control APIs. If a terminal lacks safe cwd control, explain this and provide a reliable fallback.
3. Support VS Code, Cursor, Xcode, Finder, browser dashboards, GitHub, and configurable editors via system-supported launch or verified executable paths.
4. Support command presets for `Open Terminal`, `Run Tests`, `Start Dev Server`, `Docker Compose Up`, `Open Logs`, `SSH to Staging`, `Open SSH Session`, `Run Migration Dry Run`, and custom named actions. The app should detect and recommend actions, but only run user-approved presets.
5. Use `Process.executableURL`, argument arrays, and `currentDirectoryURL` for subprocess invocations. Never concatenate untrusted file paths or settings into `sh -c`, terminal AppleScript, or remote SSH commands. If a shell is essential, use reviewed templates and proper argument handling, with tests covering shell metacharacters.
6. Add a project-specific `Open with AI Agent` action that detects installed `opencode`, `claude`, `codex` (or configurable programs), opens at the correct project, and optionally passes a **sanitized, nonsecret** project context file or instructions. Do not transmit all credentials or private source contents to an external AI service by default.
7. Session history tracks app, product, checkout, environment, start time, safe command identifier, and optional exit status. Do not store plaintext shell transcripts or secrets by default.
8. Embedded PTY tabs are optional after external launcher works. If built, support terminal resize, interactive commands, Unicode/ANSI, signal handling, process cleanup, accessible keyboard navigation, and shell lifecycle rather than embedding a fake text view.
9. A safe `Copy command` fallback is available when OS automation is disabled. Never claim `Opened` unless the target app was actually invoked successfully.

## 6. Vault, connection profiles, and environment variables

This feature must be engineered as if it will hold real production API credentials.

### Secure by default

- Store individual credentials in **macOS Keychain** using the Security framework and explicit accessibility/access-control policies. Use app or helper code-signing identity/access groups correctly. Metadata may live in SwiftData; actual secret bytes may not.
- Accept API keys, OAuth tokens, database URLs/passwords, WordPress application passwords, webhook secrets, SSH identity *references*, and plain nonsecret variables. Prefer existing SSH agent / `~/.ssh/config` for SSH. Do not duplicate or copy raw SSH private keys into ForgeDeck unless there is an explicit, justified workflow.
- Secrets default to masked; revealing/copying highly sensitive production values requires deliberate user interaction and appropriate local authentication, configurable timeout, and auditable event. Never expose production values in tooltips, notifications, command palettes, accessibility snapshots, telemetry, logs, or crash dumps.
- Plan for token refresh, expiry, revoked credentials, least-privilege permissions, rotation reminders, secure deletion, and provider-specific failure diagnostics. Prefer provider OAuth and short-lived tokens where supported.
- Support references to an existing secret manager (for example, `op` CLI if installed) without turning ForgeDeck into a replacement for every password manager.
- Never create or commit plaintext `.env` containing prod credentials. Never upload local secrets to a ForgeDeck cloud service. The product must work local-first without a ForgeDeck server.

### Variable scopes and resolution

Implement explicit precedence with a preview before launching any process:

`Global defaults < Workspace/Organization < Product < Component < Environment < Terminal Profile / Action override`

Each binding has a scope, environment whitelist, allowed command/recipe uses, and source. Show whether a name is inherited, overridden, missing, expired, or blocked. Prevent accidental production credential inheritance into local development. `production` and `development` must be separate contexts, not merely labels applied to the same all-powerful secret set.

### Terminal/CLI secret injection model

Deliver a **real and safe** way for explicitly approved local commands to receive selected values:

- Provide a companion CLI, tentatively `forgedeck`, with `list`, `status`, `open`, `env list`, `doctor`, `actions list`, and `exec` commands. The app and CLI use a carefully designed signed helper, XPC, or authenticated same-user IPC as appropriate. Test each trust boundary. A Unix socket with mode `0600` alone does **not** authenticate code against another malicious process owned by the same macOS user.
- Primary supported secret execution mode: `forgedeck exec --product <id> --environment development --profile <profile> -- <executable> <args...>` resolves only allowlisted secrets just before child launch and passes them in memory through the child's environment, with warnings about inherited-process environment exposure. Do not print the environment or place secrets on the command line.
- `forgedeck shell --product ... --environment ...` may be offered as an explicitly acknowledged convenience mode where a user wants a full session with selected exported variables. State clearly that interactive shells and descendants can expose environment data. Do not promise zero-leak terminal sessions or force all secrets into every shell.
- Prefer short-lived, scoped runtime credentials for production actions. If injecting a production secret into an arbitrary tool is necessary, show a production-colored confirmation with exact secret names and process, request authentication when configured, and audit the grant.
- Avoid temporary plaintext files, shell history entries, `set -x`, terminal command strings, launch arguments, or broad environment dumps. Redact output from known secret values and provider tokens while also acknowledging that generic output cannot be guaranteed free of sensitive data.
- Provide tests that attempt to retrieve secrets from persisted settings, log files, process argv, CLI help, exported config, crash diagnostics, and terminal launch command strings. Reject accidental leakage.

## 7. Integrations architecture

Build a provider SDK-style connector system. Each connector declares capabilities rather than forcing every vendor into one simplistic `API integration` type.

Suggested protocols/interfaces:

- `RepositoryProvider`: list repos, branches, commits, PRs, checks, releases, deployments.
- `DeploymentProvider`: environments, deploy status, release SHA, rollout evidence, rollback capability, links.
- `RuntimeProbe`: authenticated app version, health, build artifact and dependency checks.
- `MetricProvider`: counters, time series, funnels, deduplicated lead events, revenue, source attribution.
- `LogProvider`: query last errors, bounded log tail, severity and deep links.
- `ConnectionVerifier`: test auth, permissions, endpoint reliability, scopes, TLS, data freshness.
- `CommandExecutor`: local process, allowed external terminal action, approved SSH command, provider API action.

All connectors implement consistent result semantics: typed successful response, partially available, unauthorized, rate limited, unavailable, malformed response, unsupported capability, unknown. Attach freshness and source to every value. Honor retry backoff, rate limits, conditional requests/caching, pagination, and cancellation. Network tasks never block the main thread. Provide a documented connector contract with test fixtures and a path for adding new connectors without touching UI views.

### Integrations to implement in order

**Tier 1, complete and real:**

1. Local file system / Git: checkout detection, clean/dirty/conflict state, branch, remotes, recent commits, ahead/behind after safe fetch, worktree support, file existence.
2. GitHub: authenticated repo listing, branches, PR summaries, checks/workflow runs, release records, deployments, latest source SHA. Use fine-grained read permissions by default; OAuth/device flow or a narrowly scoped token through Keychain. Handle rate-limit and auth-error UX. Do not assume every Actions success means production is current.
3. HTTP/HTTPS health and authenticated runtime status: structured response validation, SSL/TLS verification, limited timeout, safe redirects, optional headers from secret references, no SSRF from untrusted remote manifests.
4. SSH: use the system SSH client/config/agent, known-host verification and opt-in command allowlist. Read-only status inspection first, no shell command synthesis from remote API data.
5. Docker/local services: detect installed CLI and context, container/service status read-only, service logs with bounded output; support Docker Compose recipes after permission.

**Tier 2, solid connectors with genuine data when configured:**

- GitHub Actions / deployments as a distinct provider capability (not conflated with runtime state).
- Generic webhook/event source and versioned REST metrics adapter.
- Stripe for subscriptions, MRR-ish aggregates, charges/refunds where permitted; define metrics precisely and never imply Stripe's event count is the same as app leads.
- WordPress/WooCommerce and a small **ForgeDeck Companion** plugin for owned sites: site version, health, deployment markers, order/contact/lead counts if expressly enabled and scoped. Consider TierBook-specific adapter as optional, separate capability.
- Analytics (Plausible/PostHog or similar), error tracking (Sentry), uptime probe, and one or two major deploy providers selected from actual detected usage (for example Vercel, Cloudflare, Railway, Render, Fly). Make unknown providers pluggable instead of inventing API behavior.
- Generic SQL read-only connector **only with explicit scope and policy**, bounded queries, safe timeouts, read-only accounts, row caps, and no public database exposure. Prefer a project-owned metrics API to direct production SQL access.

Tier 3, optional after core is shipped: GitLab, Bitbucket, multiple GitHub accounts, scheduled notification digests, cost telemetry, custom dashboards, local MCP integrations, and cloud sync designed around client-side encryption. **Do not** let Tier 3 delay a working release.

## 8. Companion endpoints inside repos we own

Because I own my source code, design optional libraries that each SaaS app can adopt to report trusted runtime and business information. ForgeDeck must function without these libraries; a companion endpoint is an enhancement, not a gate.

### Companion API contract

Versioned, documented, minimal capabilities. Suggest standard routes:

- `GET /_forgedeck/v1/manifest` — application ID, schema version, enabled capabilities, declared environment, component IDs, safe metadata.
- `GET /_forgedeck/v1/status` — current runtime build SHA/tag, deployed time, boot time, health state, dependency summaries, time of report.
- `GET /_forgedeck/v1/metrics?window=24h` — whitelisted counters, windows, source label, timestamp, never unconstrained SQL.
- `GET /_forgedeck/v1/leads?cursor=...` — **optional**, least-privilege redacted lead events with paging and bounded time range. Default response is aggregate counts without personal contact fields.
- `GET /_forgedeck/v1/events?cursor=...` — optional change/incident/lead events with deduplication identifiers.

A concrete default response shape (adapt as needed, keep versioning):

```json
{
  "schema_version": "1.0",
  "product_id": "example-product",
  "component_id": "backend",
  "environment": "production",
  "observed_at": "2026-11-15T16:00:00Z",
  "release": {
    "commit_sha": "0123456789abcdef0123456789abcdef01234567",
    "version": "1.8.2",
    "deployed_at": "2026-11-14T12:30:00Z"
  },
  "health": {"state": "healthy", "checks": [{"id": "database", "state": "healthy"}]},
  "metrics": {"leads_24h": 12, "signups_24h": 9},
  "capabilities": ["status", "metrics"]
}
```

This is a **contract example**, not a live data sample. The UI must label any fixture accordingly.

### Security for companions

- HTTPS required outside localhost. Scoped, revocable, rotatable credentials; short-lived auth preferred. Shared access tokens only when properly protected and necessary, and store token hashes server-side where feasible. Optional request signing with timestamp and nonce/replay defense for supported installations.
- Default deny: no routes enabled until configured; no public user/customer data; no admin mutation API in v1. Token scopes like `status:read`, `metrics:read`, `leads:read` with separate privileges. Validate environment and product identity rather than believing arbitrary remote claims.
- Return summarized, anonymous data by default. If lead contact details are enabled, require explicit consent, authorization, strict field allowlist, and user-configurable retention. Do not display sensitive healthcare or payment data on the home dashboard.
- Implement rate limits, bounded data windows, cursor pagination, request/audit logs that do not include tokens, and stable versioned schemas.
- If a companion lives in WordPress, implement as a separate optional small plugin or a nonintrusive module with REST API permission callbacks and capability checks. If a companion lives in Node/Next.js/Python/PHP, supply a small independently tested library or example package.
- Never automatically insert or deploy a companion into existing production repos. Generate an optional patch/PR in a separate branch only upon explicit user approval, with tests, security review, and rollout/rollback guidance.

### Deployment fingerprints

Offer a safe integration recipe for CI to embed the commit SHA, version, build ID, and build timestamp into a runtime-readable manifest or status endpoint. Teach the app how to map deployments to exact components and targets. Verification must tell the difference between the source repository's `main` and the artifact actually running on a server, including canary/multiple-instance cases (report mixed revision if observed).

## 9. Business and operational intelligence

ForgeDeck is as much a SaaS **owner dashboard** as a developer launcher. Make the data actionable, not just decorative:

- Metric definitions per product and provider, with customizable names, units, target, rolling window, aggregation method and data provenance.
- Lead sources: contact forms, CRM/TierBook inquiries, free trials, WooCommerce purchases, demo requests, newsletter opt-ins. Allow source mapping, event deduplication, and separate `lead`, `signup`, `paid conversion`, `renewal`, `cancellation` events.
- Overview charts: 24h, 7d, 30d, 90d; absolute counts and change compared with a corresponding prior period; handle missing data without plotting false zero values.
- Small recent lead inbox (new/read/flagged/handled), a product deep link to the originating admin system, optional notifications for high-priority events. Bulk exports require explicit action and privacy warning.
- Revenue cards only when an actual authoritative payment source is attached. MRR/ARR calculations must define trials, churn, discounts, net/gross, and refunds; do not fabricate a canonical business metric by summing unrelated provider totals.
- Status and alert rules: HTTP unhealthy for 3 consecutive checks, deploy failed, production release differs from intended target, secret expiring, GitHub Actions broken, lead ingest stalled, new high-value lead. Debounce, suppress duplicates, allow acknowledgment and snooze.
- `Portfolio Pulse` provides 3–5 genuinely useful natural language **templated** insights derived from measured data, e.g. `Production version for X is 4 commits behind verified staging` or `Y has 12 new leads from the last 24 hours`. An AI summarizer is optional and never receives secrets or raw lead PII without opt-in.
- Provide offline last-known snapshots with obvious `as of` timestamps and freshness labels.
- Optional `Morning Brief` within the app and menu bar: what shipped, what's broken, what grew, and what's waiting. Avoid cloud push requirements for a desktop-only first release.

## 10. Lifecycle management and safe actions

Build an actual progression instead of a static status page:

1. **Idea / Prototype:** local folder, notes, stack, quick open, basic Git.
2. **Development:** checkout(s), task presets, development variables, dev services, testing, branch/PR status.
3. **Staging / QA:** staging env, deployment evidence, smoke checks, compare to production, launch test tools.
4. **Production:** verified runtime fingerprint, error rate, leads/revenue, production-specific secret boundary, alerts, runbooks, release/rollback references.
5. **Maintenance:** dependency or cert expirations, CI failures, error feed, backups status (if verifiable), follow-up tasks.
6. **Archived:** preserve safe metadata and history, disable polling and mutating actions, revoke connections on request after confirmation.

For actions classify `read-only`, `local write`, `remote write`, and `production critical`. Start with **read-only by default**. Production deploy, migrations, rollbacks, restarts, destructive scripts, and secret rotation always require explicit, contextual confirmation, exact target preview, no default broad permissions, and an audit event. Support dry-run when the provider offers one. Never auto-deploy merely because a GitHub branch advanced. Build UI affordances for actions before enabling any risky command. Read-only remote status is still a security-sensitive activity: only use configured endpoints and host identities.

### Runbooks / task recipes

Store reviewed action recipes with:

- stable ID and readable label;
- target product/component/environment;
- executor kind (`local`, `ssh`, `provider-api`);
- executable and explicit argv array or whitelisted action template;
- required secret references and grants;
- preconditions, confirmation tier, timeout, retry policy;
- expected output and failure handling;
- immutable execution log metadata (secrets redacted).

Offer recommended templates but do not guess dangerous commands for user infrastructure. A recipe can open a runbook URL instead of executing if safe automation is unavailable.

## 11. Native macOS architecture

Use a clean separation roughly like this (adapt names to the repo/toolchain):

```text
ForgeDeck/
  App/                   # SwiftUI App entry, scenes, menu bar, commands, routing
  DesignSystem/          # tokens, components, iconography, screenshot fixtures
  Features/
    CommandCenter/ Portfolio/ Product/ Git/ Deployments/
    Leads/ Connections/ Secrets/ Terminals/ Activity/ Settings/
  Domain/                # entities, states, typed errors, business rules
  Persistence/           # local models, migrations, safe config export
  Services/
    ProjectDiscovery/ GitService/ TerminalLauncher/ SecretVault/
    ProcessRunner/ ConnectionDoctor/ RefreshScheduler/ AlertEngine/
  Connectors/
    GitHub/ SSH/ HTTP/ Docker/ WordPress/ Stripe/ GenericMetrics/
  Security/              # authorization policy, secrets redaction, audit, trust
  CLI/                   # forgeDeck CLI target / signed helper as appropriate
  Resources/             # icons, previews, fixtures (all marked demo)
Tests/
  DomainTests/ ConnectorTests/ SecurityTests/ IntegrationTests/ UITests/
Companions/
  contract/              # JSON Schema, docs, example responses
  wordpress/             # optional tested module/plugin
  node/                  # optional minimal middleware example
  python/                # optional FastAPI example
scripts/
  build.sh test.sh snapshot.sh lint.sh package.sh doctor.sh
config/
  sample-projects.json   # safe configuration examples, no real secrets
.docs-or-docs/           # actual /docs location per operating contract
```

Prefer a native SwiftUI macOS app with Swift concurrency / actors, `URLSession`, `Security`/Keychain, `OSLog` with privacy annotations, Foundation `Process`, NSWorkspace and AppKit integration, Swift Testing/XCTest and XCUITest. Apply actor isolation thoughtfully. No blocking network, subprocess, crypto, or repository scan operations on the main actor. Handle app termination, task cancellation, stale bookmarks, revoked tokens, SSH host failures, daemon/helper restarts, and offline state gracefully.

### Packaging and signing

- Build a launchable `.app` with version/build metadata and a useful icon. Provide a one-command local build, a one-command test run, and a documented installation path.
- This is a power-user app needing local repo, terminal, and SSH control. Prefer **direct Developer ID distribution** rather than assuming Mac App Store restrictions are compatible. Investigate and document sandbox entitlement tradeoffs rather than turning off protections thoughtlessly.
- For distribution outside the Mac App Store, implement hardened runtime, code signing, notarization steps, and a safe update plan. If signing credentials are not present, deliver an unsigned/ad-hoc-signed local development `.app` and a reproducible documented signing procedure. Never claim notarization without successful validation.
- Verify the app with real OS permission prompts and revocation. Avoid prompts for Full Disk Access, Accessibility, Automation, or admin privileges unless essential to a specific enabled feature.
- Do not open remote listener ports to control the app. If a local agent/CLI API is offered, bind it locally, authenticate callers with appropriate platform primitives, use least privilege, and expose read-only capabilities by default.

## 12. CLI and optional agent/MCP automation

The companion command line is important for developers who already use OpenCode/Claude/Codex:

```text
forgedeck list
forgedeck status <product-slug> [--json]
forgedeck open <product-slug> [--checkout <name>] [--terminal <name>]
forgedeck doctor [--product <slug>]
forgedeck env list <product-slug> --environment development
forgedeck actions list <product-slug>
forgedeck exec --product <slug> --environment development --profile tests -- npm test
```

CLI `--json` output is stable, typed, documented, and redacted. Passwords and token values never appear in stdout, even with verbose logging. Install the CLI in a normal user-writable location or provide clear `PATH` setup; do not silently modify shell profiles. Provide Shell Completion if practical.

Optionally use the BAMA `agent-cli` skill to implement a **permissioned local MCP adapter** with safe tools such as `list_products`, `get_project_context`, `read_git_status`, `get_deployment_evidence`, `read_metric_summary`, and `open_project`. Mutating tools require app-level user approval and are disabled by default. An AI agent must not be able to query the secret vault simply by asking. Provide a human-readable project context export scrubbed of tokens, customer data, and absolute private file content where possible.

## 13. Quality bar and tests

Write automated coverage alongside functionality. Minimum required tests:

**Domain and correctness**
- Same product with multiple repos and checkouts; Git worktrees; detached HEAD; dirty/untracked/staged/conflicted repo; renamed/missing checkout; path with spaces/special characters; clone collision; shallow history.
- GitHub repo HEAD advances without any new deploy: production remains on old verified SHA. CI succeeds but deployment fails: show failure. Staging and production differ. Mixed deployed nodes are reported honestly. Missing evidence shows `Unknown`.
- Provider outages, HTTP 401/403/404/429/5xx, invalid JSON, bad timestamps, offline time, stale caches, revoked credentials, expired TLS, malformed events, pagination and deduplication.
- Variables inherit/override correctly and production secrets cannot silently resolve into development sessions.
- Metrics avoid double count and honor time zones, late arrivals, partial intervals, and source-specific windows.

**Security**
- No secrets saved to application database, JSON export, Git commit, UI screenshots, logs, action history, notifications, terminal AppleScript commands or argument arrays.
- Arbitrary folders containing quotes, semicolons, backticks, `$()`, newlines, and Unicode cannot inject shell commands.
- Approved SSH host key changes halt connection. No blind `StrictHostKeyChecking=no`. SSH probes cannot use untrusted server-provided command fragments.
- Production actions are impossible without a grant and contextual confirmation. Denied OS permissions produce a viable fallback.
- API scope checks and companion auth are exercised, including expired and revoked token cases.
- Local CLI/agent access cannot escalate from a read-only integration to a prod write capability through forged arguments.

**UI and build**
- Use BAMA snapshot tooling on *all required screens* in dark/light, populated/empty/error/loading states. Capture a project with many components and several environments.
- Verify keyboard navigation, VoiceOver labels, context menus, focus, dynamic resizing, partial offline startup, alert feedback, command palette, and no silent failures.
- Integration tests with temporary local repos, mock HTTPS endpoints, dummy GitHub fixtures, temporary Keychain items (cleaned up), fake SSH command executor, and a mock launch target. Do not require live credentials for CI.
- Profile startup, project discovery over many repos, fast scroll, and background refresh. Cache expensive provider calls; cancel out-of-view work if appropriate.

**Shipping gates**
- Clean compile of app and CLI with warnings reviewed.
- All tests green, with failures documented rather than hidden.
- A human or automation can install and launch the `.app` using provided instructions.
- The onboarding wizard can add a local repo, GitHub-only project, and SSH-only record. One-click terminal opening genuinely works on a tested terminal.
- At least Git, GitHub connector plumbing with testable authenticated path, runtime HTTP probe, Keychain secret storage, and real masked-variable execution path are complete.
- Dark and light visual passes succeed, with snapshots attached to the implementation report.
- No destructive production operation occurs during testing.

## 14. Implementation milestones and order

Follow BAMA user-story methodology. Break work into checkable vertical slices and commit each story. These are **implementation priorities**, not permission to omit the remaining deliverable.

### M0: Research, brief, skeleton, design system
- Inspect local toolchain and BAMA. Write docs. Create a minimal SwiftUI project, working build/test/snapshot scripts, models, storage strategy, theme tokens, main shell, source-controlled fixtures.
- Done when: app launches to a beautiful empty dashboard in dark and light, with automated smoke tests.

### M1: Best-in-class project catalog and local launcher
- Implement product hierarchy, local folder discovery, favorites, search/filters, product overview, actual Terminal.app opening, editor/Finder links, command palette, settings. Include migration and safe export.
- Done when: real local repos can be imported and opened in terminals repeatedly, including complicated paths, and UI shows honest Git state.

### M2: GitHub, Git drift, CI, deployed-version truth
- Auth/connect GitHub with Keychain, enrich projects, imports, workflow and deployment APIs, typed evidence model, local/remote/production comparison. Add generic authenticated runtime probe and offline caches.
- Done when: remote source SHA and verified/report-only production SHA are distinct and explainable; tests cover fake-green scenarios.

### M3: Vault, variable scopes, connections, CLI
- Keychain vault, credential references, environment resolver, session profiles, scoped process execution, connection testing, CLI commands, audit events. No plaintext secrets.
- Done when: a selected real local subprocess receives only granted environment variables, raw secrets are absent from logs/export/argv, and denial behavior is correct.

### M4: SaaS metrics, leads, health and monitoring
- Generic metrics contract, real runtime status adapter, lead activity views, refresh scheduler, source attribution, alert engine, bounded caching, menu bar overview. Add a fully tested WordPress/Node companion example where appropriate.
- Done when: one configured test endpoint feeds real-time-ish live data with source/freshness evidence and dashboard drilldown; demo fixtures remain clearly separate.

### M5: Advanced lifecycle and managed integrations
- Docker/SSH inspectors, environment inspector, runbooks/action recipes, deployment history, improved Git/CI linkages, safe shortcuts, connection doctor, optional approved production actions, user-created dashboards.
- Done when: each infrastructure type has a coherent read-only management path with clear error recovery and action permissions.

### M6: Fit and finish, performance, security review, packaging
- Test suites, accessibility, responsive layout, screenshot refinements, leak tests, robustness, diagnostics, help, installer/build artifacts, direct distribution signing/notarization workflow, future roadmap.
- Done when: app is installed locally, daily-use workflows work, final test results are documented, and unreached external integrations are explicitly identified.

## 15. Acceptance walkthroughs (agent must actually execute)

1. **First use:** Launch offline. Add three demo products. The dashboard is elegant, projects remain saved across restart, and fixture values are marked Demo.
2. **Local repo:** Add a real local test repo. Open it in Terminal with one click; check `pwd`; return to ForgeDeck and see exact branch and dirty state. Repeat using a path containing spaces and apostrophes.
3. **Multiple codebases:** Add one SaaS with a frontend repo, backend repo, WordPress plugin, and optional mobile app. Change each checkout independently, with one product-level dashboard and per-component details.
4. **GitHub-only:** Add a GitHub URL with no checkout. See remote status and an explicit `Clone` option. Clone to a user-selected folder without overwriting anything; link to existing product.
5. **Live vs local:** Simulate production reporting SHA A, GitHub `main` reporting SHA B, and local checkout at SHA C with uncommitted work. All three statuses must stay distinct and traceable with evidence and timestamps.
6. **Production unknown:** Remove production runtime permission and deployment record. Show `Unknown` / `Authentication required`, never `In sync`.
7. **Secrets:** Save two scoped test tokens in Keychain. `forgedeck exec` with a development-only profile injects its permitted token into a controlled test process. The production token is denied. Neither value appears in app database, action logs, shell arguments, or exported configs. Rotate a token and verify dependent connection behavior.
8. **Leads:** Use local test API returning 12 new leads, 9 signups and later an additional event. Verify total, last 24-hour window, badge updates, event dedupe, source and freshness. Remove API connectivity; see `Stale` rather than 0.
9. **SSH:** Link a test SSH config alias. Observe proper host verification and useful diagnostics for unknown host or auth failure. No implicit remote mutation.
10. **Incidents:** Simulate three consecutive HTTP health failures then recovery. Create exactly one alert/recovery sequence, not repeated duplicate notifications.
11. **UI:** Inspect every required screen in light and dark, smallest supported window and large Mac display. Fix clipping, contrast, disabled states, confusing labels, and fake interactivity.
12. **Release:** Run the documented build/test commands from a clean checkout; install and open the `.app`; provide a reproducible release build process and a candid feature/completion matrix.

## 16. Deliverables

Produce all of the following, in the actual repository:

- Working native ForgeDeck `.app` and complete Swift source, not only a Figma-style screenshot.
- Tested `forgedeck` CLI or the clearly documented executable/IPC alternative with required commands.
- Elegant light/dark UI, icon, onboarding, portfolio dashboard, product details, Git/source/deployment tracking, variables/vault, metrics/leads, connection doctor, terminal integration, settings.
- Safe connector framework and at least the Tier 1 connectors; documented extension points, genuine tests, and clearly labeled demo fixtures.
- Optional versioned companion libraries/example packages with protected APIs and tests; no unauthorized changes to other apps.
- Architecture/security/UX docs, connector contracts, source-of-truth model, migration story, user manual, troubleshooting, CI/build instructions, and prioritized backlog.
- Snapshot gallery from the running app, test report, and security check report.
- Release script, actual local build artifact, and instructions for signing/notarization when credentials are available.
- Final summary with a truthful `Implemented / Partial / Planned` table, remaining risks, and exact next steps.

## 17. Architecture and product decisions to preserve

- **Native SwiftUI macOS, not Electron/Tauri/webview.** Rich enough to feel like a first-class Mac utility.
- **Local-first and no ForgeDeck cloud dependency.** Your SaaS systems remain where they are.
- **A product can own multiple repos/components/environments.** Repo != app != deployment.
- **Production source of truth is the runtime/deployment evidence, not GitHub's newest commit.** Always show freshness/provenance.
- **Keychain-backed secret references, not SQLite-stored plaintext.** Scoped opt-in process environment injection, with honest threat model.
- **Read-only by default for external systems.** No silent deployment, migration, restart, or companion installation.
- **Expandable adapter protocol.** Integrations can be added without reworking core views.
- **Test before claiming success.** Genuine Mac launches, genuine file discovery and terminal actions, genuine fixtures and checked failure cases.
- **Small and polished first.** Delightful daily-use workflows are more valuable than 50 unfinished integration logos.

## 18. Start execution now

1. Inspect the current workspace, platform/toolchain and BAMA instructions.
2. Write the short product brief, component architecture, first 15 prioritized user stories, threat model, and design references.
3. Bootstrap SwiftUI + local data + BAMA screenshot/test harness and **build/launch the app immediately**.
4. Implement and verify each milestone. Use real UI inspection and adapt the design based on screenshots. Keep a current engineering log and clear commit history.
5. Continue autonomously on safe local work. Seek permission only for specific external/production mutations or unavailable credentials, and finish everything possible without them.

**The outcome I want is a beautiful, dependable native Mac command center I can actually use to run a portfolio of software products, not a polished shell around disconnected demos.**

---

### Technical references for the agent to consult at execution time

- BAMA skills and required environment: https://github.com/daveebbelaar/bama
- BAMA agent conventions: https://github.com/daveebbelaar/bama/blob/main/AGENTS.md
- Apple Security and Keychain: https://developer.apple.com/documentation/security
- Apple sandbox/bookmarks: https://developer.apple.com/documentation/security/app-sandbox/
- Apple `Process` arguments: https://developer.apple.com/documentation/foundation/process/arguments
- Apple Developer ID distribution: https://developer.apple.com/developer-id/
- GitHub REST Actions: https://docs.github.com/en/rest/actions/workflow-runs
- GitHub REST deployments: https://docs.github.com/en/rest/deployments

**Review the current upstream docs when implementing rather than treating any example API, parameter, or toolchain version in this prompt as immutable.**
