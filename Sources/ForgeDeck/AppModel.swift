import AppKit
import ForgeDeckKit
import Network
import Observation
import SwiftUI

enum Route: Hashable {
    case overview, projects, deployments, leads, infrastructure, git, terminals, toolbox, secrets, activity, forgemaster
    case product(UUID)
    /// A product on the paired remote Mac, by slug.
    case remote(String)

    var title: String {
        switch self {
        case .overview: "Overview"
        case .projects: "Products"
        case .deployments: "Deployments"
        case .leads: "Leads & Metrics"
        case .infrastructure: "Infrastructure"
        case .git: "Git & CI"
        case .terminals: "Terminals & Actions"
        case .toolbox: "Toolbox"
        case .secrets: "Secrets Vault"
        case .activity: "Activity"
        case .forgemaster: "ForgeMaster"
        case .product: "Product"
        case .remote: "Remote Product"
        }
    }

    var icon: KitIcon {
        switch self {
        case .overview: .overview
        case .projects, .product: .projects
        case .remote: .laptop
        case .deployments: .deploy
        case .leads: .leads
        case .infrastructure: .infra
        case .git: .branch
        case .terminals: .terminal
        case .toolbox: .wrench
        case .secrets: .secrets
        case .activity: .activity
        case .forgemaster: .forgemaster
        }
    }

    /// Pages in the sidebar, in order.
    static let primary: [Route] = [.overview, .forgemaster, .projects, .deployments, .leads, .infrastructure, .git, .terminals, .toolbox, .secrets, .activity]

    var key: String {
        switch self {
        case .product: "product"
        default: title.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-")
        }
    }
}

enum ProductTab: String, CaseIterable, Identifiable {
    case overview = "Overview", issues = "Issues", plans = "Plans", memory = "Memory", development = "Development", environments = "Environments", metrics = "Leads"
    case connections = "Connections", secrets = "Secrets", actions = "Actions", activity = "Activity", mcp = "MCP", settings = "Settings"
    var id: String { rawValue }
}

enum InfraTab: String, CaseIterable { case health = "Health", connections = "Connections", ssh = "SSH", docker = "Docker" }

struct ConfirmRequest: Identifiable {
    struct Check: Identifiable {
        let id = UUID()
        var label: String
        var meta: String
        var ok: Bool
    }

    let id = UUID()
    var title: String
    var message: String
    var checks: [Check] = []
    var footnote = ""
    var isProduction = false
    var confirmLabel = "Confirm"
    /// Press and hold to confirm. Only for remote writes and production; local actions get a plain button.
    var requiresHold = false
    var icon: KitIcon?
    var action: @MainActor () async -> Void
}

struct RunLog: Identifiable {
    let id = UUID()
    var title: String
    var productName: String
    var startedAt = Date.now
    var output = ""
    var exitCode: Int32?
    var isRunning = true
    var task: Task<Void, Never>?
}

struct VariableDraft: Identifiable {
    var id = UUID()
    var existingID: UUID?
    var key = ""
    var scope: VariableScope = .global
    var isSecret = true
    var value = ""
    var origin: SecretOrigin = .keychain
    var locator = ""
    var allowedTiers: Set<EnvironmentTier> = [.development]
    var rotationDays = 0
    var note = ""
    /// Several fields under one name (AWS: AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY). New secrets only.
    var multi = false
    /// A Global secret only these products use. nil: every product.
    var sharedWith: Set<UUID>?
    var fields: [SecretFieldDraft] = [SecretFieldDraft(), SecretFieldDraft()]
}

struct SecretFieldDraft: Identifiable {
    var id = UUID()
    var key = ""
    var value = ""
}

enum SheetKind: Identifiable {
    case addProduct
    case confirm(ConfirmRequest)
    case variable(VariableDraft)
    case probe(productID: UUID, environmentID: UUID)
    case metricSource(productID: UUID, environmentID: UUID)
    case sshHost(productID: UUID, environmentID: UUID)
    case environment(productID: UUID)
    case recipe(productID: UUID, recipeID: UUID?)
    case profile(productID: UUID, profileID: UUID?)
    /// A new profile with its fields filled in, for the person to review and save.
    case profileDraft(productID: UUID, TerminalProfile)
    case connectGitHub
    case doctor(DoctorTarget)
    case runLog(UUID)
    case ciFailure(productID: UUID, runID: Int?)
    case rename(RenameTarget)
    case update(AppRelease)
    case skills(SkillPlan)
    case releaseChannel(UUID)
    case environmentProposals(UUID)
    case runSetup(UUID)
    case leadsSetup(UUID)
    case newProject
    case blueprint(UUID)
    case plan(productID: UUID, planID: UUID)
    /// The New Plan form for a product.
    case newPlan(UUID)
    /// Sidebar groups ForgeMaster or a request suggested, for the person to accept.
    case groupProposals
    /// Export or import a passphrase-sealed keys file.
    case keys(KeysMode)
    /// Review and confirm a batch agent-driven Git sync across dirty/ahead/behind repositories.
    case gitSync
    case remotePlans
    /// One agent session across a sidebar group's products.
    case groupAgent(String)

