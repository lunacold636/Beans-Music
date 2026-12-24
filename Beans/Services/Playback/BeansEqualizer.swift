import Accelerate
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
    private var processingPreampLinear: Double = 1
    private var parameterGeneration: UInt64 = 1
    private var pendingPersistWorkItem: DispatchWorkItem?
    private var lifecycleObservers: [NSObjectProtocol] = []

    private static let enabledKey = AppSettings.Key.equalizerEnabled
    private static let gainsKey = AppSettings.Key.equalizerBandGains
    private static let presetKey = AppSettings.Key.equalizerPreset
    private static let customPresetNameKey = AppSettings.Key.equalizerCustomPresetName
    private static let customPresetsKey = AppSettings.Key.equalizerCustomPresets
    private static let preampKey = AppSettings.Key.equalizerPreampGain

    private init() {
        let loaded = Self.readStoredState(from: UserDefaults.standard)
        isEnabled = loaded.enabled
        bandGains = loaded.gains
        selectedPreset = loaded.preset
        selectedCustomPresetName = loaded.customPresetName
        preampGain = loaded.preamp
        customPresets = loaded.customPresets
        processingEnabled = loaded.enabled
        processingGains = EqualizerBandGains(loaded.gains)
        processingPreampLinear = Self.linearGain(for: loaded.preamp)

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

    private static func readStoredState(from defaults: UserDefaults) -> (
        enabled: Bool,
        gains: [Double],
        preset: BeansEqualizerPreset,
        customPresetName: String?,
        preamp: Double,
        customPresets: [BeansEqualizerCustomPreset]
    ) {
        let storedGains = defaults.array(forKey: gainsKey)?
            .compactMap { ($0 as? NSNumber)?.doubleValue }
        let normalizedGains = normalizedGains(storedGains)
        let storedPreset = defaults.string(forKey: presetKey)
            .flatMap(BeansEqualizerPreset.init(rawValue:)) ?? .flat
        let storedCustomPresets = defaults.data(forKey: customPresetsKey)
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
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? false
        let rawCustomName = defaults.string(forKey: customPresetNameKey)
        let customName = (rawCustomName?.isEmpty == false) ? rawCustomName : nil
        let preamp = normalizedGain((defaults.object(forKey: preampKey) as? NSNumber)?.doubleValue ?? 0)
        return (enabled, normalizedGains, storedPreset, customName, preamp, normalizedCustomPresets)
    }

    /// 备份恢复后重新从 UserDefaults 加载均衡器内存状态并实时同步给音频处理线程。
    func reloadFromDefaults() {
        pendingPersistWorkItem?.cancel()
        pendingPersistWorkItem = nil
        let previousEnabled = isEnabled
        let loaded = Self.readStoredState(from: defaults)
        isEnabled = loaded.enabled
        bandGains = loaded.gains
        selectedPreset = loaded.preset
        selectedCustomPresetName = loaded.customPresetName
        preampGain = loaded.preamp
        customPresets = loaded.customPresets

        let packedGains = EqualizerBandGains(loaded.gains)
        let linearPreamp = Self.linearGain(for: loaded.preamp)
        configurationLock.lock()
        processingEnabled = loaded.enabled
        processingGains = packedGains
        processingPreampLinear = linearPreamp
        parameterGeneration &+= 1
        configurationLock.unlock()

        if previousEnabled != loaded.enabled {
            NotificationCenter.default.post(name: Self.enabledDidChange, object: self)
        }
        notifySettingsChanged()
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
        if preset == .flat {
            preampGain = 0
        }
        let packedGains = EqualizerBandGains(normalized)
        let linearPreamp = Self.linearGain(for: preampGain)
        configurationLock.lock()
        processingGains = packedGains
        processingPreampLinear = linearPreamp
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
        preampGain = 0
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

    private static func linearGain(for gain: Double) -> Double {
        pow(10, gain / 20)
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
        let preampLinear: Double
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

/// 每个 AVPlayerItem 的 MTAudioProcessingTap 持有独立 64 位双精度 Accelerate `vDSP_biquadmD` 状态与预分配原始内存块：
/// - 实时渲染线程零堆分配、零 Swift Array COW/边界检查开销；
/// - 64 位双精度系数与状态彻底消除 Hi-Res (96/192 kHz) 下 31/62 Hz 低频极点量化噪声；
/// - 参数变化走 `vDSP_biquadm_SetTargetsDoubleD` 采样级平滑过渡，拖动滑块无拉链爆音；
/// - 输出端采用 -0.45 dBFS 透明软膝盖限幅，防止正增益预设触发 0 dBFS 硬削波破音。
private final class EqualizerTapContext {
    private static let bandCount = BeansEqualizer.bandFrequencies.count
    private static let maximumChannels = 8
    private static let scratchChunkFrames = 2048
    private static let softKneeThreshold: Double = 0.95
    private static let softKneeHeadroom: Double = 0.05

    let equalizer: BeansEqualizer
    private var sampleRate: Double = 44_100
    private var processingFormatIsFloat32 = false
    private var activeChannels = 2
    private var appliedGeneration: UInt64 = 0
    private var enabled = false
    private var currentPreampLinear: Double = 1
    private var targetPreampLinear: Double = 1

    private var biquadSetup: vDSP_biquadm_SetupD?
    private let coeffsBuffer: UnsafeMutablePointer<Double>
    private let scratchBuffer: UnsafeMutablePointer<Double>
    private let inChannelPtrs: UnsafeMutablePointer<UnsafePointer<Double>>
    private let outChannelPtrs: UnsafeMutablePointer<UnsafeMutablePointer<Double>>

    init(equalizer: BeansEqualizer) {
        self.equalizer = equalizer
        let coeffCount = 5 * Self.bandCount * Self.maximumChannels
        coeffsBuffer = .allocate(capacity: coeffCount)
        coeffsBuffer.initialize(repeating: 0, count: coeffCount)

        let scratchCount = Self.maximumChannels * Self.scratchChunkFrames
        scratchBuffer = .allocate(capacity: scratchCount)
        scratchBuffer.initialize(repeating: 0, count: scratchCount)

        let dummyConstPtr = UnsafePointer<Double>(scratchBuffer)
        let dummyMutPtr = scratchBuffer
        inChannelPtrs = .allocate(capacity: Self.maximumChannels)
        inChannelPtrs.initialize(repeating: dummyConstPtr, count: Self.maximumChannels)

        outChannelPtrs = .allocate(capacity: Self.maximumChannels)
        outChannelPtrs.initialize(repeating: dummyMutPtr, count: Self.maximumChannels)

        for ch in 0..<Self.maximumChannels {
            let ptr = scratchBuffer.advanced(by: ch * Self.scratchChunkFrames)
            inChannelPtrs[ch] = UnsafePointer(ptr)
            outChannelPtrs[ch] = ptr
        }
    }

    deinit {
        if let biquadSetup {
            vDSP_biquadm_DestroySetupD(biquadSetup)
        }
        let coeffCount = 5 * Self.bandCount * Self.maximumChannels
        coeffsBuffer.deinitialize(count: coeffCount)
        coeffsBuffer.deallocate()

        let scratchCount = Self.maximumChannels * Self.scratchChunkFrames
        scratchBuffer.deinitialize(count: scratchCount)
        scratchBuffer.deallocate()

        inChannelPtrs.deinitialize(count: Self.maximumChannels)
        inChannelPtrs.deallocate()

        outChannelPtrs.deinitialize(count: Self.maximumChannels)
        outChannelPtrs.deallocate()
    }

    func prepare(with format: AudioStreamBasicDescription) {
        sampleRate = format.mSampleRate.isFinite ? max(format.mSampleRate, 8_000) : 44_100
        processingFormatIsFloat32 = format.mFormatID == kAudioFormatLinearPCM
            && format.mBitsPerChannel == 32
            && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && (format.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0
        activeChannels = min(max(Int(format.mChannelsPerFrame), 1), Self.maximumChannels)

        if let existing = biquadSetup {
            vDSP_biquadm_DestroySetupD(existing)
            biquadSetup = nil
        }

        let snapshot = equalizer.readSnapshotBlocking()
        fillCoefficientsBuffer(gains: snapshot.gains, channels: activeChannels)
        biquadSetup = vDSP_biquadm_CreateSetupD(
            coeffsBuffer,
            vDSP_Length(Self.bandCount),
            vDSP_Length(activeChannels)
        )
        appliedGeneration = snapshot.generation
        enabled = snapshot.enabled
        currentPreampLinear = snapshot.preampLinear
        targetPreampLinear = snapshot.preampLinear
    }

    func resetFilterStates() {
        if let biquadSetup {
            vDSP_biquadm_ResetStateD(biquadSetup)
        }
        currentPreampLinear = targetPreampLinear
    }

    private func fillCoefficientsBuffer(gains: BeansEqualizer.EqualizerBandGains, channels: Int) {
        for sec in 0..<Self.bandCount {
            let c = BiquadCoefficients.peaking(
                frequency: BeansEqualizer.bandFrequencies[sec],
                gain: gains[sec],
                sampleRate: sampleRate
            )
            // vDSP_biquadmD 系数布局为 section-major：((sec * channels + ch) * 5) + [b0, b1, b2, a1, a2]
            for ch in 0..<channels {
                let base = (sec * channels + ch) * 5
                coeffsBuffer[base + 0] = c.b0
                coeffsBuffer[base + 1] = c.b1
                coeffsBuffer[base + 2] = c.b2
                coeffsBuffer[base + 3] = c.a1
                coeffsBuffer[base + 4] = c.a2
            }
        }
    }

    private func apply(_ snapshot: BeansEqualizer.ProcessingSnapshot, smooth: Bool) {
        let wasEnabled = enabled
        appliedGeneration = snapshot.generation
        enabled = snapshot.enabled
        targetPreampLinear = snapshot.preampLinear
        if !wasEnabled {
            currentPreampLinear = snapshot.preampLinear
        }
        guard let biquadSetup else { return }
        fillCoefficientsBuffer(gains: snapshot.gains, channels: activeChannels)
        if smooth && wasEnabled && snapshot.enabled {
            vDSP_biquadm_SetTargetsDoubleD(
                biquadSetup,
                coeffsBuffer,
                0.985,
                1e-5,
                0,
                0,
                vDSP_Length(Self.bandCount),
                vDSP_Length(activeChannels)
            )
        } else {
            if !wasEnabled && snapshot.enabled {
                vDSP_biquadm_ResetStateD(biquadSetup)
            }
            vDSP_biquadm_SetCoefficientsDoubleD(
                biquadSetup,
                coeffsBuffer,
                0,
                0,
                vDSP_Length(Self.bandCount),
                vDSP_Length(activeChannels)
            )
        }
    }

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, resetHistory: Bool) {
        guard frameCount > 0 else { return }
        if resetHistory {
            resetFilterStates()
        }
        if let updated = equalizer.tryReadSnapshot(currentGeneration: appliedGeneration) {
            apply(updated, smooth: !resetHistory)
        }
        guard enabled, processingFormatIsFloat32, let biquadSetup else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        // 先校验本次可用总帧数与声道映射（兼容 interleaved 单 buffer 与 non-interleaved 多 buffer）
        var totalBufferChannels = 0
        var effectiveFrames = frameCount
        for buffer in buffers {
            let chCount = max(Int(buffer.mNumberChannels), 1)
            guard buffer.mData != nil else { continue }
            let avail = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * chCount)
            effectiveFrames = min(effectiveFrames, avail)
            totalBufferChannels += chCount
        }
        guard effectiveFrames > 0, totalBufferChannels > 0 else { return }
        let channelsToFilter = min(totalBufferChannels, activeChannels)
        guard channelsToFilter > 0 else { return }

        var frameOffset = 0
        while frameOffset < effectiveFrames {
            let chunkFrames = min(Self.scratchChunkFrames, effectiveFrames - frameOffset)

            // 1) 将各声道 Float 采样解交织转换为 Double 写入 scratchBuffer，同时对前级增益做无爆音线性斜坡平滑
            let startGain = currentPreampLinear
            let endGain = targetPreampLinear
            let needsGainRamp = abs(endGain - startGain) > 1e-6
            let rampFrames = min(chunkFrames, 128)
            let gainStep = needsGainRamp ? (endGain - startGain) / Double(max(rampFrames, 1)) : 0

            var globalChannel = 0
            for buffer in buffers {
                let bufChannels = max(Int(buffer.mNumberChannels), 1)
                defer { globalChannel += bufChannels }
                guard let rawData = buffer.mData else { continue }
                let samples = rawData.assumingMemoryBound(to: Float.self)

                for chOffset in 0..<bufChannels {
                    let channel = globalChannel + chOffset
                    guard channel < channelsToFilter else { continue }
                    let dst = outChannelPtrs[channel]
                    let src = samples.advanced(by: frameOffset * bufChannels + chOffset)
                    vDSP_vspdp(src, vDSP_Stride(bufChannels), dst, 1, vDSP_Length(chunkFrames))

                    if needsGainRamp {
                        var g = startGain
                        for i in 0..<rampFrames {
                            let s = dst[i]
                            dst[i] = s.isFinite ? (s * g) : 0
                            g += gainStep
                        }
                        if rampFrames < chunkFrames {
                            var steady = endGain
                            let tailPtr = dst.advanced(by: rampFrames)
                            let tailCount = chunkFrames - rampFrames
                            vDSP_vsmulD(tailPtr, 1, &steady, tailPtr, 1, vDSP_Length(tailCount))
                            for i in rampFrames..<chunkFrames where !dst[i].isFinite {
                                dst[i] = 0
                            }
                        }
                    } else if abs(endGain - 1.0) > 1e-6 {
                        var steady = endGain
                        vDSP_vsmulD(dst, 1, &steady, dst, 1, vDSP_Length(chunkFrames))
                        for i in 0..<chunkFrames where !dst[i].isFinite {
                            dst[i] = 0
                        }
                    } else {
                        for i in 0..<chunkFrames where !dst[i].isFinite {
                            dst[i] = 0
                        }
                    }
                }
            }
            if needsGainRamp {
                currentPreampLinear = endGain
            }

            // 2) 若实际音频流声道数少于 setup 初始化声道数，其余空槽清零保持安全
            if channelsToFilter < activeChannels {
                for ch in channelsToFilter..<activeChannels {
                    vDSP_vclrD(outChannelPtrs[ch], 1, vDSP_Length(chunkFrames))
                }
            }

            // 3) 64 位双精度 SIMD 级联 10 段参量滤波
            vDSP_biquadmD(
                biquadSetup,
                inChannelPtrs,
                1,
                outChannelPtrs,
                1,
                vDSP_Length(chunkFrames)
            )

            // 4) 软膝盖防削波限幅并写回原 AudioBufferList（低于 -0.45 dBFS 完全线性无损直通，高于时平滑渐近 ±1.0）
            var encounteredNonFinite = false
            globalChannel = 0
            for buffer in buffers {
                let bufChannels = max(Int(buffer.mNumberChannels), 1)
                defer { globalChannel += bufChannels }
                guard let rawData = buffer.mData else { continue }
                let samples = rawData.assumingMemoryBound(to: Float.self)

                for chOffset in 0..<bufChannels {
                    let channel = globalChannel + chOffset
                    guard channel < channelsToFilter else { continue }
                    let src = outChannelPtrs[channel]
                    let dstBase = frameOffset * bufChannels + chOffset
                    for i in 0..<chunkFrames {
                        let y = src[i]
                        let outSample: Float
                        if !y.isFinite {
                            encounteredNonFinite = true
                            outSample = 0
                        } else {
                            let absY = abs(y)
                            if absY <= Self.softKneeThreshold {
                                outSample = Float(y)
                            } else {
                                let excess = (absY - Self.softKneeThreshold) / Self.softKneeHeadroom
                                let limited = Self.softKneeThreshold + Self.softKneeHeadroom * tanh(excess)
                                outSample = Float(y >= 0 ? limited : -limited)
                            }
                        }
                        samples[dstBase + i * bufChannels] = outSample
                    }
                }
            }
            if encounteredNonFinite {
                vDSP_biquadm_ResetStateD(biquadSetup)
            }

            frameOffset += chunkFrames
        }
    }
}

private func equalizerTapInit(
    _ tap: MTAudioProcessingTap,
    clientInfo: UnsafeMutableRawPointer?,
    tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
    precondition(clientInfo != nil, "BeansEqualizer clientInfo must be non-nil")
    let equalizer = Unmanaged<BeansEqualizer>.fromOpaque(clientInfo!).takeUnretainedValue()
    let context = EqualizerTapContext(equalizer: equalizer)
    tapStorageOut.pointee = Unmanaged.passRetained(context).toOpaque()
}

private func equalizerTapFinalize(_ tap: MTAudioProcessingTap) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    Unmanaged<EqualizerTapContext>.fromOpaque(storage).release()
}

private func equalizerTapPrepare(
    _ tap: MTAudioProcessingTap,
    maxFrames: CMItemCount,
    processingFormat: UnsafePointer<AudioStreamBasicDescription>
) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
    context.prepare(with: processingFormat.pointee)
}

