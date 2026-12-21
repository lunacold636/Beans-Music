import AVFoundation
import Combine
import Foundation
import MediaToolbox
import UIKit
import os

/// 堆分配的 os_unfair_lock 封装：避免实时音频线程调用 ObjC NSLock，支持零阻塞 tryLock()。
private final class RealtimeUnfairLock {
    private let storage: UnsafeMutablePointer<os_unfair_lock>

    init() {
        storage = .allocate(capacity: 1)
        storage.initialize(to: os_unfair_lock())
    }

    deinit {
        storage.deinitialize(count: 1)
        storage.deallocate()
    }

    func lock() { os_unfair_lock_lock(storage) }
    func unlock() { os_unfair_lock_unlock(storage) }
    func tryLock() -> Bool { os_unfair_lock_trylock(storage) }
}

enum BeansEqualizerPreset: String, CaseIterable, Identifiable {
    case flat
    case bass
    case vocal
    case pop
    case rock
    case classical
    case jazz
    case electronic
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .flat: return "默认"
        case .bass: return "低音增强"
        case .vocal: return "人声"
        case .pop: return "流行"
        case .rock: return "摇滚"
        case .classical: return "古典"
        case .jazz: return "爵士"
        case .electronic: return "电子"
        case .custom: return "自定义"
        }
    }

    var gains: [Double]? {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bass: return [6, 5, 3, 1, 0, 0, -1, -1, 0, 0]
        case .vocal: return [-2, -1, 0, 2, 4, 4, 3, 2, 0, -1]
        case .pop: return [2, 2, 1, 0, 2, 3, 2, 1, 2, 2]
        case .rock: return [5, 4, 2, -1, -2, 1, 3, 4, 5, 4]
        case .classical: return [3, 2, 1, 0, 0, 1, 2, 3, 4, 4]
        case .jazz: return [3, 2, 1, 2, -1, -1, 0, 2, 3, 3]
        case .electronic: return [5, 4, 1, -2, -1, 2, 4, 3, 5, 4]
        case .custom: return nil
        }
    }
}

struct BeansEqualizerCustomPreset: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var gains: [Double]
    var preampGain: Double

    init(id: String = UUID().uuidString, name: String, gains: [Double], preampGain: Double) {
        self.id = id
        self.name = name
        self.gains = gains
        self.preampGain = preampGain
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, gains, preampGain
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        gains = (try? c.decodeIfPresent([Double].self, forKey: .gains)) ?? []
        preampGain = (try? c.decodeIfPresent(Double.self, forKey: .preampGain)) ?? 0
    }
}

/// AVPlayerItem uses an audio-processing tap for the equalizer, so it keeps the
/// existing AVPlayer playback, queue, remote command, and background behavior.
final class BeansEqualizer: ObservableObject {
    static let shared = BeansEqualizer()
    static let settingsDidChange = Notification.Name("beans.equalizer.settingsDidChange")
    static let enabledDidChange = Notification.Name("beans.equalizer.enabledDidChange")

    static let bandFrequencies: [Double] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let maximumGain: Double = 12

    @Published private(set) var isEnabled: Bool
    @Published private(set) var bandGains: [Double]
    @Published private(set) var selectedPreset: BeansEqualizerPreset
    @Published private(set) var selectedCustomPresetName: String?
    @Published private(set) var preampGain: Double
    @Published private(set) var customPresets: [BeansEqualizerCustomPreset]

    private let defaults = UserDefaults.standard
    private let configurationLock = RealtimeUnfairLock()
    private var processingEnabled = false
    private var processingGains = EqualizerBandGains.zero
    private var processingPreampLinear: Float = 1
    private var parameterGeneration: UInt64 = 1
    private var pendingPersistWorkItem: DispatchWorkItem?
    private var lifecycleObservers: [NSObjectProtocol] = []

    private static let enabledKey = "beans.equalizer.enabled"
    private static let gainsKey = "beans.equalizer.bandGains"
    private static let presetKey = "beans.equalizer.preset"
    private static let customPresetNameKey = "beans.equalizer.customPresetName"
    private static let customPresetsKey = "beans.equalizer.customPresets"
    private static let preampKey = "beans.equalizer.preampGain"
    private static let maximumChannels = 8