    var id: String {
        switch self {
        case .addProduct: "add"
        case .confirm(let request): "confirm-\(request.id)"
        case .variable(let draft): "variable-\(draft.id)"
        case .probe(_, let e): "probe-\(e)"
        case .metricSource(_, let e): "source-\(e)"
        case .sshHost(_, let e): "ssh-\(e)"
        case .environment(let p): "env-\(p)"
        case .recipe(_, let r): "recipe-\(r?.uuidString ?? "new")"
        case .profile(_, let r): "profile-\(r?.uuidString ?? "new")"
        case .profileDraft(_, let draft): "profile-draft-\(draft.id)"
        case .connectGitHub: "github"
        case .doctor(let target): "doctor-\(target.id)"
        case .runLog(let id): "log-\(id)"
        case .ciFailure(let p, let r): "ci-\(p)-\(r.map(String.init) ?? "latest")"
        case .rename(let target): "rename-\(target.id)"
        case .update(let release): "update-\(release.version)"
        case .skills(let plan): "skills-\(plan.id)"
        case .releaseChannel(let product): "release-\(product)"
        case .environmentProposals(let product): "env-proposals-\(product)"
        case .runSetup(let product): "run-setup-\(product)"
        case .leadsSetup(let product): "leads-setup-\(product)"
        case .newProject: "new-project"
        case .blueprint(let product): "blueprint-\(product)"
        case .plan(_, let plan): "plan-\(plan)"
        case .newPlan(let product): "new-plan-\(product)"
        case .groupProposals: "group-proposals"
        case .keys(let mode): "keys-\(mode.id)"
        case .gitSync: "git-sync"
        case .remotePlans: "remote-plans"
        case .groupAgent(let group): "group-agent-\(group)"
        }
    }
}

/// What the rename sheet names: a product, a sidebar group, or a new group for a product.
enum RenameTarget {
    case product(UUID)
    case group(String)
    case newGroup(productID: UUID)

    var id: String {
        switch self {
        case .product(let id): "product-\(id)"
        case .group(let name): "group-\(name)"
        case .newGroup(let id): "new-group-\(id)"
        }
    }
}

enum DoctorTarget: Identifiable {
    case github
    case probe(productID: UUID, environmentID: UUID, probeID: UUID)
    case ssh(alias: String)
    case toolchain

    var id: String {
        switch self {
        case .github: "github"
        case .probe(_, _, let id): id.uuidString
        case .ssh(let alias): "ssh-\(alias)"
        case .toolchain: "toolchain"
        }
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var isError = false
}

enum Runtime {
    static let environment = ProcessInfo.processInfo.environment
    static let isSnapshot = !(environment["APP_SNAPSHOT"] ?? "").isEmpty
    static let isSelfTest = CommandLine.arguments.contains("--selftest")
    static let isGallery = environment["APP_KIT_GALLERY"] == "1"
    static let usesRealKeychain = isSelfTest && environment["APP_SELFTEST_KEYCHAIN"] == "1"
    /// Test runs never touch the network or the real data folder.
    static var isAutomated: Bool { isSnapshot || isSelfTest || isGallery }
}

@Observable
final class AppModel {
    let store: PortfolioStore
    let audit: AuditLog
    let engine: RefreshEngine
    let launcher: TerminalLauncher
    let keychain: any SecretStore
    let credentials: CredentialResolver
    /// Terminal sessions inside the app.
    let terminals = TerminalHost()

    var portfolio = Portfolio()
    var cache = ObservationCache()
    var loadError: String?