private func equalizerTapUnprepare(_ tap: MTAudioProcessingTap) {
    let storage = MTAudioProcessingTapGetStorage(tap)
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
    let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
    let isDiscontinuity = ((flags | sourceFlags) & kMTAudioProcessingTapFlag_StartOfStream) != 0
    context.process(bufferList: bufferListInOut, frameCount: Int(sourceFrames), resetHistory: isDiscontinuity)
}

private struct BiquadCoefficients {
    let b0: Double
    let b1: Double
    let b2: Double
    let a1: Double
    let a2: Double

    static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// 标准倍频程（1-octave, Q = √2）RBJ Audio EQ Cookbook Peaking 滤波器双精度系数。
    static func peaking(frequency: Double, gain: Double, sampleRate: Double) -> BiquadCoefficients {
        guard abs(gain) > 0.001 else { return .identity }
        let clampedFrequency = min(max(frequency, 20), sampleRate * 0.45)
        let amplitude = pow(10, gain / 40)
        let omega = 2 * Double.pi * clampedFrequency / sampleRate
        let q = 2.0.squareRoot()
        let alpha = sin(omega) / (2 * q)
        let cosine = cos(omega)
        let b0 = 1 + alpha * amplitude
        let b1 = -2 * cosine
        let b2 = 1 - alpha * amplitude
        let a0 = 1 + alpha / amplitude
        let a1 = -2 * cosine
        let a2 = 1 - alpha / amplitude
        return BiquadCoefficients(
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0
        )
    }
}