    private init() {
        let storedGains = defaults.array(forKey: Self.gainsKey)?
            .compactMap { ($0 as? NSNumber)?.doubleValue }
        let normalizedGains = Self.normalizedGains(storedGains)
        let storedPreset = defaults.string(forKey: Self.presetKey)
            .flatMap(BeansEqualizerPreset.init(rawValue:)) ?? .flat
        let storedCustomPresets = defaults.data(forKey: Self.customPresetsKey)
            .flatMap { try? JSONDecoder().decode([BeansEqualizerCustomPreset].self, from: $0) } ?? []
        let normalizedCustomPresets = storedCustomPresets.compactMap { preset -> BeansEqualizerCustomPreset? in
            let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return BeansEqualizerCustomPreset(
                id: preset.id,
                name: name,
                gains: Self.normalizedGains(preset.gains),
                preampGain: Self.normalizedGain(preset.preampGain)
            )
        }

        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? false
        bandGains = normalizedGains
        selectedPreset = storedPreset
        selectedCustomPresetName = defaults.string(forKey: Self.customPresetNameKey)
        preampGain = Self.normalizedGain((defaults.object(forKey: Self.preampKey) as? NSNumber)?.doubleValue ?? 0)
        customPresets = normalizedCustomPresets
        processingEnabled = isEnabled
        processingGains = EqualizerBandGains(normalizedGains)
        processingPreampLinear = Self.linearGain(for: preampGain)
        let persistNotifications: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.willTerminateNotification
        ]
        lifecycleObservers = persistNotifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.flushPendingPersist()
            }
        }
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        pendingPersistWorkItem?.cancel()
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        configurationLock.lock()
        processingEnabled = enabled
        parameterGeneration &+= 1
        configurationLock.unlock()
        defaults.set(enabled, forKey: Self.enabledKey)
        NotificationCenter.default.post(name: Self.enabledDidChange, object: self)
        notifySettingsChanged()
    }

    func setBandGain(at index: Int, to gain: Double) {
        guard bandGains.indices.contains(index) else { return }
        let normalized = Self.normalizedGain(gain)
        guard bandGains[index] != normalized else { return }
        var updatedGains = bandGains
        updatedGains[index] = normalized
        bandGains = updatedGains
        selectedPreset = .custom
        selectedCustomPresetName = nil
        let packedGains = EqualizerBandGains(updatedGains)
        configurationLock.lock()
        processingGains = packedGains
        parameterGeneration &+= 1
        configurationLock.unlock()
        schedulePersist()
        notifySettingsChanged()
    }

    func setPreampGain(_ gain: Double) {
        let normalized = Self.normalizedGain(gain)
        guard preampGain != normalized else { return }
        preampGain = normalized
        selectedPreset = .custom
        selectedCustomPresetName = nil
        configurationLock.lock()
        processingPreampLinear = Self.linearGain(for: normalized)
        parameterGeneration &+= 1
        configurationLock.unlock()
        schedulePersist()
        notifySettingsChanged()
    }

    func applyPreset(_ preset: BeansEqualizerPreset) {
        guard let gains = preset.gains else { return }
        let normalized = Self.normalizedGains(gains)
        bandGains = normalized
        selectedPreset = preset
        selectedCustomPresetName = nil
        preampGain = 0
        let packedGains = EqualizerBandGains(normalized)
        configurationLock.lock()
        processingGains = packedGains
        processingPreampLinear = 1
        parameterGeneration &+= 1
        configurationLock.unlock()
        persistNow()
        notifySettingsChanged()
    }

    func applyCustomPreset(_ preset: BeansEqualizerCustomPreset) {
        let normalized = Self.normalizedGains(preset.gains)
        let normalizedPreamp = Self.normalizedGain(preset.preampGain)
        bandGains = normalized
        selectedPreset = .custom
        selectedCustomPresetName = preset.name
        preampGain = normalizedPreamp
        let packedGains = EqualizerBandGains(normalized)
        configurationLock.lock()
        processingGains = packedGains
        processingPreampLinear = Self.linearGain(for: normalizedPreamp)
        parameterGeneration &+= 1
        configurationLock.unlock()
        persistNow()
        notifySettingsChanged()
    }

    @discardableResult
    func saveCustomPreset(name: String) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        let current = BeansEqualizerCustomPreset(
            name: trimmedName,
            gains: bandGains,
            preampGain: preampGain
        )
        if let index = customPresets.firstIndex(where: {
            $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame
        }) {
            customPresets[index] = BeansEqualizerCustomPreset(
                id: customPresets[index].id,
                name: trimmedName,
                gains: current.gains,
                preampGain: current.preampGain
            )
        } else {
            customPresets.append(current)
        }
        selectedPreset = .custom
        selectedCustomPresetName = trimmedName
        persistNow()
        return true
    }

    func deleteCustomPreset(_ preset: BeansEqualizerCustomPreset) {
        customPresets.removeAll { $0.id == preset.id }
        if let selectedCustomPresetName,
           selectedCustomPresetName.caseInsensitiveCompare(preset.name) == .orderedSame {
            self.selectedCustomPresetName = nil
        }
        persistNow()
    }

    func reset() {
        applyPreset(.flat)
    }

    /// Creates one processing tap per AVPlayerItem. The singleton stays alive for
    /// the whole app lifetime, so the tap's unretained callback context is stable.
    func makeAudioMix(for track: AVAssetTrack) -> AVAudioMix? {
        configurationLock.lock()
        let shouldProcess = processingEnabled
        configurationLock.unlock()
        guard shouldProcess else { return nil }

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: equalizerTapInit,
            finalize: equalizerTapFinalize,
            prepare: equalizerTapPrepare,
            unprepare: equalizerTapUnprepare,
            process: equalizerTapProcess
        )
        #if compiler(>=6.2)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard status == noErr, let tap else {
            BeansLogger.shared.log("均衡器音频处理器创建失败：\(status)", level: .error)
            return nil
        }
        #else
        var unmanagedTap: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &unmanagedTap
        )
        guard status == noErr, let tap = unmanagedTap?.takeRetainedValue() else {
            BeansLogger.shared.log("均衡器音频处理器创建失败：\(status)", level: .error)
            return nil
        }
        #endif

        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    private func schedulePersist() {
        pendingPersistWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.persistNow()
        }
        pendingPersistWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    private func flushPendingPersist() {
        guard pendingPersistWorkItem != nil else { return }
        persistNow()
    }

    private func persistNow() {
        pendingPersistWorkItem?.cancel()
        pendingPersistWorkItem = nil
        defaults.set(bandGains, forKey: Self.gainsKey)
        defaults.set(selectedPreset.rawValue, forKey: Self.presetKey)
        if let selectedCustomPresetName {
            defaults.set(selectedCustomPresetName, forKey: Self.customPresetNameKey)
        } else {
            defaults.removeObject(forKey: Self.customPresetNameKey)
        }
        defaults.set(preampGain, forKey: Self.preampKey)
        if let data = try? JSONEncoder().encode(customPresets) {
            defaults.set(data, forKey: Self.customPresetsKey)
        }
    }

    private static func normalizedGains(_ values: [Double]?) -> [Double] {
        let values = values ?? []
        if values.count == 5 {
            // Migrate the original five-band layout to the nearest bands in the
            // new ten-band studio layout without discarding user adjustments.
            let legacyIndexes = [0, 2, 4, 7, 9]
            var migrated = Array(repeating: 0.0, count: bandFrequencies.count)
            for (legacyIndex, newIndex) in legacyIndexes.enumerated() where legacyIndex < values.count {
                migrated[newIndex] = values[legacyIndex]
            }
            return migrated.map(normalizedGain)
        }
        return bandFrequencies.indices.map { index in
            normalizedGain(index < values.count ? values[index] : 0)
        }
    }

    private static func normalizedGain(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let clamped = min(max(value, -maximumGain), maximumGain)
        return (clamped * 2).rounded() / 2
    }

    private static func linearGain(for gain: Double) -> Float {
        Float(pow(10, gain / 20))
    }

    private func notifySettingsChanged() {
        NotificationCenter.default.post(name: Self.settingsDidChange, object: self)
    }

    fileprivate struct EqualizerBandGains {
        var b0: Double = 0
        var b1: Double = 0
        var b2: Double = 0
        var b3: Double = 0
        var b4: Double = 0
        var b5: Double = 0
        var b6: Double = 0
        var b7: Double = 0
        var b8: Double = 0
        var b9: Double = 0

        static let zero = EqualizerBandGains()

        init() {}

        init(_ values: [Double]) {
            b0 = values.count > 0 ? values[0] : 0
            b1 = values.count > 1 ? values[1] : 0
            b2 = values.count > 2 ? values[2] : 0
            b3 = values.count > 3 ? values[3] : 0
            b4 = values.count > 4 ? values[4] : 0
            b5 = values.count > 5 ? values[5] : 0
            b6 = values.count > 6 ? values[6] : 0
            b7 = values.count > 7 ? values[7] : 0
            b8 = values.count > 8 ? values[8] : 0
            b9 = values.count > 9 ? values[9] : 0
        }

        subscript(index: Int) -> Double {
            switch index {
            case 0: return b0
            case 1: return b1
            case 2: return b2
            case 3: return b3
            case 4: return b4
            case 5: return b5
            case 6: return b6
            case 7: return b7
            case 8: return b8
            case 9: return b9
            default: return 0
            }
        }
    }

    fileprivate struct ProcessingSnapshot {
        let generation: UInt64
        let enabled: Bool
        let preampLinear: Float
        let gains: EqualizerBandGains
    }

    /// 实时音频线程非阻塞拉取最新均衡器参数；若主线程正在写入则返回 nil 沿用上次参数。
    fileprivate func tryReadSnapshot(currentGeneration: UInt64) -> ProcessingSnapshot? {
        guard configurationLock.tryLock() else { return nil }
        defer { configurationLock.unlock() }
        if parameterGeneration == currentGeneration {
            return nil
        }
        return ProcessingSnapshot(
            generation: parameterGeneration,
            enabled: processingEnabled,
            preampLinear: processingPreampLinear,
            gains: processingGains
        )
    }

    fileprivate func readSnapshotBlocking() -> ProcessingSnapshot {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        return ProcessingSnapshot(
            generation: parameterGeneration,
            enabled: processingEnabled,
            preampLinear: processingPreampLinear,
            gains: processingGains
        )
    }
}

