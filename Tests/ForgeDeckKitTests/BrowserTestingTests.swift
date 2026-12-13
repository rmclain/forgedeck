import Foundation
import Testing
@testable import ForgeDeckKit

struct BrowserTestingTests {
    @Test func chromeIsPreferredOverFirefox() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "browsers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ relative: String) throws {
            let url = root.appending(path: relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        }
        #expect(BrowserTesting.installed(applications: [root.path]) == nil)
        try app("Firefox.app/Contents/MacOS/firefox")
        #expect(BrowserTesting.installed(applications: [root.path])?.name == "Firefox")
        try app("Google Chrome.app/Contents/MacOS/Google Chrome")
        #expect(BrowserTesting.installed(applications: [root.path])?.isChrome == true)
    }

    @Test func theRuleAsksForOneReusedHeadlessBrowser() {
        let chrome = BrowserTesting.Browser(name: "Google Chrome", executable: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", isChrome: true)
        let rule = BrowserTesting.rule(browser: chrome)
        #expect(rule.contains("channel: 'chrome'") && rule.contains("one browser at a time") && rule.contains("not in parallel"))
        #expect(rule.contains("max-old-space-size=\(BrowserTesting.heapLimitMB)") && rule.contains("finally"))
        #expect(rule.count < 900)
        #expect(BrowserTesting.rule(browser: nil).contains("one browser at a time"))
    }
}
