import AppKit
import Carbon
import Dependencies
import DependenciesTestSupport
import Foundation
import Magnet
import Sharing
import Testing
import os
@testable import ClipApp

@Suite(.serialized, .dependencies)
final class HotKeyServiceTests {
    @Dependency(\.defaultAppStorage)
    var appStorage

    init() {
        CPYUtilities.registerUserDefaultKeys(appStorage)
    }

    @Test
    func migratesLegacyMenuBarIconStylesToVisibility() throws {
        let visibleSuiteName = "HotKeyServiceTests.menuBar.visible.\(UUID().uuidString)"
        let hiddenSuiteName = "HotKeyServiceTests.menuBar.hidden.\(UUID().uuidString)"
        let defaultSuiteName = "HotKeyServiceTests.menuBar.default.\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removePersistentDomain(forName: visibleSuiteName)
            UserDefaults.standard.removePersistentDomain(forName: hiddenSuiteName)
            UserDefaults.standard.removePersistentDomain(forName: defaultSuiteName)
        }

        let visibleDefaults = try #require(UserDefaults(suiteName: visibleSuiteName))
        visibleDefaults.set(2, forKey: Constants.UserDefaults.showStatusItem)
        CPYUtilities.registerUserDefaultKeys(visibleDefaults)
        #expect(visibleDefaults.bool(forKey: Constants.UserDefaults.showStatusItem))

        let hiddenDefaults = try #require(UserDefaults(suiteName: hiddenSuiteName))
        hiddenDefaults.set(0, forKey: Constants.UserDefaults.showStatusItem)
        CPYUtilities.registerUserDefaultKeys(hiddenDefaults)
        #expect(!hiddenDefaults.bool(forKey: Constants.UserDefaults.showStatusItem))