/// 每个 AVPlayerItem 的 MTAudioProcessingTap 持有独立 DSP 状态，彻底避免切歌时不同音频流互相污染滤波器状态与采样率。
private final class EqualizerTapContext {
    let equalizer: BeansEqualizer
    var sampleRate: Double = 44_100
    var processingFormatIsFloat32 = false
    var appliedGeneration: UInt64 = 0
    var enabled = false
    var preampLinear: Float = 1
    var coefficients: [BiquadCoefficients] = Array(repeating: .identity, count: BeansEqualizer.bandFrequencies.count)
    var filterStates: [BiquadState] = Array(repeating: .zero, count: 8 * BeansEqualizer.bandFrequencies.count)

    private static let maximumChannels = 8

    init(equalizer: BeansEqualizer) {
        self.equalizer = equalizer
    }

    func prepare(with format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate.isFinite ? max(format.mSampleRate, 8_000) : 44_100
        processingFormatIsFloat32 = format.mFormatID == kAudioFormatLinearPCM
            && format.mBitsPerChannel == 32
            && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && (format.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0
        resetFilterStates()
        let snapshot = equalizer.readSnapshotBlocking()
        apply(snapshot)
    }

    func resetFilterStates() {
        for idx in filterStates.indices {
            filterStates[idx] = .zero
        }
    }

    private func apply(_ snapshot: BeansEqualizer.ProcessingSnapshot) {
        appliedGeneration = snapshot.generation
        enabled = snapshot.enabled
        preampLinear = snapshot.preampLinear
        let count = min(coefficients.count, BeansEqualizer.bandFrequencies.count)
        for i in 0..<count {
            coefficients[i] = BiquadCoefficients.peaking(
                frequency: BeansEqualizer.bandFrequencies[i],
                gain: snapshot.gains[i],
                sampleRate: sampleRate
            )
        }
    }

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, resetHistory: Bool) {
        guard frameCount > 0 else { return }
        if resetHistory {
            resetFilterStates()
        }
        if let updated = equalizer.tryReadSnapshot(currentGeneration: appliedGeneration) {
            apply(updated)
        }
        guard enabled, processingFormatIsFloat32 else { return }

        let bandCount = BeansEqualizer.bandFrequencies.count
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        var firstChannelIndex = 0
        for buffer in buffers {
            let channelCount = max(Int(buffer.mNumberChannels), 1)
            defer { firstChannelIndex += channelCount }
            guard let rawData = buffer.mData else { continue }

            let samples = rawData.assumingMemoryBound(to: Float.self)
            let availableFrames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channelCount)
            let framesToProcess = min(frameCount, availableFrames)
            guard framesToProcess > 0 else { continue }

            for channelOffset in 0..<channelCount {
                let channel = firstChannelIndex + channelOffset
                // 超过最大声道数直接直通，避免多个声道复用同一组 IIR 状态
                guard channel < Self.maximumChannels else { continue }
                let stateOffset = channel * bandCount
                for frame in 0..<framesToProcess {
                    let sampleIndex = frame * channelCount + channelOffset
                    var sample = samples[sampleIndex] * preampLinear
                    if !sample.isFinite {
                        sample = 0
                    }
                    for bandIndex in 0..<bandCount {
                        let stateIndex = stateOffset + bandIndex
                        let coefficient = coefficients[bandIndex]
                        var state = filterStates[stateIndex]
                        let filtered = coefficient.b0 * sample + state.z1
                        state.z1 = coefficient.b1 * sample - coefficient.a1 * filtered + state.z2
                        state.z2 = coefficient.b2 * sample - coefficient.a2 * filtered
                        if filtered.isFinite && state.z1.isFinite && state.z2.isFinite {
                            filterStates[stateIndex] = state
                            sample = filtered
                        } else {
                            filterStates[stateIndex] = .zero
                            sample = 0
                        }
                    }
                    samples[sampleIndex] = sample.isFinite ? min(max(sample, -4), 4) : 0
                }
            }
        }
    }
}

