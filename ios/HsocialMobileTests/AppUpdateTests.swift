import XCTest
@testable import hsocial

final class AppUpdateTests: XCTestCase {
    func testVersionComparatorHandlesSemverAndBuildNumbers() {
        XCTAssertEqual(AppVersionComparator.compare("0.2.0", "0.2.0"), 0)
        XCTAssertEqual(AppVersionComparator.compare("v0.2.0", "0.2.0"), 0)
        XCTAssertEqual(AppVersionComparator.compare("0.10.0", "0.2.9"), 1)
        XCTAssertEqual(AppVersionComparator.compare("0.2.0", "0.2.1"), -1)
        XCTAssertEqual(AppVersionComparator.compare("1.0.0-beta.1", "1.0.0"), 0)

        let sameVersionNewerBuild = AppUpdateInfo(version: "0.2.0", build: 17)
        XCTAssertTrue(sameVersionNewerBuild.isNewerThan(version: "0.2.0", build: 16))
        XCTAssertFalse(sameVersionNewerBuild.isNewerThan(version: "0.2.0", build: 17))
        XCTAssertFalse(sameVersionNewerBuild.isNewerThan(version: "0.2.0", build: 18))

        let newerSemverLowerBuild = AppUpdateInfo(version: "0.3.0", build: 1)
        XCTAssertTrue(newerSemverLowerBuild.isNewerThan(version: "0.2.0", build: 99))

        let olderSemverHigherBuild = AppUpdateInfo(version: "0.1.9", build: 99)
        XCTAssertFalse(olderSemverHigherBuild.isNewerThan(version: "0.2.0", build: 1))
    }

    func testMandatoryUpdateAndTrustedURLValidation() {
        let optionalUpdate = AppUpdateInfo(version: "0.2.0", build: 17, minBuild: 15, forceUpdate: false)
        XCTAssertFalse(optionalUpdate.isMandatory(forBuild: 16))
        XCTAssertTrue(optionalUpdate.isMandatory(forBuild: 14))

        let forcedUpdate = AppUpdateInfo(version: "0.2.0", build: 17, forceUpdate: true)
        XCTAssertTrue(forcedUpdate.isMandatory(forBuild: 16))

        XCTAssertEqual(
            AppUpdateInfo.trustedURL("https://testflight.apple.com/join/FnP6fz5z")?.absoluteString,
            "https://testflight.apple.com/join/FnP6fz5z"
        )
        XCTAssertEqual(
            AppUpdateInfo.trustedURL("itms-beta://beta.itunes.apple.com/v1/app/6849531583")?.absoluteString,
            "itms-beta://beta.itunes.apple.com/v1/app/6849531583"
        )
        XCTAssertEqual(
            AppUpdateInfo.trustedURL("https://apps.apple.com/app/id6849531583")?.absoluteString,
            "https://apps.apple.com/app/id6849531583"
        )
        XCTAssertNil(AppUpdateInfo.trustedURL("http://testflight.apple.com/join/FnP6fz5z"))
        XCTAssertNil(AppUpdateInfo.trustedURL("https://evil.example.com/phish"))
        XCTAssertNil(AppUpdateInfo.trustedURL("javascript:alert(1)"))

        let untrusted = AppUpdateInfo(version: "0.2.0", build: 17, downloadUrl: "https://evil.example.com/x")
        XCTAssertEqual(untrusted.resolvedDownloadURL, AppUpdateInfo.defaultTestFlightWebURL)
    }

    func testSummaryLineCleansMarkdownBullets() {
        let info = AppUpdateInfo(version: "0.2.0", build: 17, notes: "\n- 修复投屏点击无响应\n- 新增版本检查提示")
        XCTAssertEqual(info.summaryLine, "修复投屏点击无响应")
        let empty = AppUpdateInfo(version: "0.2.0", build: 17, notes: "   \n ")
        XCTAssertFalse(empty.summaryLine.isEmpty)
    }

    func testDecodeRemoteFeedPayload() throws {
        let raw = """
        {
          "version": "0.2.0",
          "build": 17,
          "minBuild": 15,
          "forceUpdate": false,
          "notes": "- 修复投屏无响应\\n- 新增版本更新提示",
          "downloadUrl": "https://testflight.apple.com/join/FnP6fz5z",
          "testflightUrl": "itms-beta://beta.itunes.apple.com/v1/app/6849531583",
          "channel": "testflight",
          "publishedAt": "2026-12-25T12:30:00Z"
        }
        """
        let decoded = try JSONDecoder().decode(AppUpdateInfo.self, from: Data(raw.utf8))
        XCTAssertEqual(decoded.version, "0.2.0")
        XCTAssertEqual(decoded.build, 17)
        XCTAssertEqual(decoded.displayVersion, "v0.2.0 (17)")
        XCTAssertEqual(decoded.actionTitle, "前往 TestFlight 更新")
        XCTAssertFalse(decoded.isAppStore)
    }

    func testAppStoreChannelBlocksNonAppStoreDownloadURLs() {
        let storeUpdate = AppUpdateInfo(
            version: "1.1.0",
            build: 25,
            downloadUrl: "https://testflight.apple.com/join/FnP6fz5z",
            channel: "appstore"
        )
        XCTAssertTrue(storeUpdate.isAppStore)
        XCTAssertEqual(storeUpdate.actionTitle, "前往 App Store 更新")
        XCTAssertEqual(storeUpdate.resolvedDownloadURL, AppUpdateInfo.defaultAppStoreURL)
        XCTAssertNil(storeUpdate.resolvedTestFlightAppURL)

        let validStore = AppUpdateInfo(
            version: "1.1.0",
            build: 25,
            downloadUrl: "https://apps.apple.com/app/id6849531583",
            channel: "appstore"
        )
        XCTAssertEqual(validStore.resolvedDownloadURL.absoluteString, "https://apps.apple.com/app/id6849531583")
    }

    func testIssueReportURLAndSanitizedDiagnostics() {
        let diag = AppExternalLinks.diagnosticSummary(
            appVersion: "0.2.0 (17)",
            osVersion: "iOS 18.2",
            deviceModel: "iPhone",
            onlineHosts: 1,
            totalHosts: 2,
            transportSummary: "局域网直连"
        )
        XCTAssertTrue(diag.contains("iOS"))
        XCTAssertTrue(diag.contains("0.2.0 (17)"))
        XCTAssertTrue(diag.contains("1/2 台在线"))

        let url = AppExternalLinks.issueReportURL(
            category: .bug,
            title: "测试反馈",
            description: "操作后异常",
            diagnostics: diag
        )
        XCTAssertTrue(url.absoluteString.hasPrefix("https://github.com/honestTai/hsocial/issues/new?"))
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["labels"], "bug,ios")
        XCTAssertTrue(items["title"]?.hasPrefix("[iOS Bug] 测试反馈") == true)
        XCTAssertTrue(items["body"]?.contains("操作后异常") == true)
        XCTAssertTrue(items["body"]?.contains("iOS 18.2") == true)

        let featURL = AppExternalLinks.issueReportURL(
            category: .feature,
            title: "",
            description: "",
            diagnostics: diag
        )
        let featItems = Dictionary(uniqueKeysWithValues: (URLComponents(url: featURL, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(featItems["labels"], "enhancement,ios")
    }
}
