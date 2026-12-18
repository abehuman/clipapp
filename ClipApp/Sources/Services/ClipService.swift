//
//  ClipService.swift
//
//  Clipy
//  GitHub: https://github.com/clipy
//  HP: https://clipy-app.com
//
//  Created by Econa77 on 2016/11/17.
//
//  Copyright © 2015-2018 Clipy Project.
//

import AVFAudio
import Cocoa
import CoreAudio
import Dependencies
import Foundation
import RxSwift
import RxCocoa

final class ClipService {

    // MARK: - Properties
    @MainActor private var cachedChangeCount = 0
    @MainActor private var disposeBag = DisposeBag()
    @MainActor
    private var internalPasteboardChange: (name: NSPasteboard.Name, count: Int)?
    private let historyQueue = DispatchQueue(label: "jp.co.aiv.clipApp.history-capture", qos: .userInitiated)
    private let historyLock = NSRecursiveLock(name: "jp.co.aiv.clipApp.ClipUpdatable")
    private let copySoundPlayer: () -> Void
    private let defaults: () -> UserDefaults

    @Dependency(\.pasteboardHistoryRepository)
    private var pasteboardHistoryRepository
    @Dependency(\.textRecognizer)
    private var textRecognizer

    init(copySoundPlayer: (() -> Void)? = nil,
         defaults: @escaping () -> UserDefaults = { AppEnvironment.current.defaults }) {
        self.copySoundPlayer = copySoundPlayer ?? CopySoundPlayer().play
        self.defaults = defaults
    }

    // MARK: - Clips
    @MainActor
    func startMonitoring(in pasteboard: NSPasteboard = .general) {
        disposeBag = DisposeBag()
        monitorCopySound(in: pasteboard).disposed(by: disposeBag)

        // AppKit also reads the pasteboard on the main thread. Capture data there, then
        // finish saving each snapshot before taking another to bound memory use.
        Observable<Int>.interval(.milliseconds(500), scheduler: MainScheduler.instance)
            .flatMapFirst { [weak self] _ -> Observable<Void> in
                guard let self, let assets = self.captureClipboardAssets(in: pasteboard) else { return .empty() }
                return self.saveClipboardAssets(assets)
            }
            .subscribe()
            .disposed(by: disposeBag)
    }

    func clearAll() {
        historyQueue.sync { pasteboardHistoryRepository.deleteAll() }
        let repository = pasteboardHistoryRepository
        DispatchQueue.global(qos: .utility).async {
            repository.reclaimUnusedStorage(force: true)
        }
        // Clear legacy Realm-backed history caches used through v1.2.1.
        try? FileManager.default.removeItem(atPath: CPYUtilities.applicationSupportFolder())
    }

    func delete(id: PasteboardHistory.ID) {
        historyQueue.sync { pasteboardHistoryRepository.deleteHistory(id: id) }
    }

    @MainActor
    func incrementChangeCount() {
        cachedChangeCount += 1
    }

    @MainActor
    func performInternalPasteboardWrite(to pasteboard: NSPasteboard, _ write: () -> Int) {
        internalPasteboardChange = (pasteboard.name, write())
    }

    @MainActor
    func monitorCopySound(in pasteboard: NSPasteboard) -> Disposable {
        defaults().rx.observe(Bool.self, Constants.UserDefaults.playSoundOnCopy)
            .map { $0 == true }
            .distinctUntilChanged()
            .observe(on: MainScheduler.instance)
            .flatMapLatest { [weak self] enabled -> Observable<Bool> in
                guard enabled, let self else { return .empty() }
                var lastHandledChangeCount = pasteboard.changeCount
                return Observable<Int>.interval(.milliseconds(100), scheduler: MainScheduler.instance)
                    .map { [weak self] _ in
                        self?.shouldPlayCopySound(in: pasteboard, lastHandledChangeCount: &lastHandledChangeCount) ?? false
                    }
            }
            .filter { $0 }
            .subscribe(onNext: { [weak self] _ in self?.copySoundPlayer() })
    }

}

private extension ClipService {
    @MainActor
    func shouldPlayCopySound(in pasteboard: NSPasteboard, lastHandledChangeCount: inout Int) -> Bool {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastHandledChangeCount else { return false }

        if let internalPasteboardChange, internalPasteboardChange.name == pasteboard.name {
            self.internalPasteboardChange = nil
            if internalPasteboardChange.count == changeCount {
                lastHandledChangeCount = changeCount
                return false
            }
        }

        // Clearing the pasteboard advances its change count before data types are available.
        guard !(pasteboard.types ?? []).isEmpty, pasteboard.changeCount == changeCount else { return false }

        lastHandledChangeCount = changeCount
        return true
    }
}

// MARK: - Copy Sound
final class CopySoundPlayer {
    private let queue = DispatchQueue(label: "jp.co.aiv.clipApp.copy-sound", qos: .userInitiated)
    private var playing: [(player: AVAudioPlayer, start: TimeInterval)] = []

