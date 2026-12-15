//
//  AudioOutputRoute.swift
//  AudioStreaming
//

import AVFoundation
#if os(macOS)
import CoreAudio
#elseif canImport(UIKit)
import UIKit
#endif

/// How far ahead the renderer output may render, from the current route.
///
/// - Device outputs (speaker, headphones, Bluetooth, USB): the route latency plus a margin, so EQ
///   changes are heard quickly.
/// - AirPlay and CarPlay: no limit, they need to buffer far ahead.
/// - Unknown route (iOS app on a Mac, Mac Catalyst): no limit, so AirPlay keeps working.
/// - App in the background (iOS, tvOS; e.g. a locked screen): no limit. Nobody changes the EQ there, and the
///   system wakes the app less often: a refill timer that fires late drains a short lead and the audio stalls.
///   Read from the application state when the route is made (a launch into the background, e.g. by a remote
///   command), then followed by the lifecycle notifications.
final class AudioOutputRoute {
    /// Called when the route may have changed, on an arbitrary thread
    var onChange: (() -> Void)? {
        get { lock.withLock { _onChange } }
        set { lock.withLock { _onChange = newValue } }
    }
    private var _onChange: (() -> Void)?

    /// Overrides the limit, for tests. `.some(nil)` means no limit.
    var leadLimitOverride: TimeInterval?? {
        didSet { onChange?() }
    }

    /// Added to the route's latency
    private let margin: TimeInterval = 0.25

    private var observer: NSObjectProtocol?
    private var lifecycleObservers = [NSObjectProtocol]()
    private let lock = NSLock()
    private var _isInBackground = false
    /// Whether the app is in the background now, called on the main thread. `nil` where there is no app state.
    typealias BackgroundStateReader = () -> Bool?

    /// The app is in the background (iOS, tvOS). Read when the route is made, then set from the lifecycle
    /// notifications; tests set it directly.
    var isInBackground: Bool {
        get { lock.withLock { _isInBackground } }
        set {
            lock.withLock { _isInBackground = newValue }
            onChange?()
        }
    }
    #if os(macOS)
    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    #endif

    init(readBackgroundState: @escaping BackgroundStateReader = AudioOutputRoute.systemBackgroundState) {
        #if os(macOS)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onChange?() }
        listenerBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultOutputAddress, nil, block)
        #else
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.onChange?()
        }
        #if canImport(UIKit)
        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
                self?.isInBackground = true
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
                self?.isInBackground = false
            },
        ]
        #endif
        #endif
        // The notifications only report changes: a player made in the background needs the state now.
        if Thread.isMainThread {
            if let background = readBackgroundState() { _isInBackground = background }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let background = readBackgroundState() else { return }
                self?.isInBackground = background
            }
        }
    }

    /// The application's state. `UIApplication.shared` is unavailable in app extensions, so it is looked up.
    static func systemBackgroundState() -> Bool? {
        #if canImport(UIKit) && !os(watchOS)
        guard let application = UIApplication.value(forKey: "sharedApplication") as? UIApplication else { return nil }
        return application.applicationState == .background
        #else
        return nil
        #endif
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        #if os(macOS)
        if let listenerBlock {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultOutputAddress, nil, listenerBlock)
        }
        #endif
    }

    /// The most audio to render ahead, in seconds. `nil` means no limit. Reads the route, so cache it.
    func leadLimit() -> TimeInterval? {
        if let leadLimitOverride { return leadLimitOverride }
        if isInBackground { return nil }
        #if os(macOS)
        return defaultOutputIsAirPlay() ? nil : 0.25 + margin
        #else
        let processInfo = ProcessInfo.processInfo
        if processInfo.isMacCatalystApp || processInfo.isiOSAppOnMac {
            return nil
        }
        let session = AVAudioSession.sharedInstance()
        let remotePorts: Set<AVAudioSession.Port> = [.airPlay, .carAudio]
        let outputs = session.currentRoute.outputs
        guard !outputs.isEmpty, !outputs.contains(where: { remotePorts.contains($0.portType) }) else { return nil }
        return session.outputLatency + margin
        #endif
    }

    #if os(macOS)
    private func defaultOutputIsAirPlay() -> Bool {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = defaultOutputAddress
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr
        else { return false }
        var transportType = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        var transportAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &transportAddress, 0, nil, &size, &transportType) == noErr
        else { return false }
        return transportType == kAudioDeviceTransportTypeAirPlay
    }
    #endif
}