    // Navigation
    var route: Route = .overview {
        didSet { terminals.scope = currentProduct?.id }
    }
    private var backStack: [Route] = []
    private var forwardStack: [Route] = []
    var productTab: ProductTab = .overview
    var infraTab: InfraTab = .health
    /// The environment new terminals, previews, and actions are aimed at.
    var context: EnvironmentTier = .development
    var collapsedGroups: Set<String> = []
    // MCP servers, read from agent configs and product code on this Mac.
    var mcpEntries: [MCPServerEntry] = []
    var mcpCode: [String: MCPServerCode] = [:]
    var mcpScanning = false
    var mcpVersion = 0
    /// Versions each product's primary checkout declares (plugin header, package.json, ...). Read on refresh.
    var localReleases: [UUID: LocalRelease] = [:]
    /// `.forgedeck/environments.json` as last read from each product's folders.
    var environmentFiles: [UUID: [EnvironmentProposalFile]] = [:]
    /// `.forgedeck/run.json` in each product's checkouts, read on refresh.
    var runFiles: [UUID: [RunProposalFile]] = [:]
    /// `.forgedeck/skills.json` in each product's checkouts, read on refresh.
    var skillFiles: [UUID: SkillFile] = [:]
    /// `.forgedeck/blueprint.json` of a product started with New Project.
    var blueprintFiles: [UUID: BlueprintFile] = [:]
    /// `.forgedeck/plan.json` in each product's checkouts, kept to say why a waiting plan hasn't shown up.
    var planCheckpoints: [UUID: [PlanWorkspace.Report]] = [:]
    /// Checkpoint files an agent wrote that can't be used, with the reason, so the plan row can say so.
    var planCheckpointProblems: [UUID: [PlanWorkspace.CheckpointProblem]] = [:]
    var planFiles: [UUID: [PlanFile]] = [:]
    /// A starter's generator running in a built-in terminal, per product.
    var genesisScaffolds: [UUID: TerminalSession] = [:]
    /// Watches on the files setup agents write, by product.
    @ObservationIgnored var agentFileWatches: [UUID: Task<Void, Never>] = [:]
    /// `claude plugin list --json`: every install, with its scope and project. nil until read.
    var pluginRows: [SkillSuggestions.PluginRow]?
    /// Plugins being installed right now.
    var installingSkills: Set<String> = []
    /// When a product's skills last changed (installed, or chosen for it). An agent session started before that
    /// has not loaded them: the Skills card offers to restart it.
    var skillsChangedAt: [UUID: Date] = [:]
    /// Set to move the cursor to the Issues tab's add field.
    var focusIssueField = false
    /// The Issue Notes panel: the product its notes go to (the one last played, or picked in the panel), what it
    /// added since launch, newest first, and a counter that moves the cursor to its field.
    var notesProductID: UUID?
    /// Issue Notes sends to this product on the remote Mac instead of a product here.
    var notesRemoteSlug: String?
    // Remote Mac. The pairing code lives only in memory, so it never reaches a file.
    var pairingCode: PairingCode?
    var remoteProducts: [RemoteProduct] = []
    /// How this Mac's checkout of each paired-Mac product compares with the host's, by the host's slug.
    var remoteComparisons: [String: MachineComparison] = [:]
    /// Checkout and host commit pairs already fetched for, so a commit that was never pushed is fetched for once.
    @ObservationIgnored var remoteFetchedFor: Set<String> = []
    @ObservationIgnored var remoteComparing = false
    var remoteProblem: String?
    var remoteCheckedAt: Date?
    var remoteBusy = false
    var remoteNotes: [RemoteNoteEntry] = []
    var remoteSetup = RemoteSetupStatus()
    /// The host's last full answer: its products, plans, and what this Mac may do there.
    var remoteSnapshot: RemoteMacSnapshot?
    /// Remote calls in flight, by a key for the button that started them.
    var remoteActing: Set<String> = []
    /// What a Mac pairing with this one may do, chosen next to the code.
    var pairingAccess: RemoteAccess = .run
    /// Replaceable in the self-test, which must not open SSH connections.
    @ObservationIgnored var remoteClient = RemoteMacClient()
    /// Projects other Macs are transferring here, by transfer id. Memory only, and only the ticket's hash.
    @ObservationIgnored var incomingTransfers: [UUID: IncomingTransfer] = [:]
    /// The project this Mac is transferring to the paired Mac, and the step it is on.
    var outgoingTransfer: OutgoingTransfer?
    var notesAdded: [NoteEntry] = []
    var notesFocus = 0
    var focusMemoryField = false
    /// An `mcp add` or `mcp remove` is running.
    var mcpEditing = false
    /// Memory items an agent or the command line removed since launch, newest first, for Restore. Never saved.
    var memoryRemoved: [UUID: [MemoryNote]] = [:]
    /// Items checked in the Issues tab, for its bulk actions.
    var selectedIssues: Set<UUID> = []
    /// GitHub issues checked in the Issues tab (not in the list yet), by link.
    var selectedGitHubIssues: Set<String> = []
    /// The Forge Remote terminal session, while it exists.
    var remoteSessionID: UUID?
    /// Bumped when the forgedeck skill is installed or removed, so Settings reads the folder again.
    var skillVersion = 0
    @ObservationIgnored var remoteActivity: (any NSObjectProtocol)?
    @ObservationIgnored var remoteRestarts: [Date] = []
    @ObservationIgnored var remoteStopping = false
    /// Set while a start waits for a server left from before to exit.
    var remoteWaiting = false
    @ObservationIgnored var mcpCache: [UUID: (product: Product, info: MCPProductInfo)] = [:]
    @ObservationIgnored var mcpSuggestionCache: [UUID: (product: Product, apps: Set<String>, suggestions: [MCPSuggestion])] = [:]
    @ObservationIgnored private var installedAppsRead: (version: Int, ids: Set<String>)?
    /// Snapshots and the self-test set which apps count as installed.
    @ObservationIgnored var installedAppsPreview: Set<String>?
    @ObservationIgnored var appFitsCache: (products: [Product], fits: [String: [String]])?
    /// Toolbox apps found in Applications, read again when the Toolbox checks again or an install ends.
    var installedApps: Set<String> {
        if let installedAppsPreview { return installedAppsPreview }
        if let read = installedAppsRead, read.version == toolsVersion { return read.ids }
        let ids = Set(MCPApps.catalog.filter { MCPApps.location($0) != nil }.map(\.id))
        installedAppsRead = (toolsVersion, ids)
        return ids
    }
    @ObservationIgnored var playCache: [UUID: (product: Product, sites: [LocalSite], options: [PlayOption])] = [:]
    @ObservationIgnored private var localSitesRead: (stamp: [Date?], sites: [LocalSite])?
    /// Sites made with Local, read again whenever Local changes its site list or statuses, so a site made or started
    /// in Local shows up without restarting. Play opens a plugin's site from here. Snapshots set a preview.
    @ObservationIgnored var localSitesPreview: [LocalSite]?
    var localSites: [LocalSite] {
        if let localSitesPreview { return localSitesPreview }
        guard !Runtime.isAutomated else { return [] }
        let stamp = LocalSite.stamp()
        if let read = localSitesRead, read.stamp == stamp { return read.sites }
        let sites = LocalSite.load()
        localSitesRead = (stamp, sites)
        return sites
    }
    // Updates
    var updateStatus: UpdateCheck?
    var availableUpdate: AppRelease?
    var updateBusy = false
    var updateProgress: String?
    /// Set when an update relaunches the app, so quitting does not stop to ask.
    var skipQuitConfirmation = false
    /// A recipe Play asked to approve. It runs as soon as it is saved.
    var pendingPlay: (productID: UUID, recipeID: UUID, url: String?)?
    /// The Plans tab's plan type: nil for a feature brief, else the audit to plan from.
    var planType: PlanReviewFocus?
    /// Reviews the person put off with Later in the review banner (ReviewItem ids), until the app restarts.
    var reviewLater: Set<String> = []