    func play() {
        queue.async { [self] in
            playing.removeAll { !$0.player.isPlaying }
            let needsWarmUp = Self.idleExternalOutput
            let url = URL(fileURLWithPath: "/System/Library/Sounds/Tink.aiff")
            guard let player = try? AVAudioPlayer(contentsOf: url), player.prepareToPlay() else {
                return playFallback()
            }

            let now = player.deviceCurrentTime
            let start = Self.startTime(now: now, needsWarmUp: needsWarmUp, previous: playing.last?.start)
            if start > now && player.play(atTime: start) {
                playing.append((player, start))
            } else if player.play() {
                playing.append((player, now))
            } else {
                playFallback()
            }
        }
    }

    static func startTime(now: TimeInterval, needsWarmUp: Bool, previous: TimeInterval?) -> TimeInterval {
        // Tink is loudest in its first 25 ms. Start idle hardware ahead of that transient
        // and keep a second copy from overtaking or masking the pending sound.
        let ready = needsWarmUp ? now + 0.2 : now
        return max(ready, previous.map { $0 + 0.075 } ?? now)
    }

    private static var idleExternalOutput: Bool {
        guard let device = property(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject)),
              let transport = property(kAudioDevicePropertyTransportType, of: device),
              transport != kAudioDeviceTransportTypeBuiltIn else { return false }
        return property(kAudioDevicePropertyDeviceIsRunningSomewhere, of: device) == 0
    }

    private static func property(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func playFallback() {
        DispatchQueue.main.async { NSSound(named: NSSound.Name("Tink"))?.play() }
    }
}

// MARK: - Create Clip
extension ClipService {
    @MainActor
    private func captureClipboardAssets(in pasteboard: NSPasteboard) -> [PasteboardContent.Asset]? {
        let changeCount = pasteboard.changeCount
        guard changeCount != cachedChangeCount else { return nil }
        cachedChangeCount = changeCount

        let defaults = self.defaults()
        let storeTypes = defaults.object(forKey: Constants.UserDefaults.storeTypes) as? [String: NSNumber] ?? [:]
        // Prefer the root pasteboard types because they are comprehensive and can include root-only
        // fallback types such as .deprecatedFilenames and .tiff. Fall back to item types when needed,
        // then let PasteboardAvailableType filter the storeable types.
        let types = PasteboardAvailableType.availableTypes(
            from: pasteboard.types ?? pasteboard.pasteboardItems?.flatMap(\.types) ?? [],
            storeAvailableTypes: storeTypes.filter { $0.value.boolValue }.compactMap { PasteboardAvailableType(rawValue: $0.key) },
            ignoresConcealedType: defaults.bool(forKey: Constants.UserDefaults.ignoreConcealedPasteboardType)
        )
        guard !types.isEmpty else { return nil }

        // Excluded application
        guard !AppEnvironment.current.excludeAppService.frontProcessIsExcludedApplication() else { return nil }
        // Special applications
        guard !AppEnvironment.current.excludeAppService.copiedProcessIsExcludedApplications(pasteboard: pasteboard) else { return nil }

        let assets = PasteboardContent.readAssets(from: pasteboard, types: types)
        guard !assets.isEmpty, pasteboard.changeCount == changeCount else { return nil }
        return assets
    }

    private func saveClipboardAssets(_ assets: [PasteboardContent.Asset]) -> Observable<Void> {
        Observable.create { [historyQueue, weak self] observer in
            let work = DispatchWorkItem { [weak self] in
                if let self, let content = PasteboardContent(assets: assets) {
                    self.historyLock.lock(); defer { self.historyLock.unlock() }
                    self.save(content)
                }
                DispatchQueue.main.async { observer.onCompleted() }
            }
            historyQueue.async(execute: work)
            return Disposables.create { work.cancel() }
        }
    }

    func create(with image: NSImage) {
        historyLock.lock(); defer { historyLock.unlock() }

        guard let content = PasteboardContent(image: image) else { return }
        save(content)
    }

    private func save(_ content: PasteboardContent) {
        let defaults = self.defaults()
        // Copy already copied history
        let isCopySameHistory = defaults.bool(forKey: Constants.UserDefaults.copySameHistory)
        let historyID = PasteboardHistory.ID(rawValue: content.hash)
        if pasteboardHistoryRepository.fetchHistory(id: historyID) != nil, !isCopySameHistory { return }

        // Don't save empty string history
        if content.isOnlyStringType && content.stringValue.isEmpty { return }

        // Overwrite same history
        let isOverwriteHistory = defaults.bool(forKey: Constants.UserDefaults.overwriteSameHistory)
        let savedHash = (isOverwriteHistory) ? content.hash : UUID().uuidString

        let unixTime = Int(Date().timeIntervalSince1970)
        let id = PasteboardHistory.ID(rawValue: savedHash)
        let maxHistorySize = defaults.integer(forKey: Constants.UserDefaults.maxHistorySize)
        let reorderClipsAfterPasting = defaults.bool(forKey: Constants.UserDefaults.reorderClipsAfterPasting)
        let result = pasteboardHistoryRepository.save(
            id: id,
            content: content,
            updateAt: unixTime,
            sortsByCreatedAt: !reorderClipsAfterPasting,
            maxHistorySize: maxHistorySize
        )
        switch result {
        case .saved:
            textRecognizer.recognizeTextIfNeeded(id: id)
        case let .rejectedItemTooLarge(maximumBytes):
            DispatchQueue.main.async {
                AppEnvironment.current.menuManager.setCaptureLimitNotice(maximumBytes: maximumBytes)
            }
        case .historyDisabled, .failed:
            break
        }
    }
}
