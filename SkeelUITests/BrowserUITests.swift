import AWSS3
import Foundation
import XCTest
@testable import SkeelCore

@MainActor
final class BrowserUITests: XCTestCase {
    private func makeBucket() async throws -> (String, S3Service) {
        let bucket = "skeel-ui-studio-" + UUID().uuidString.lowercased().prefix(8)
        let profile = Connection(name: "Fixture", provider: .custom, endpoint: "http://127.0.0.1:19247", accessKeyID: "skeel-local")
        let service = try S3Service(profile: profile, secret: "skeel-local-fixture", endpoint: profile.endpoint)
        let client = await service.client
        _ = try await client.createBucket(input: .init(bucket: bucket))
        addTeardownBlock { @Sendable in
            let keys = try await service.list(bucket, prefix: "", recursive: true).map(\.key)
            try await service.delete(bucket, keys: keys)
            _ = try await client.deleteBucket(input: .init(bucket: bucket))
        }
        return (bucket, service)
    }

    func testBucketListAndCreation() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKEEL_MINIO_TEST"] == "1", "Requires loopback S3.")
        continueAfterFailure = false
        let (bucket, service) = try await makeBucket()
        let created = bucket + "-new"
        let client = await service.client
        addTeardownBlock {
            if try await service.buckets().contains(created) {
                _ = try await client.deleteBucket(input: .init(bucket: created))
            }
        }
        let app = XCUIApplication()
        app.launchEnvironment["SKEEL_UI_BUCKET"] = bucket
        app.launchEnvironment["SKEEL_UI_BUCKET_SCENE"] = "1"
        app.launch()
        defer { app.terminate() }
        let table = app.outlines["bucketList"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(table.descendants(matching: .any)["Bucket Name"].firstMatch.exists)
        XCTAssertTrue(table.descendants(matching: .any)["Last Modified"].firstMatch.exists)
        app.buttons["New Bucket…"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        app.typeText(created)
        XCTAssertEqual(sheet.textFields.firstMatch.value as? String, created)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), sheet.debugDescription)
        let row = table.staticTexts[created].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let records = try await service.bucketListing()
        XCTAssertNotNil(records.first(where: { $0.name == created })?.timestamp)
        row.doubleClick()
        XCTAssertTrue(app.staticTexts["Empty folder"].firstMatch.waitForExistence(timeout: 10))
    }

    func testSortMenuAndFontSettings() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKEEL_MINIO_TEST"] == "1", "Requires loopback S3.")
        continueAfterFailure = false
        let (bucket, service) = try await makeBucket()
        let client = await service.client
        for (name, bytes) in [("Alpha", 3), ("Beta", 1)] {
            _ = try await client.putObject(input: .init(body: .data(Data(repeating: 0, count: bytes)), bucket: bucket, key: name))
        }
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let app = XCUIApplication()
        app.launchEnvironment["SKEEL_UI_BUCKET"] = bucket
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer { app.terminate() }
        let alpha = app.outlineRows.staticTexts["Alpha"].firstMatch
        XCTAssertTrue(alpha.waitForExistence(timeout: 10))
        app.menuBars.menuBarItems["View"].click()
        app.menuItems["Sort By"].firstMatch.hover()
        for name in ["Name", "Type", "Storage Class", "Size", "Modified"] {
            XCTAssertTrue(app.menuItems[name].firstMatch.waitForExistence(timeout: 3))
        }
        app.menuItems["Size"].firstMatch.click()
        let beta = app.outlineRows.staticTexts["Beta"].firstMatch
        XCTAssertLessThan(beta.frame.minY, alpha.frame.minY)

        app.typeKey(",", modifierFlags: .command)
        let mainFont = app.popUpButtons["mainWindowFontFamily"]
        let sidebarFont = app.popUpButtons["sidebarFontFamily"]
        XCTAssertTrue(mainFont.waitForExistence(timeout: 5))
        let originalSidebar = sidebarFont.value as? String
        mainFont.click()
        app.menuItems["Menlo"].firstMatch.click()
        XCTAssertEqual(mainFont.value as? String, "Menlo")
        XCTAssertEqual(sidebarFont.value as? String, originalSidebar)
        XCTAssertTrue(app.steppers["mainWindowFontSize"].exists)
        XCTAssertTrue(app.steppers["sidebarFontSize"].exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(alpha.waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(mainFont.waitForExistence(timeout: 5))
        XCTAssertEqual(mainFont.value as? String, "Menlo")
        XCTAssertEqual(sidebarFont.value as? String, originalSidebar)
    }

    func testBrowseAndChooseCopyDestination() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKEEL_MINIO_TEST"] == "1", "Requires the disposable loopback MinIO fixture.")
        continueAfterFailure = false
        let (bucket, service) = try await makeBucket()
        let client = await service.client
        let app = XCUIApplication()
        for key in ["Audio/","Photography/"] { try await service.createFolder(bucket, key: key) }
        for key in ["Field notes.txt","Photography/Index.txt","Photography/Session/Frame.txt","Photography/Session/Notes.txt"] {
            _ = try await client.putObject(input: .init(body: .data(Data("Studio archive".utf8)), bucket: bucket, contentType: "text/plain", key: key))
        }
        _ = try await client.putObject(input: .init(body: .data(Data(#"{"collection":"Field recordings"}"#.utf8)), bucket: bucket,
                                                     contentType: "application/json", key: "Collection.json", metadata: ["collection": "studio"],
                                                     storageClass: .reducedRedundancy, tagging: "project=Skeel"))
        app.launchEnvironment["SKEEL_UI_BUCKET"] = bucket
        app.launch()
        let notes = app.outlineRows.staticTexts["Field notes.txt"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 15))
        guard notes.exists else { return }
        capture(app, name: "skeel-browser")
        app.buttons["Expand or collapse Photography"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["Index.txt"].firstMatch.waitForExistence(timeout: 5))
        notes.rightClick()
        XCTAssertTrue(app.menuItems["Copy URL"].firstMatch.isEnabled)
        app.menuItems["Copy To…"].firstMatch.click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        let root = sheet.staticTexts[bucket].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        guard root.exists else { return }
        root.click()
        sheet.buttons["Expand or collapse " + bucket].firstMatch.click()
        XCTAssertTrue(sheet.staticTexts["Photography"].firstMatch.waitForExistence(timeout: 5))
        capture(app, name: "skeel-copy")
        sheet.buttons["Cancel"].click()

        // MinIO can copy a legacy Reduced Redundancy object back to Standard.
        let collection = app.outlineRows.containing(.staticText, identifier: "Collection.json").firstMatch
        collection.staticTexts["Collection.json"].click()
        app.buttons["Change Storage Class…"].click()
        let picker = sheet.popUpButtons.firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertFalse(sheet.buttons["Change"].isEnabled)
        XCTAssertEqual(sheet.checkBoxes["Preserve metadata"].value as? Int, 1)
        XCTAssertEqual(sheet.checkBoxes["Preserve tags"].value as? Int, 1)
        picker.click()
        app.menuItems["Standard"].click()
        sheet.checkBoxes["Preserve tags"].click()
        sheet.buttons["Change"].click()
        XCTAssertTrue(collection.staticTexts["STANDARD"].waitForExistence(timeout: 10))
        let justNow = collection.staticTexts["Just now"]
        XCTAssertTrue(justNow.exists)
        let changed = try await service.head(bucket, "Collection.json")
        XCTAssertEqual(changed.metadata["collection"], "studio")
        XCTAssertEqual(changed.contentType, "application/json")
        let tags = try await client.getObjectTagging(input: .init(bucket: bucket, key: "Collection.json"))
        XCTAssertEqual(tags.tagSet?.count, 0)

        collection.staticTexts["Collection.json"].rightClick()
        app.menuItems["Change Storage Class…"].click()
        picker.click()
        XCTAssertFalse(app.menuItems["Standard"].exists)
        for name in ["Intelligent-Tiering", "Standard-IA", "One Zone-IA", "Glacier Instant Retrieval", "Glacier Flexible Retrieval", "Glacier Deep Archive"] {
            XCTAssertTrue(app.menuItems[name].exists, name)
        }
        app.typeKey(.escape, modifierFlags: [])
        sheet.buttons["Cancel"].click()
        notes.click()
        app.typeKey("i", modifierFlags: [.command])
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["Get Info"].waitForExistence(timeout: 5))
        app.sheets.firstMatch.buttons["Done"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5), app.sheets.debugDescription)
        notes.doubleClick()
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["Studio archive"].waitForExistence(timeout: 5))
        app.sheets.firstMatch.buttons["dismissPreview"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5), app.sheets.debugDescription)
        notes.click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["Field notes.txt"].waitForExistence(timeout: 5))
        app.sheets.firstMatch.buttons["Cancel"].click()
        XCTAssertTrue(notes.exists)
        notes.rightClick()
        app.menuItems["Edit Headers…"].firstMatch.click()
        let cacheControl = app.sheets.firstMatch.textFields["cacheControl"]
        XCTAssertTrue(cacheControl.waitForExistence(timeout: 5))
        cacheControl.click()
        cacheControl.typeText("no-cache")
        app.sheets.firstMatch.buttons["Save"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
        let metadata = try await service.head(bucket, "Field notes.txt")
        XCTAssertEqual(metadata.cacheControl, "no-cache")

        // A refresh after deleting an inline child must preserve its open ancestors.
        let index = app.outlineRows.staticTexts["Index.txt"].firstMatch
        XCTAssertTrue(index.waitForExistence(timeout: 5))
        index.click()
        for title in ["Preview", "Get Info", "Edit Headers…", "Open in Browser", "Copy URL", "Rename", "Download…", "Copy To…", "Move To…", "Delete…"] {
            XCTAssertTrue(app.buttons[title].firstMatch.isEnabled, title)
        }
        XCTAssertFalse(app.buttons["Restore…"].exists)
        let editor = app.outlineRows.textFields["inlineRename"].firstMatch
        app.buttons["Rename"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Index.txt")
        XCTAssertFalse(sheet.exists)
        app.typeText("Discard.txt")
        XCTAssertEqual(editor.value as? String, "Discard.txt")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(index.waitForExistence(timeout: 5))
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))

        index.rightClick()
        app.menuItems["Rename"].firstMatch.click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        app.typeText("Catalog.txt")
        XCTAssertEqual(editor.value as? String, "Catalog.txt")
        app.typeKey(.return, modifierFlags: [])
        let catalog = app.outlineRows.staticTexts["Catalog.txt"].firstMatch
        XCTAssertTrue(catalog.waitForExistence(timeout: 10))
        XCTAssertFalse(index.exists)
        let renamedFiles = try await service.list(bucket, prefix: "Photography/", recursive: true).map(\.key)
        XCTAssertTrue(renamedFiles.contains("Photography/Catalog.txt"))
        XCTAssertFalse(renamedFiles.contains("Photography/Index.txt"))
        XCTAssertFalse(renamedFiles.contains("Photography/Discard.txt"))
        catalog.click()
        app.buttons["Delete…"].firstMatch.click()
        XCTAssertTrue(sheet.staticTexts["Photography/Catalog.txt"].waitForExistence(timeout: 5))
        sheet.buttons["Delete"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        let session = app.outlineRows.staticTexts["Session"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        XCTAssertTrue(catalog.waitForNonExistence(timeout: 5))
        XCTAssertTrue(notes.exists)

        XCTAssertTrue(justNow.waitForNonExistence(timeout: 65))
        let modified = try XCTUnwrap(changed.modified)
        XCTAssertTrue(collection.staticTexts[modified.formatted(.relative(presentation: .numeric))].exists)

        // Enter an actual nested prefix, delete a file, then delete its last sibling.
        app.outlineRows.staticTexts["Photography"].firstMatch.click()
        XCTAssertTrue(app.buttons["Folder Size"].isEnabled)
        XCTAssertTrue(app.buttons["Restore…"].isEnabled)
        app.buttons["Open Folder"].click()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        session.click()
        app.buttons["Rename"].click()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Session")
        app.typeText("Takes")
        app.typeKey(.return, modifierFlags: [])
        let takes = app.outlineRows.staticTexts["Takes"].firstMatch
        XCTAssertTrue(takes.waitForExistence(timeout: 10))
        XCTAssertFalse(session.exists)
        takes.click()
        app.buttons["Open Folder"].click()
        let nested = app.outlineRows.staticTexts["Frame.txt"].firstMatch
        let sibling = app.outlineRows.staticTexts["Notes.txt"].firstMatch
        XCTAssertTrue(nested.waitForExistence(timeout: 5))
        nested.click()
        app.buttons["Delete…"].firstMatch.click()
        XCTAssertTrue(sheet.staticTexts["Photography/Takes/Frame.txt"].waitForExistence(timeout: 5))
        sheet.buttons["Delete"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(nested.waitForNonExistence(timeout: 10))
        XCTAssertTrue(sibling.waitForExistence(timeout: 5))
        XCTAssertFalse(notes.exists)

        sibling.click()
        app.buttons["Delete…"].firstMatch.click()
        XCTAssertTrue(sheet.staticTexts["Photography/Takes/Notes.txt"].waitForExistence(timeout: 5))
        sheet.buttons["Delete"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Empty folder"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[bucket + "/Photography/Takes/"].firstMatch.exists)
        let remaining = try await service.list(bucket, prefix: "Photography/Takes/", recursive: true)
        XCTAssertTrue(remaining.isEmpty)
        app.buttons["Back"].firstMatch.click()
        XCTAssertTrue(app.staticTexts[bucket + "/Photography/"].firstMatch.waitForExistence(timeout: 5))
        app.terminate()
    }

    func testCreatePresignedURL() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKEEL_MINIO_TEST"] == "1", "Requires loopback S3.")
        continueAfterFailure = false
        let (bucket, service) = try await makeBucket()
        let key = "Field notes #1.txt"
        let payload = Data("Shared object".utf8)
        let client = await service.client
        _ = try await client.putObject(input: .init(body: .data(payload), bucket: bucket, key: key))
        let app = XCUIApplication()
        app.launchEnvironment["SKEEL_UI_BUCKET"] = bucket
        app.launch()
        defer { app.terminate() }
        let row = app.outlineRows.staticTexts[key].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        for days in [3, 1, 5, 7] {
            app.buttons["Create Sharing Link…"].click()
            let sheet = app.sheets.firstMatch
            let picker = sheet.popUpButtons["presignedURLLifetime"]
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            XCTAssertEqual(picker.value as? String, "3 days")
            if days != 3 {
                picker.click()
                app.menuItems[days == 1 ? "1 day" : "\(days) days"].click()
            }
            sheet.buttons["Create Link"].click()
            let link = sheet.staticTexts["presignedURL"]
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            let url = try XCTUnwrap(URL(string: try XCTUnwrap(link.value as? String)))
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first { $0.name == "X-Amz-Expires" }?.value, String(days * 86_400))
            let (body, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(body, payload)
            XCTAssertTrue(sheet.buttons["Copy Link"].isEnabled)
            sheet.buttons["Done"].click()
        }
    }

    func testArchivePromptsBeforeOpeningRestore() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKEEL_ARCHIVE_UI_TEST"] == "1",
                          "Requires a loopback S3 fixture supporting Glacier storage classes.")
        continueAfterFailure = false
        let (bucket, service) = try await makeBucket()
        let client = await service.client
        let classes: [S3ClientTypes.StorageClass] = [.glacier, .deepArchive]
        for storage in classes {
            _ = try await client.putObject(input: .init(body: .data(Data("Archive".utf8)), bucket: bucket,
                key: storage.rawValue, storageClass: storage))
        }
        let app = XCUIApplication()
        app.launchEnvironment["SKEEL_UI_BUCKET"] = bucket
        app.launch()
        defer { app.terminate() }
        let sheet = app.sheets.firstMatch
        for storage in classes {
            let row = app.outlineRows.staticTexts[storage.rawValue].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.rightClick()
            app.menuItems["Create Sharing Link…"].click()
            XCTAssertTrue(sheet.staticTexts["Restore this object?"].waitForExistence(timeout: 5))
            XCTAssertFalse(sheet.buttons["Create Link"].exists)
            sheet.buttons["No"].click()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
            row.click()
            app.buttons["Create Sharing Link…"].click()
            sheet.buttons["Yes"].click()
            XCTAssertTrue(sheet.staticTexts["Restore Objects"].waitForExistence(timeout: 5))
            XCTAssertTrue(sheet.frame.contains(sheet.buttons["Restore"].frame))
            sheet.buttons["Cancel"].click()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
            let head = try await service.head(bucket, storage.rawValue)
            XCTAssertEqual(head.restore, .archived)
            _ = try await client.restoreObject(input: .init(bucket: bucket, key: storage.rawValue,
                restoreRequest: .init(days: 1, glacierJobParameters: .init(tier: .standard))))
            row.click()
            app.buttons["Create Sharing Link…"].click()
            XCTAssertTrue(sheet.popUpButtons["presignedURLLifetime"].waitForExistence(timeout: 5))
            sheet.buttons["Cancel"].click()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        }
    }

    func testAboutAndLicense() throws {
        continueAfterFailure = false
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = home.appending(path: "Library/Application Support/Skeel")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("[]".utf8).write(to: store.appending(path: "connections.json"))
        let app = XCUIApplication()
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        app.launch()
        defer { app.terminate() }
        let sheet = app.sheets.firstMatch
        app.typeKey("n", modifierFlags: [.command])
        XCTAssertTrue(app.sheets.firstMatch.staticTexts["New Connection"].waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(sheet.frame.width, 620)
        XCTAssertGreaterThanOrEqual(sheet.frame.height, 420)
        XCTAssertFalse(sheet.popUpButtons["Provider"].exists)
        XCTAssertFalse(sheet.staticTexts["Endpoint"].exists)
        XCTAssertTrue(sheet.secureTextFields.firstMatch.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        app.menuBarItems["Skeel"].click()
        app.menuItems["About Skeel"].firstMatch.click()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS %@", "0.0.1")).firstMatch.waitForExistence(timeout: 5))
        let about = app.windows["About Skeel"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(about.frame.width, 460)
        let copyright = about.staticTexts["Copyright © 2026 RHPT"]
        let licenseLink = about.links["Apache License, Version 2.0"]
        let sourceLink = about.links["BucketDock"]
        XCTAssertTrue(copyright.exists && licenseLink.exists && sourceLink.exists, about.debugDescription)
        let released = about.staticTexts["Released under the "]
        let based = about.staticTexts["Based on "]
        XCTAssertEqual(released.frame.midY, licenseLink.frame.midY, accuracy: 3)
        XCTAssertEqual(based.frame.midY, sourceLink.frame.midY, accuracy: 3)
        XCTAssertLessThan(copyright.frame.maxY, released.frame.minY)
        XCTAssertLessThan(released.frame.maxY, based.frame.minY)
        licenseLink.click()
        let license = app.windows["License"]
        let contents = license.staticTexts.containing(NSPredicate(format: "value CONTAINS %@", "TERMS AND CONDITIONS FOR USE")).firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5))
        XCTAssertTrue((contents.value as? String)?.contains("limitations under the License.") == true)
        license.buttons["Done"].click()
        XCTAssertTrue(license.waitForNonExistence(timeout: 5))
        let help = app.menuBarItems["Help"]
        help.click()
        help.menuItems["License"].click()
        XCTAssertTrue(contents.waitForExistence(timeout: 5))
    }
    private func capture(_ app: XCUIApplication, name: String) {
        guard ProcessInfo.processInfo.environment["SKEEL_CAPTURE_SCREENSHOTS"] == "1" else { return }
        let shot = app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