    /// Plans an agent finished writing that wait for the person: ready to review, newest first, with their product.
    var plansToReview: [(product: Product, plan: FeaturePlan)] {
        activeProducts.flatMap { product in
            (product.plans ?? []).filter { $0.phase == .ready && $0.waitingForSkills != true }.map { (product, $0) }
        }
        .sorted { $0.plan.createdAt > $1.plan.createdAt }
    }

    /// Opens a plan to review: its product's Work tab underneath, the plan's review sheet on top.
    func reviewPlan(_ plan: FeaturePlan, in product: Product) {
        route = .product(product.id)
        productTab = .plans
        sheet = .plan(productID: product.id, planID: plan.id)
    }
    /// Play opened the run setup review. Saving a Play command there runs it at once.
    var pendingRunSetupPlay: UUID?

    // Overlays
    var sheet: SheetKind?
    var paletteOpen = false
    var toast: ToastMessage?
    private var toastTask: Task<Void, Never>?

    // Filters
    var overviewWindow = "7d"
    var projectFilter = "All"
    var productSearch = ""
    var feedFilter: ActivityKind.Category = .all
    var feedLive = true

    // Work in progress
    var refreshing: Set<UUID> = []
    var packing: Set<UUID> = []
    /// A group agent session being prepared: the group, and what is happening now (graphing a product, merging, starting).
    var groupLaunch: (group: String, step: String)?
    /// Runs graphify for group sessions. The self-test swaps in a scripted runner.
    @ObservationIgnored var groupGraphRunner: any ProcessRunning = SystemProcessRunner()
    /// The graphify the self-test scripts; nil finds the installed one.
    @ObservationIgnored var graphifyProgram: URL?
    /// Members shown by the group agent sheet in snapshots, where demo products have no code on this Mac.
    @ObservationIgnored var groupMembersOverride: [GroupMember]?
    /// Bumped to re-check which tools are installed.
    var toolsVersion = 0
    /// Tools being installed in the background, by catalog id.
    var installingTools: Set<String> = []
    /// The person closed the agent essentials card on the Overview. It doesn't come back; the Toolbox still lists them.
    var essentialsDismissed = !Runtime.isAutomated && UserDefaults.standard.bool(forKey: "essentials.dismissed") {
        didSet { if !Runtime.isAutomated { UserDefaults.standard.set(essentialsDismissed, forKey: "essentials.dismissed") } }
    }
    /// Snapshots only: the essentials to show as missing, since this Mac may have them all.
    var essentialsMissingPreview: [String]?
    /// The agent essentials not on this Mac.
    var missingEssentials: [ToolSpec] {
        if let ids = essentialsMissingPreview { return Toolbox.essentials.filter { ids.contains($0.id) } }
        return Toolbox.missingEssentials()
    }
    /// The skill repository being downloaded, as owner/repo.
    var fetchingSkills: String?
    /// Bumped after skills are added or removed, so the Toolbox reads the folders again.
    var skillsVersion = 0
    /// Overrides the home folder where agents keep skills and MCP configs. The self-test and snapshots set it.
    var agentHome: URL?
    /// Bumped after a link changes, to re-read the file system.
    var linksVersion = 0
    // AI usage panel
    var usage: [ToolUsage] = []
    var usageUpdatedAt: Date?
    var usageLoading = false
    /// The last answer from Claude Code's own limit check, and when it was asked.
    @ObservationIgnored var claudeLimits: [UsageWindow]?
    @ObservationIgnored var claudeLimitsCheckedAt: Date?
    @ObservationIgnored var agyLimits: [UsageWindow]?
    @ObservationIgnored var agyLimitsCheckedAt: Date?
    @ObservationIgnored var codexLimits: CodexLimitCheck.Answer?
    @ObservationIgnored var codexLimitsCheckedAt: Date?
    @ObservationIgnored var grokLimits: GrokLimitCheck.Answer?
    @ObservationIgnored var grokLimitsCheckedAt: Date?
    /// Tools whose card is open in the usage panel. The others show one line.
    var usageExpanded: Set<String> = Runtime.isAutomated ? [] : Set(UserDefaults.standard.stringArray(forKey: "usage.expanded") ?? [])
    /// Agents whose installer is downloading or running in a terminal, by program.
    var installingAgents: Set<String> = []
    /// Agents shown as missing in Settings, for snapshots on a Mac that has them all.
    var missingAgentsPreview: Set<String> = []
    /// Open until the person closes it; then it stays closed.
    var usagePanelVisible = !Runtime.isAutomated && (UserDefaults.standard.object(forKey: "usage.panel") as? Bool ?? true)
    var isRefreshingAll = false
    var lastRefresh: Date?
    var isOnline = true
    var runLogs: [RunLog] = []
    var doctorSteps: [String: [DoctorStep]] = [:]
    var dockerContainers: ConnectorResult<[DockerContainer]>?
    var dockerContext: String?
    /// SiteForge's sites as `siteforge sites` lists them (no passwords), read on refresh. Empty when it is not installed.
    var siteForgeSites: [SiteForgeSite] = []
    var siteForgeInstalled = false
    /// Products whose folder SiteForge is setting up or starting.
    var siteForgeBusy: Set<UUID> = []
    var sshProbeOutput: [String: SSHProbeResult] = [:]
    var revealed: [UUID: String] = [:]
    var now = Date.now
    // Overseer: the plan tasks running in terminals here, what each is doing, and what the overseer did about it.
    var taskRuns: [UUID: TaskRun] = [:]
    /// Models each agent offers, read once from the agent when it can list them; menus fall back to its suggestions.
    var agentModelLists: [String: [AgentModelOption]] = [:]
    /// Task terminals the person paused, by session. The overseer leaves them alone until Resume.
    var pausedTasks: Set<UUID> = []
    /// Every other agent running in a terminal here (Start Agent, setup agents, Forge Remote, an agent typed into a
    /// shell), by session, with its program. The overseer reads these terminals itself.
    var agentSessions: [UUID: String] = [:]
    var agentStates: [UUID: AgentStatus] = [:]
    /// What the overseer suggests for a task whose plan does not continue on its own, by session.
    var overseerSuggestions: [UUID: Failover.Decision] = [:]
    var overseerLog: [OverseerEvent] = []
    /// Sidebar groups ForgeMaster or a request suggested, waiting for the person.
    var groupProposals: [ForgeMaster.GroupProposal] = []
    var forgeMasterBusy = false
    /// Board rows for snapshots, in place of live sessions.
    var boardSample: [AgentBoardRow]?
    @ObservationIgnored var overseerHandled: Set<String> = []
    @ObservationIgnored var tailStamps: [UUID: (hash: Int, changed: Date)] = [:]
    /// The plan files of each product with a task running, as last seen by the overseer's tick.
    @ObservationIgnored var taskFileStamps: [UUID: [String: AgentFiles.Stamp]] = [:]
    @ObservationIgnored var reviewSessions: [UUID: ReviewRun] = [:]
    /// Autonomous helper sessions answering/verifying a waiting auto-continue task.
    @ObservationIgnored var helperSessions: [UUID: HelperRun] = [:]
    /// How many autonomous helper rounds have already run for a given task run UUID.
    @ObservationIgnored var helperRounds: [UUID: Int] = [:]
    /// Critic sessions, by session, with the plan each critiques.
    @ObservationIgnored var critiqueSessions: [UUID: UUID] = [:]
    @ObservationIgnored var lastStatusData: Data?
    @ObservationIgnored var overseerUsageAt: Date?
    /// The last check command result for each task run, for the agent that fixes a failure.
    @ObservationIgnored var checkResults: [UUID: TaskCheck.Result] = [:]
    /// Set by the self-test to run ForgeMaster without a real agent.
    @ObservationIgnored var forgeMasterRunner: (any ProcessRunning)?
    /// Local Unix socket IPC server for synchronous CLI & MCP control while the app runs.
    @ObservationIgnored var ipcServer: IPCServer?
    /// When saved terminal logs were last cleaned up (see TerminalLog.prune).
    @ObservationIgnored var lastTerminalLogPrune: Date?
    @ObservationIgnored var lastMemoryCheck: Date?
    /// The highest memory level each terminal reached, so a warning is shown once and not every 10 seconds.
    @ObservationIgnored var memoryLevels: [UUID: MemoryGuard.Level] = [:]
    /// Persisted draft text per product so switching tabs never loses in-progress plans or issues.
    var planBriefDrafts: [UUID: String] = [:]
    var planImportDrafts: [UUID: String] = [:]
    var planFocusDrafts: [UUID: String] = [:]
    var issueDrafts: [UUID: String] = [:]
    // Sequential agent-driven Git repo sync
    var gitSyncQueue: [GitSyncTarget] = []
    var gitSyncCurrent: GitSyncRun?
    var gitSyncResults: [UUID: GitSyncOutcome] = [:]
    var isFetchingAllGit = false
    @ObservationIgnored var gitSyncWatchTask: Task<Void, Never>?