private func equalizerTapInit(
    _ tap: MTAudioProcessingTap,
    clientInfo: UnsafeMutableRawPointer?,
    tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
    guard let clientInfo else {
        tapStorageOut.pointee = nil
        return
    }
    let equalizer = Unmanaged<BeansEqualizer>.fromOpaque(clientInfo).takeUnretainedValue()
    let context = EqualizerTapContext(equalizer: equalizer)
    tapStorageOut.pointee = Unmanaged.passRetained(context).toOpaque()
}

private func equalizerTapFinalize(_ tap: MTAudioProcessingTap) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    guard Int(bitPattern: storage) != 0 else { return }
    Unmanaged<EqualizerTapContext>.fromOpaque(storage).release()
}

private func equalizerTapPrepare(
    _ tap: MTAudioProcessingTap,
    maxFrames: CMItemCount,
    processingFormat: UnsafePointer<AudioStreamBasicDescription>
) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    guard Int(bitPattern: storage) != 0 else { return }
    let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
    context.prepare(with: processingFormat.pointee)
}

private func equalizerTapUnprepare(_ tap: MTAudioProcessingTap) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    guard Int(bitPattern: storage) != 0 else { return }
    let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
    context.resetFilterStates()
}

private func equalizerTapProcess(
    _ tap: MTAudioProcessingTap,
    numberFrames: CMItemCount,
    flags: MTAudioProcessingTapFlags,
    bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
    numberFramesOut: UnsafeMutablePointer<CMItemCount>,
    flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
    var sourceFlags = MTAudioProcessingTapFlags()
    var sourceFrames: CMItemCount = 0
    let status = MTAudioProcessingTapGetSourceAudio(
        tap,
        numberFrames,
        bufferListInOut,
        &sourceFlags,
        nil,
        &sourceFrames
    )
    guard status == noErr else {
        numberFramesOut.pointee = 0
        flagsOut.pointee = sourceFlags
        return
    }

    numberFramesOut.pointee = sourceFrames
    flagsOut.pointee = sourceFlags
    let storage = MTAudioProcessingTapGetStorage(tap)
    guard Int(bitPattern: storage) != 0 else { return }
    let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
    let isDiscontinuity = ((flags | sourceFlags) & kMTAudioProcessingTapFlag_StartOfStream) != 0
    context.process(bufferList: bufferListInOut, frameCount: Int(sourceFrames), resetHistory: isDiscontinuity)
}

private struct BiquadCoefficients {
    let b0: Float
    let b1: Float
    let b2: Float
    let a1: Float
    let a2: Float

    static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    static func peaking(frequency: Double, gain: Double, sampleRate: Double) -> BiquadCoefficients {
        guard abs(gain) > 0.001 else { return .identity }
        let clampedFrequency = min(max(frequency, 20), sampleRate * 0.45)
        let amplitude = pow(10, gain / 40)
        let omega = 2 * Double.pi * clampedFrequency / sampleRate
        let alpha = sin(omega) / 2
        let cosine = cos(omega)
        let b0 = 1 + alpha * amplitude
        let b1 = -2 * cosine
        let b2 = 1 - alpha * amplitude
        let a0 = 1 + alpha / amplitude
        let a1 = -2 * cosine
        let a2 = 1 - alpha / amplitude
        return BiquadCoefficients(
            b0: Float(b0 / a0),
            b1: Float(b1 / a0),
            b2: Float(b2 / a0),
            a1: Float(a1 / a0),
            a2: Float(a2 / a0)
        )
    }
}

private struct BiquadState {
    var z1: Float = 0
    var z2: Float = 0

    static let zero = BiquadState()
}