        let defaultDefaults = try #require(UserDefaults(suiteName: defaultSuiteName))
        CPYUtilities.registerUserDefaultKeys(defaultDefaults)
        #expect(defaultDefaults.bool(forKey: Constants.UserDefaults.showStatusItem))
        #expect(defaultDefaults.bool(forKey: Constants.UserDefaults.playSoundOnCopy))
        #expect(!defaultDefaults.bool(forKey: Constants.UserDefaults.didShowMenuBarHiddenNotice))
    }

    @Test
    func copySoundAllowsIdleOutputToStartBeforeTheFirstTone() {
        let first = CopySoundPlayer.startTime(now: 10, needsWarmUp: true, previous: nil)
        #expect(first == 10.2)
        let second = CopySoundPlayer.startTime(now: 10.1, needsWarmUp: false, previous: first)
        #expect(second >= first + 0.05)
        #expect(CopySoundPlayer.startTime(now: 10.4, needsWarmUp: false, previous: second) == 10.4)
        #expect(CopySoundPlayer.startTime(now: 20, needsWarmUp: true, previous: nil) == 20.2)
    }

    @Test
    @MainActor
    func copySoundRespectsPreferenceAndIgnoresInternalPasteboardWrites() async throws {
        let defaults = appStorage
        let plays = OSAllocatedUnfairLock(initialState: 0)
        let service = ClipService(copySoundPlayer: { plays.withLock { $0 += 1 } }, defaults: { defaults })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try #require(pasteboard.setString("existing", forType: .string))

        let monitor = service.monitorCopySound(in: pasteboard)
        defer { withExtendedLifetime(service) { monitor.dispose() } }
        try await Task.sleep(for: .milliseconds(250))
        #expect(plays.withLock { $0 } == 0)

        defaults.set(false, forKey: Constants.UserDefaults.playSoundOnCopy)
        pasteboard.clearContents()
        try #require(pasteboard.setString("copied while off", forType: .string))
        try await Task.sleep(for: .milliseconds(250))
        #expect(plays.withLock { $0 } == 0)

        defaults.set(true, forKey: Constants.UserDefaults.playSoundOnCopy)
        try await Task.sleep(for: .milliseconds(250))
        #expect(plays.withLock { $0 } == 0)

        service.performInternalPasteboardWrite(to: pasteboard) {
            let changeCount = pasteboard.clearContents()
            pasteboard.setString("internal", forType: .string)
            return changeCount
        }
        try await Task.sleep(for: .milliseconds(250))
        #expect(plays.withLock { $0 } == 0)

        pasteboard.clearContents()
        try #require(pasteboard.setString("external", forType: .string))
        try await Task.sleep(for: .milliseconds(250))
        #expect(plays.withLock { $0 } == 1)
    }

    @Test(arguments: [false, true])
    @MainActor
    func copySoundRetriesUntilTypesAreAvailable(writesObjects: Bool) async throws {
        let defaults = appStorage
        let plays = OSAllocatedUnfairLock(initialState: 0)
        let service = ClipService(copySoundPlayer: { plays.withLock { $0 += 1 } }, defaults: { defaults })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = service.monitorCopySound(in: pasteboard)
        defer { withExtendedLifetime(service) { monitor.dispose() } }

        let changeCount = pasteboard.clearContents()
        try await Task.sleep(for: .milliseconds(250))
        #expect(plays.withLock { $0 } == 0)

        if writesObjects {
            try #require(pasteboard.writeObjects(["external" as NSString]))
        } else {
            try #require(pasteboard.setString("external", forType: .string))
        }
        #expect(pasteboard.changeCount == changeCount)
        try await Task.sleep(for: .milliseconds(300))
        #expect(plays.withLock { $0 } == 1)
    }

    @Test
    @MainActor
    func copySoundKeepsUpWithRapidCopies() async throws {
        let defaults = appStorage
        let plays = OSAllocatedUnfairLock(initialState: 0)
        let service = ClipService(copySoundPlayer: { plays.withLock { $0 += 1 } }, defaults: { defaults })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = service.monitorCopySound(in: pasteboard)
        defer { withExtendedLifetime(service) { monitor.dispose() } }

        for _ in 0..<12 {
            pasteboard.clearContents()
            try #require(pasteboard.setString("same text", forType: .string))
            try await Task.sleep(for: .milliseconds(333))
        }

        #expect(plays.withLock { $0 } == 12)
    }

    @Test(.dependencies { try $0.bootstrapDatabase() }, .timeLimit(.minutes(1)))
    @MainActor
    func copySoundAndHistoryMonitorTheSamePasteboard() async throws {
        let defaults = appStorage
        let repository = PasteboardHistoryRepository()
        let playbackThreads = OSAllocatedUnfairLock(initialState: [Bool]())
        let service = withDependencies {
            $0.pasteboardHistoryRepository = repository
            $0.textRecognizer = IgnoringTextRecognizer()
        } operation: {
            ClipService(copySoundPlayer: {
                playbackThreads.withLock { $0.append(Thread.isMainThread) }
            }, defaults: { defaults })
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { withExtendedLifetime(service) { pasteboard.releaseGlobally() } }
        service.startMonitoring(in: pasteboard)

        for index in 1...6 {
            pasteboard.clearContents()
            try #require(pasteboard.setString("copy \(index)", forType: .string))
            try await Task.sleep(for: .milliseconds(250))
        }

        let expected = try #require(PasteboardContent(assets: [.init(type: .string, data: Data("copy 6".utf8))]))
        let expectedID = PasteboardHistory.ID(rawValue: expected.hash)
        try await waitUntil { repository.fetchHistory(id: expectedID) != nil }
        #expect(playbackThreads.withLock { $0 } == Array(repeating: true, count: 6))
        #expect(repository.fetchContent(id: expectedID)?.stringValue == "copy 6")
    }

    private struct IgnoringTextRecognizer: TextRecognizerProtocol {
        func recognizeTextIfNeeded(id: PasteboardHistory.ID) {}
    }

    @Test
    func migrateDefaultSettings() throws {
        let service = HotKeyService()
        #expect(service.mainKeyCombo == nil)
        #expect(service.historyKeyCombo == nil)
        #expect(service.snippetKeyCombo == nil)

        #expect(appStorage.bool(forKey: Constants.HotKey.migrateNewKeyCombo) == false)
        service.setupDefaultHotKeys()
        #expect(appStorage.bool(forKey: Constants.HotKey.migrateNewKeyCombo) == true)

        let mainKeyCombo = try #require(service.mainKeyCombo)
        #expect(mainKeyCombo.QWERTYKeyCode == 9)
        #expect(mainKeyCombo.modifiers == 768)
        #expect(mainKeyCombo.doubledModifiers == false)
        #expect(mainKeyCombo.keyEquivalent.uppercased() == "V")

        let historyKeyCombo = try #require(service.historyKeyCombo)
        #expect(historyKeyCombo.QWERTYKeyCode == 9)
        #expect(historyKeyCombo.modifiers == 4352)
        #expect(historyKeyCombo.doubledModifiers == false)
        #expect(historyKeyCombo.keyEquivalent.uppercased() == "V")

        let snippetKeyCombo = try #require(service.snippetKeyCombo)
        #expect(snippetKeyCombo.QWERTYKeyCode == 11)
        #expect(snippetKeyCombo.modifiers == 768)
        #expect(snippetKeyCombo.doubledModifiers == false)
        #expect(snippetKeyCombo.keyEquivalent.uppercased() == "B")
    }

    @Test
    func migrateCustomizeSettings() throws {
        let service = HotKeyService()
        #expect(service.mainKeyCombo == nil)
        #expect(service.historyKeyCombo == nil)
        #expect(service.snippetKeyCombo == nil)

        let defaultKeyCombos: [String: Any] = [Constants.Menu.clip: ["keyCode": 0, "modifiers": 4352],
                                               Constants.Menu.history: ["keyCode": 9, "modifiers": 768],
                                               Constants.Menu.snippet: ["keyCode": 11, "modifiers": 4352]]
        appStorage.register(defaults: [Constants.UserDefaults.hotKeys: defaultKeyCombos])

        #expect(appStorage.bool(forKey: Constants.HotKey.migrateNewKeyCombo) == false)
        service.setupDefaultHotKeys()
        #expect(appStorage.bool(forKey: Constants.HotKey.migrateNewKeyCombo) == true)

        let mainKeyCombo = try #require(service.mainKeyCombo)
        #expect(mainKeyCombo.QWERTYKeyCode == 0)
        #expect(mainKeyCombo.modifiers == 4352)
        #expect(mainKeyCombo.doubledModifiers == false)
        #expect(mainKeyCombo.keyEquivalent.uppercased() == "A")

        let historyKeyCombo = try #require(service.historyKeyCombo)
        #expect(historyKeyCombo.QWERTYKeyCode == 9)
        #expect(historyKeyCombo.modifiers == 768)
        #expect(historyKeyCombo.doubledModifiers == false)
        #expect(historyKeyCombo.keyEquivalent.uppercased() == "V")

        let snippetKeyCombo = try #require(service.snippetKeyCombo)
        #expect(snippetKeyCombo.QWERTYKeyCode == 11)
        #expect(snippetKeyCombo.modifiers == 4352)
        #expect(snippetKeyCombo.doubledModifiers == false)
        #expect(snippetKeyCombo.keyEquivalent.uppercased() == "B")
    }

    @Test
    func saveKeyCombos() throws {
        appStorage.set(true, forKey: Constants.HotKey.migrateNewKeyCombo)

        let service = HotKeyService()
        #expect(service.mainKeyCombo == nil)
        #expect(service.historyKeyCombo == nil)
        #expect(service.snippetKeyCombo == nil)

        #expect(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.mainKeyCombo) == nil)
        #expect(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.historyKeyCombo) == nil)
        #expect(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.snippetKeyCombo) == nil)

        service.setupDefaultHotKeys()
        #expect(service.mainKeyCombo == nil)
        #expect(service.historyKeyCombo == nil)
        #expect(service.snippetKeyCombo == nil)

        let mainKeyCombo = try #require(KeyCombo(QWERTYKeyCode: 9, carbonModifiers: 768))
        let historyKeyCombo = try #require(KeyCombo(doubledCocoaModifiers: .command))
        let snippetKeyCombo = try #require(KeyCombo(QWERTYKeyCode: 0, cocoaModifiers: .shift))

        service.change(with: .main, keyCombo: mainKeyCombo)
        service.change(with: .history, keyCombo: historyKeyCombo)
        service.change(with: .snippet, keyCombo: snippetKeyCombo)

        let savedMainKeyCombo = try #require(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.mainKeyCombo))
        let savedHistoryKeyCombo = try #require(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.historyKeyCombo))
        let savedSnippetKeyCombo = try #require(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.snippetKeyCombo))

        #expect(savedMainKeyCombo.QWERTYKeyCode == 9)
        #expect(savedMainKeyCombo.modifiers == 768)
        #expect(savedMainKeyCombo.doubledModifiers == false)
        #expect(savedMainKeyCombo.keyEquivalent.uppercased() == "V")

        #expect(savedHistoryKeyCombo.QWERTYKeyCode == 0)
        #expect(savedHistoryKeyCombo.modifiers == cmdKey)
        #expect(savedHistoryKeyCombo.doubledModifiers == true)
        #expect(savedHistoryKeyCombo.keyEquivalent.uppercased() == "")

        #expect(savedSnippetKeyCombo.QWERTYKeyCode == 0)
        #expect(savedSnippetKeyCombo.modifiers == shiftKey)
        #expect(savedSnippetKeyCombo.doubledModifiers == false)
        #expect(savedSnippetKeyCombo.keyEquivalent.uppercased() == "A")

        service.change(with: .main, keyCombo: nil)
        #expect(service.mainKeyCombo == nil)
        #expect(appStorage.archiveDataForKey(KeyCombo.self, key: Constants.HotKey.mainKeyCombo) == nil)
    }

    @Test
    func unarchiveSavedKeyCombos() throws {
        appStorage.set(true, forKey: Constants.HotKey.migrateNewKeyCombo)

        let mainKeyCombo = try #require(KeyCombo(QWERTYKeyCode: 9, carbonModifiers: 768))
        let historyKeyCombo = try #require(KeyCombo(doubledCocoaModifiers: .command))
        let snippetKeyCombo = try #require(KeyCombo(QWERTYKeyCode: 0, cocoaModifiers: .shift))

        appStorage.setArchiveData(mainKeyCombo, forKey: Constants.HotKey.mainKeyCombo)
        appStorage.setArchiveData(historyKeyCombo, forKey: Constants.HotKey.historyKeyCombo)
        appStorage.setArchiveData(snippetKeyCombo, forKey: Constants.HotKey.snippetKeyCombo)

        let service = HotKeyService()
        #expect(service.mainKeyCombo == nil)
        #expect(service.historyKeyCombo == nil)
        #expect(service.snippetKeyCombo == nil)

        service.setupDefaultHotKeys()

        let savedMainKeyCombo = try #require(service.mainKeyCombo)
        #expect(savedMainKeyCombo.QWERTYKeyCode == 9)
        #expect(savedMainKeyCombo.modifiers == 768)
        #expect(savedMainKeyCombo.doubledModifiers == false)
        #expect(savedMainKeyCombo.keyEquivalent.uppercased() == "V")

        let savedHistoryKeyCombo = try #require(service.historyKeyCombo)
        #expect(savedHistoryKeyCombo.QWERTYKeyCode == 0)
        #expect(savedHistoryKeyCombo.modifiers == cmdKey)
        #expect(savedHistoryKeyCombo.doubledModifiers == true)
        #expect(savedHistoryKeyCombo.keyEquivalent.uppercased() == "")

        let savedSnippetKeyCombo = try #require(service.snippetKeyCombo)
        #expect(savedSnippetKeyCombo.QWERTYKeyCode == 0)
        #expect(savedSnippetKeyCombo.modifiers == shiftKey)
        #expect(savedSnippetKeyCombo.doubledModifiers == false)
        #expect(savedSnippetKeyCombo.keyEquivalent.uppercased() == "A")
    }

    @Test
    func defaultKeyCombos() {
        let keyCombos = HotKeyService.defaultKeyCombos
        let mainCombos = keyCombos[Constants.Menu.clip] as? [String: Int]
        let historyCombos = keyCombos[Constants.Menu.history] as? [String: Int]
        let snippetCombos = keyCombos[Constants.Menu.snippet] as? [String: Int]

        #expect(mainCombos?["keyCode"] == 9)
        #expect(mainCombos?["modifiers"] == 768)

        #expect(historyCombos?["keyCode"] == 9)
        #expect(historyCombos?["modifiers"] == 4352)

        #expect(snippetCombos?["keyCode"] == 11)
        #expect(snippetCombos?["modifiers"] == 768)
    }

    @Test
    func addAndRemoveClearHistoryHotkey() throws {
        let service = HotKeyService()

        #expect(service.clearHistoryKeyCombo == nil)

        let keyCombo = try #require(KeyCombo(QWERTYKeyCode: 10, carbonModifiers: cmdKey))
        service.changeClearHistoryKeyCombo(keyCombo)

        #expect(service.clearHistoryKeyCombo != nil)
        #expect(service.clearHistoryKeyCombo == keyCombo)

        let savedData = try #require(appStorage.object(forKey: Constants.HotKey.clearHistoryKeyCombo) as? Data)
        let savedKeyCombo = try #require(NSKeyedUnarchiver.unarchiveObject(with: savedData) as? KeyCombo)
        #expect(savedKeyCombo == keyCombo)

        service.changeClearHistoryKeyCombo(nil)
        #expect(service.clearHistoryKeyCombo == nil)
    }
}