    var saveTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false
    private let monitor = NWPathMonitor()

    init(store: PortfolioStore = PortfolioStore()) {
        self.store = store
        audit = AuditLog(location: store.location)
        // Test runs keep secrets in memory, except the self-test's Keychain pass, which asks for the real one.
        let keychain: any SecretStore = Runtime.isAutomated && !Runtime.usesRealKeychain ? MemorySecretStore() : KeychainSecretStore()
        self.keychain = keychain
        credentials = CredentialResolver(keychain: keychain)
        engine = RefreshEngine(credentials: credentials)
        launcher = TerminalLauncher(launchDirectory: store.location.launchDirectory)
        do {
            portfolio = try store.loadPortfolio()
            cache = store.loadCache()
        } catch {
            loadError = String(describing: error)
        }
    }

    func start() {
        // The window calls this each time it appears; polling and the IPC server start once per launch.
        guard !Runtime.isAutomated, !hasStarted else { return }
        hasStarted = true
        Task.detached { MobileDevices.cached = await MobileDevices.detect() }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.isOnline = online }
        }
        monitor.start(queue: .global(qos: .utility))
        cache.prune(retentionDays: portfolio.settings.cacheRetentionDays)
        moveValuesToKeychain()
        checkForUpdatesIfDue()
        refreshMCP()
        // A skill this app wrote earlier is brought up to date, so a new version's commands (/products, /product) appear.
        if isSkillInstalled { _ = try? ForgeDeckSkill.install(in: ForgeDeckSkill.claudeSkills, cli: cliCommand) }
        if remoteSettings.enabled { startRemote(showTerminal: false) }
        watchIssueInbox()
        startOverseer()
        startIPCServer()
        // Preload installed Claude plugins once in the background so "Suggest Skills" never stalls before opening the terminal.
        Task { [weak self] in await self?.loadInstalledPlugins() }
        NotesPanelController.shared.registerHotKey(model: self)
        pollTask = Task { [weak self] in
            // Local Git state first: it is cheap and works offline.
            await self?.refreshLocal()
            await self?.refreshAll(announce: false)
            while !Task.isCancelled {
                let interval = max(60, self?.portfolio.settings.pollingIntervalSeconds ?? 300)
                try? await Task.sleep(for: .seconds(interval))
                guard let self, self.portfolio.settings.pollingEnabled else { continue }
                await self.refreshAll(announce: false)
            }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.now = .now
                self?.restoreIPCServer()
            }
        }
    }

    // MARK: Persistence

    func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        guard loadError == nil else { return }
        do {
            try store.save(portfolio)
            try store.save(cache)
            if isRemoteRunning { try? syncRemoteWorkspace() }
        } catch {
            show("Could not save: \(error.localizedDescription)", isError: true)
        }
    }

    // MARK: Lookups

    var products: [Product] { portfolio.products }
    var activeProducts: [Product] { portfolio.products.filter { !$0.isArchived } }
    func product(_ id: UUID?) -> Product? { portfolio.product(id: id) }
    var currentProduct: Product? { if case .product(let id) = route { product(id) } else { nil } }
    var hasDemo: Bool { portfolio.products.contains(where: \.isDemo) }
    var organizationName: String { portfolio.organizations.first?.name ?? "My Portfolio" }

    func badge(_ product: Product) -> StatusBadge { ProductStatus.badge(product, cache: cache, now: now) }

    var attentionIncidents: [Incident] {
        cache.incidents.filter { $0.needsAttention(now: now) }.sorted { $0.openedAt > $1.openedAt }
    }

    func update(_ id: UUID, _ change: (inout Product) -> Void) {
        guard let index = portfolio.products.firstIndex(where: { $0.id == id }) else { return }
        change(&portfolio.products[index])
        save()
    }

    // MARK: Navigation

    func go(_ destination: Route) {
        guard destination != route else { return }
        backStack.append(route)
        forwardStack = []
        route = destination
        paletteOpen = false
    }

    /// Opens a product on `tab`, or with none given, on Work while a plan runs (that's what you came to check) and on
    /// Overview otherwise.
    func open(_ product: Product, tab: ProductTab? = nil) {
        productTab = tab ?? (activePlan(self.product(product.id) ?? product) != nil ? .plans : .overview)
        go(.product(product.id))
        update(product.id) { $0.lastOpenedAt = .now }
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(route)
        route = previous
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(route)
        route = next
    }

    // MARK: Feedback

    func show(_ text: String, isError: Bool = false) {
        toastTask?.cancel()
        toast = ToastMessage(text: text, isError: isError)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 4.5 : 2.6))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func copy(_ text: String, message: String = "Copied") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        show(message)
    }

    func record(_ action: String, product: Product? = nil, environment: String? = nil, detail: String = "", outcome: String = "ok") {
        guard !Runtime.isAutomated else { return }
        audit.record(AuditEvent(actor: "app", action: action, product: product?.slug, environment: environment, detail: detail, outcome: outcome))
    }

    // MARK: Refresh

    func apply(_ updates: [CacheUpdate]) {
        guard !updates.isEmpty else { return }
        cache.apply(updates, portfolio: portfolio, now: .now)
        now = .now
        save()
    }

    func refreshLocal() async {
        for product in activeProducts where !product.isDemo {
            apply(await engine.refreshGit(product))
        }
    }

    /// Refreshes one product: Git first, then the network sources, then the commit counts between stages.
    func refresh(_ product: Product, announce: Bool = true) async {
        // Callers may hold a copy from before an edit; check what is saved now, including new checks.
        let product = self.product(product.id) ?? product
        guard !product.isDemo else {
            if announce { show("\(product.name) is a demo product. Its data comes from a fixture.") }
            return
        }
        guard !refreshing.contains(product.id) else { return }
        refreshing.insert(product.id)
        defer { refreshing.remove(product.id) }
        apply(await engine.refreshGit(product))
        if let path = product.primaryCheckout?.path {
            let found = await Task.detached { LocalRelease.detect(in: path) }.value
            if localReleases[product.id] != found { localReleases[product.id] = found }
        }
        await reloadAgentFiles(product)
        if isOnline {
            async let remote = engine.refreshRemote(product, portfolio: portfolio)
            async let probes = engine.refreshProbes(product, portfolio: portfolio)
            async let metrics = engine.refreshMetrics(product, portfolio: portfolio)
            async let releases = engine.refreshReleases(product)
            apply(await remote + probes + metrics + releases)
        }
        if let current = self.product(product.id) {
            apply(await engine.refreshComparisons(current, cache: cache))
        }
        if announce { show(isOnline ? "Refreshed \(product.name)" : "Offline: refreshed local state for \(product.name)") }
    }

    /// Reads the files a setup agent writes (environments, run, skills) and nothing else: no Git, no network.
    func reloadAgentFiles(_ product: Product) async {
        let product = self.product(product.id) ?? product
        guard !product.isDemo else { return }
        let (proposals, runs, skillFile, blueprint, issueReports, plans, memory) = await Task.detached {
            (EnvironmentProposals.read(product), RunSetup.read(product), SkillSuggestions.read(product),
             product.genesis == nil ? nil : BlueprintCheck.read(product), IssueReports.read(product), FeaturePlans.read(product),
             ProductMemory.read(product))
        }.value
        applyMemoryFiles(memory, to: product.id)
        if planFiles[product.id] != plans { planFiles[product.id] = plans }
        applyPlanFiles(plans, to: product.id)
        let latest = self.product(product.id) ?? product
        let (checkpoints, checkpointProblems) = await Task.detached { PlanWorkspace.inspect(latest) }.value
        if planCheckpointProblems[product.id] != checkpointProblems { planCheckpointProblems[product.id] = checkpointProblems }
        do { try PlanWorkspace.archive(checkpoints, product: latest) }
        catch { show("Could not preserve checkpoint history: \(error.localizedDescription)", isError: true) }
        planCheckpoints[product.id] = checkpoints
        // Tasks the agent added or changed go in before progress is applied, so the next task dispatched is the right one.
        applyAgentPlanChanges(checkpoints, to: product.id)
        // Checks, reviews, next tasks and resumed tasks started from here open their terminals quietly.
        terminals.quietly {
            applyPlanProgress(PlanWorkspace.completionReports(gatedReports(checkpoints, productID: product.id)), to: product.id)
            resumePausedTasks(checkpoints, in: product.id)
        }
        applyIssueReports(issueReports, to: product.id)
        if blueprintFiles[product.id] != blueprint { blueprintFiles[product.id] = blueprint }
        if environmentFiles[product.id] != proposals { environmentFiles[product.id] = proposals }
        if runFiles[product.id] != runs { runFiles[product.id] = runs }
        if skillFiles[product.id] != skillFile { skillFiles[product.id] = skillFile }
    }

    /// Fast-path reload for `.forgedeck/skills.json` only so suggestions appear in the UI immediately.
    func reloadSkillFiles(_ product: Product) async {
        let product = self.product(product.id) ?? product
        guard !product.isDemo else { return }
        let skillFile = await Task.detached { SkillSuggestions.read(product) }.value
        if skillFiles[product.id] != skillFile { skillFiles[product.id] = skillFile }
    }

    /// While a setup agent runs, picks up what it writes within ~300ms for top-level `.forgedeck/*.json` files
    /// (skills, run, environments, plan, blueprint) and ~1.2s for deeper plan checkpoints.
    func watchAgentFiles(_ product: Product, while isActive: @escaping @MainActor () -> Bool) {
        guard !product.isDemo else { return }
        agentFileWatches[product.id]?.cancel()
        agentFileWatches[product.id] = Task { [weak self] in
            var fullStamps = await Task.detached { AgentFiles.stamps(product) }.value
            var fastStamps = await Task.detached { AgentFiles.fastStamps(product) }.value
            var lastChange = Date.now
            var tick = 0
            while !Task.isCancelled, isActive(), Date.now.timeIntervalSince(lastChange) < 45 * 60 {
                try? await Task.sleep(for: .milliseconds(300))
                tick += 1
                if tick % 4 == 0 {
                    let current = await Task.detached { AgentFiles.stamps(product) }.value
                    let changed = AgentFiles.changed(from: fullStamps, to: current)
                    guard !changed.isEmpty, let self else { continue }
                    fullStamps = current
                    fastStamps = await Task.detached { AgentFiles.fastStamps(product) }.value
                    lastChange = .now
                    await self.agentFilesChanged(product, changed)
                } else {
                    let currentFast = await Task.detached { AgentFiles.fastStamps(product) }.value
                    let changed = AgentFiles.changed(from: fastStamps, to: currentFast)
                    guard !changed.isEmpty, let self else { continue }
                    fastStamps = currentFast
                    for (k, v) in currentFast { fullStamps[k] = v }
                    lastChange = .now
                    await self.agentFilesChanged(product, changed)
                }
            }
            guard !Task.isCancelled, let self else { return }
            let finalStamps = await Task.detached { AgentFiles.stamps(product) }.value
            let finalChanged = AgentFiles.changed(from: fullStamps, to: finalStamps)
            if !finalChanged.isEmpty {
                await self.agentFilesChanged(product, finalChanged)
            } else {
                await self.reloadAgentFiles(product)
            }
            self.agentFileWatches[product.id] = nil
        }
    }

    private func agentFilesChanged(_ product: Product, _ changed: Set<String>) async {
        let before = skillsToReview(product).count
        let hadBlueprint = blueprintFiles[product.id]?.isApprovable == true
        // Fast-path skills first so the Skills card updates immediately without waiting for PlanWorkspace.inspect.
        if changed.contains(SkillSuggestions.relativePath) {
            await reloadSkillFiles(product)
        }
        if changed != [SkillSuggestions.relativePath] {
            await reloadAgentFiles(product)
        }
        if changed.contains(BlueprintCheck.relativePath), !hadBlueprint, let current = self.product(product.id), current.genesis?.approvedStack == nil,
           let blueprint = blueprintFiles[product.id]?.blueprint, blueprintFiles[product.id]?.isApprovable == true {
            show("The blueprint for \(product.name) is ready: \(blueprint.stack.name). Review it on the Overview.")
        }
        if changed.contains(RunSetup.relativePath), sheet == nil, runProposals(product).contains(where: { $0.isAddable && $0.play != nil }) {
            show("Run setup for \(product.name) is ready. Press Play to review it; it runs as soon as you save.")
        }
        guard changed.contains(SkillSuggestions.relativePath) else { return }
        let after = skillsToReview(product).count
        if after > before {
            show("\(after) skill suggestion\(after == 1 ? "" : "s") for \(product.name), in Development › Skills")
        }
    }

    func refreshAll(announce: Bool = true) async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        defer { isRefreshingAll = false }
        let targets = activeProducts.filter { !$0.isDemo }
        await withTaskGroup(of: Void.self) { group in
            for product in targets { group.addTask { await self.refresh(product, announce: false) } }
        }
        await refreshSiteForge()
        lastRefresh = .now
        now = .now
        // Code scans are slower than config reads: only when someone asks, not on every poll.
        if announce { refreshMCP() }
        if announce {
            show(targets.isEmpty ? "Nothing to refresh yet" : isOnline ? "Refreshed \(targets.count) product\(targets.count == 1 ? "" : "s")" : "Offline: refreshed local state only")
        }
    }

    /// Cmd-R: refresh what the current page shows.
    func refreshCurrentPage() {
        Task {
            if let product = currentProduct { refreshMCP(only: product); await refresh(product); await refreshSiteForge() } else { await refreshAll() }
            if route == .infrastructure { await refreshDocker() }
        }
    }

    func fetch(_ checkout: LocalCheckout, in product: Product) {
        Task {
            show("Fetching \(checkout.name)…")
            let result = await engine.git.fetch(path: checkout.path)
            if result?.ok == true {
                await refresh(product, announce: false)
                show("Fetched \(checkout.name)")
            } else {
                show("Fetch failed: \(Redactor().redact(result?.stderr.split(separator: "\n").first.map(String.init) ?? "git could not run"))", isError: true)
            }
        }
    }

    func refreshDocker() async {
        let inspector = DockerInspector()
        dockerContext = await inspector.context()
        dockerContainers = await inspector.containers()
    }

    // MARK: Demo data

    func addDemo(count: Int = 3) {
        let added = DemoFixtures.install(count: count, into: &portfolio, cache: &cache)
        now = .now
        save()
        show(added == 0 ? "The demo products are already here" : "Added \(added) demo product\(added == 1 ? "" : "s")")
    }

    func removeDemo() {
        DemoFixtures.remove(from: &portfolio, cache: &cache)
        if case .product(let id) = route, product(id) == nil { route = .overview }
        save()
        show("Removed the demo products")
    }
}
