import Foundation

// How agents test in a browser on this Mac. An agent's simulation once started three headless Chromes for three seeds
// in parallel, each grew to 15 GB, and the Mac swapped to a halt. Every agent session ForgeDeck starts gets these rules
// in its prompt: the browser already installed, one at a time and reused, closed when done, with a memory cap and a
// timeout. MemoryGuard stops a runaway process when an agent ignores them.

public enum BrowserTesting {
    public struct Browser: Equatable, Sendable {
        public var name: String
        /// The executable inside the app bundle.
        public var executable: String
        public var isChrome: Bool
    }

    /// Per-browser memory cap for the JavaScript heap, in MB.
    public static let heapLimitMB = 2_048

    /// Google Chrome first (Playwright and Puppeteer drive it fully), then Firefox. nil when neither is installed.
    public static func installed(applications: [String] = ["/Applications", NSHomeDirectory() + "/Applications"],
                                 fileManager: FileManager = .default) -> Browser? {
        let candidates = [
            Browser(name: "Google Chrome", executable: "Google Chrome.app/Contents/MacOS/Google Chrome", isChrome: true),
            Browser(name: "Firefox", executable: "Firefox.app/Contents/MacOS/firefox", isChrome: false),
        ]
        for candidate in candidates {
            for folder in applications {
                let path = folder + "/" + candidate.executable
                if fileManager.isExecutableFile(atPath: path) {
                    var found = candidate
                    found.executable = path
                    return found
                }
            }
        }
        return nil
    }

    /// The rule for the agent's prompt. Short: it rides in every session's system prompt.
    public static func rule(browser: Browser?) -> String {
        let which: String
        if let browser, browser.isChrome {
            which = "Use the installed Google Chrome (Playwright `channel: 'chrome'`, Puppeteer `executablePath: '\(browser.executable)'`) rather than downloading other browser builds"
        } else if let browser {
            which = "Use the installed Firefox (\(browser.executable)) rather than downloading other browser builds"
        } else {
            which = "Use one browser build, installed once"
        }
        return "Browser tests on this Mac: \(which). Run headless, one browser at a time: reuse it with new pages or contexts "
            + "instead of starting a browser per test, seed, or worker, and run seeds or variants one after another, not in parallel. "
            + "Close every page and the browser in a finally block, give every run a timeout, and launch Chrome with "
            + "`--js-flags=--max-old-space-size=\(heapLimitMB)`. For long simulations, test the logic without a browser and use the browser only to check the page. "
            + "\(Brand.name) stops any process under this terminal that holds more than half of the Mac's memory."
    }
}
