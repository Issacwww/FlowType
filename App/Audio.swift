import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

struct MicSource: Identifiable, Equatable {
    let id: String
    let name: String
}

// UIDs survive a reconnect. A HAL object ID only identifies this attachment.
struct MicRoute: Equatable {
    let hardwareID: AudioDeviceID
    let source: MicSource

    static func available() -> [MicRoute] {
        let devices = (try? AudioHardwareSystem.shared.devices) ?? []
        return devices.compactMap { device -> MicRoute? in
            guard (try? device.isAlive) == true, (try? device.isHidden) != true,
                  let streams = try? device.inputStreamConfiguration,
                  streams.contains(where: { $0.mNumberChannels > 0 }),
                  let uid = try? device.uid, !uid.isEmpty,
                  let name = try? device.name, !name.isEmpty else { return nil }
            if let owner = try? device.hogModePID, owner > 0 && owner != getpid() { return nil }
            return MicRoute(hardwareID: device.id, source: MicSource(id: uid, name: name))
        }.sorted { $0.source.name.localizedStandardCompare($1.source.name) == .orderedAscending }
    }

    static func choose(_ devices: [MicRoute], uid: String, system: AudioDeviceID?,
                       keep: MicRoute? = nil) -> MicRoute? {
        // Defer a preference change during a take, unless its mic disappeared.
        if let keep, let current = devices.first(where: {
            $0.hardwareID == keep.hardwareID && $0.source.id == keep.source.id
        }) { return current }
        if !uid.isEmpty, let selected = devices.first(where: { $0.source.id == uid }) {
            return selected
        }
        return devices.first { $0.hardwareID == system }
    }
}

// Single producer (HAL) / single consumer (capture queue). Slots are tagged so that
// a late audio callback from a discarded Option chord can never enter another take.
final class MicrophoneRing {
    static let frames = 4096
    private static let slots = 128
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: slots * frames)
    private let sizes = UnsafeMutablePointer<Int>.allocate(capacity: slots)
    private let tags = UnsafeMutablePointer<Int>.allocate(capacity: slots)
    private let head = Atomic(0)
    private let tail = Atomic(0)
    private let generation = Atomic(0)
    private let overflow = Atomic(false)
    // Only the callback timestamp is tracked while disarmed. No idle audio is retained.
    private let lastCallback = Atomic<UInt64>(0)
    private let metering = Atomic(false)
    private let power = Atomic<UInt32>(0)

    func setMetering(_ enabled: Bool) {
        power.store(0, ordering: .relaxed)
        metering.store(enabled, ordering: .relaxed)
    }

    var meter: Float {
        guard metering.load(ordering: .relaxed), live else { return 0 }
        let meanSquare = Float(bitPattern: power.load(ordering: .relaxed))
        return min(1, max(0, (10 * log10(max(1e-10, meanSquare)) + 58) / 46))
    }
    var live: Bool {
        let stamp = lastCallback.load(ordering: .relaxed)
        return stamp > 0 && DispatchTime.now().uptimeNanoseconds &- stamp < 1_000_000_000
    }

    func clearDeviceStatus() {
        power.store(0, ordering: .relaxed)
        lastCallback.store(0, ordering: .relaxed)
    }

    init() {
        samples.initialize(repeating: 0, count: Self.slots * Self.frames)
        sizes.initialize(repeating: 0, count: Self.slots)
        tags.initialize(repeating: 0, count: Self.slots)
    }

    deinit {
        samples.deallocate()
        sizes.deallocate()
        tags.deallocate()
    }

    func arm(_ generation: Int) {
        self.generation.store(generation, ordering: .releasing)
    }

    func armed(_ tag: Int) -> Bool { generation.load(ordering: .acquiring) == tag }

    func disarm(_ value: Int) {
        _ = generation.compareExchange(expected: value, desired: 0, ordering: .acquiringAndReleasing)
    }

    // Render thread. Only atomics and copies, with nothing retained when idle.
    func write(_ source: UnsafePointer<Float>, count: Int, stride: Int) {
        guard count > 0 else { return }
        lastCallback.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
        // The preferences panel gets one scalar, never a copy of the input.
        if metering.load(ordering: .relaxed) {
            var energy: Float = 0
            for i in 0..<count {
                let x = source[i * stride]
                energy += x * x
            }
            power.store((energy / Float(count)).bitPattern, ordering: .relaxed)
        }
        let tag = generation.load(ordering: .acquiring)
        guard tag != 0 else { return }
        var offset = 0
        while offset < count {
            let w = head.load(ordering: .relaxed)
            if w - tail.load(ordering: .acquiring) >= Self.slots {
                overflow.store(true, ordering: .releasing)
                return
            }
            let slot = w % Self.slots
            let length = min(count - offset, Self.frames)
            let dest = samples + slot * Self.frames
            if stride == 1 {
                dest.update(from: source + offset, count: length)
            } else {
                for i in 0..<length { dest[i] = source[(offset + i) * stride] }
            }
            sizes[slot] = length
            tags[slot] = tag
            head.store(w + 1, ordering: .releasing)
            offset += length
        }
    }

    @discardableResult
    func drain(_ generation: Int, _ handle: (UnsafePointer<Float>, Int) -> Void) -> Bool {
        let end = head.load(ordering: .acquiring)
        var r = tail.load(ordering: .relaxed)
        while r < end {
            let slot = r % Self.slots
            if tags[slot] > generation { break }
            let start = samples + slot * Self.frames
            if tags[slot] == generation {
                handle(UnsafePointer(start), sizes[slot])
            }
            start.update(repeating: 0, count: sizes[slot])
            r += 1
            tail.store(r, ordering: .releasing)
        }
        return !overflow.exchange(false, ordering: .acquiringAndReleasing)
    }
}

// Stateful sample-rate conversion. Reusing the converter across cuts preserves
// the fractional sample position and avoids dropped syllables on 44.1 kHz inputs.
final class DictationResampler {
    private let converter: AVAudioConverter
    private let input: AVAudioPCMBuffer
    private let output: AVAudioPCMBuffer

    init?(rate: Double) {
        guard rate >= 8000, rate <= 384000,
              let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let target = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(MicrophoneRing.frames)),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(MicrophoneRing.frames * 2 + 256))
        else { return nil }
        self.converter = converter
        self.input = input
        self.output = output
        converter.primeMethod = .none
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
    }

    func reset() { converter.reset() }

    func convert(_ samples: UnsafePointer<Float>, _ count: Int) -> UnsafeBufferPointer<Float>? {
        input.frameLength = AVAudioFrameCount(count)
        input.floatChannelData![0].update(from: samples, count: count)
        output.frameLength = 0
        var supplied = false
        let status = converter.convert(to: output, error: nil) { [input] _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error else { return nil }
        return UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
    }
}

final class DictationTake {
    let id: UUID
    let generation: Int
    var confirmed = false
    var index = 0
    var lastInput = DispatchTime.now()
    var lastMeter: UInt64 = 0
    private var pcm: [Int16] = []
    private var energy: Float = 0
    private var inFrame = 0
    private var quiet = 0
    private var voiced = false
    private var audible = false
    private var silenceGoal = 0
    private var remaining: Int?
    private(set) var level: Float = 0
    var stopping: Bool { remaining != nil }
    var finished: Bool { remaining == 0 }
    var hasSamples: Bool { audible || index > 0 }
    var canSplit: Bool {
        confirmed && !stopping && voiced && pcm.count >= 88_000 && quiet >= 5_600
    }

    init(_ id: UUID, _ generation: Int) {
        self.id = id
        self.generation = generation
    }

    func stop(silenceMS: Int, tailSeconds: Double) {
        silenceGoal = max(0, silenceMS) * 16
        remaining = Int(max(0, tailSeconds) * 16_000)
        // Do not count a pause from before key-up towards the tail.
        quiet = 0
        inFrame = 0
        energy = 0
    }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        for value in samples {
            if let left = remaining {
                guard left > 0 else { break }
                remaining = left - 1
            }
            let x = value.isFinite ? min(1, max(-1, value)) : 0
            let sample = Int16(x * 32767)
            if abs(sample) >= 12 { audible = true } // Same digital silence floor as /asr.
            pcm.append(sample)
            energy += x * x
            inFrame += 1
            if inFrame == 160 { // 10 ms RMS windows, independent of HAL buffer size.
                let rms = sqrt(energy / 160)
                level = min(1, max(0, (20 * log10(max(rms, 0.00001)) + 55) / 45))
                if rms < 0.005 {
                    quiet += 160
                    if stopping && silenceGoal > 0 && quiet >= silenceGoal { remaining = 0 }
                } else {
                    voiced = true
                    quiet = 0
                }
                energy = 0
                inFrame = 0
            }
        }
    }

    func popWAV(final: Bool) -> Data {
        // A stop immediately following a cut needs only a completion marker.
        let empty = final && index > 0 && !audible
        let bytes = empty ? 0 : pcm.count * 2
        var result = Data(capacity: 44 + bytes)
        func integer<T: FixedWidthInteger>(_ x: T) {
            var n = x.littleEndian
            withUnsafeBytes(of: &n) { result.append(contentsOf: $0) }
        }
        result.append(contentsOf: "RIFF".utf8)
        integer(UInt32(36 + bytes))
        result.append(contentsOf: "WAVEfmt ".utf8)
        integer(UInt32(16))
        integer(UInt16(1))
        integer(UInt16(1))
        integer(UInt32(16_000))
        integer(UInt32(32_000))
        integer(UInt16(2))
        integer(UInt16(16))
        result.append(contentsOf: "data".utf8)
        integer(UInt32(bytes))
        if !empty { pcm.withUnsafeBytes { result.append(contentsOf: $0) } }
        pcm.removeAll(keepingCapacity: true)
        inFrame = 0
        quiet = 0
        energy = 0
        audible = false
        voiced = false
        index += 1
        return result
    }
}

// Own only a mute we actually changed. Do not adjust gain, unmute an already
// muted device, or restore a different default output after a route change.
private final class RecordingMute {
    private var owned: AudioDeviceID?
    private var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    func mute() {
        guard owned == nil else { return }
        var device: AudioDeviceID = kAudioObjectUnknown
        var selector = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &selector,
                                         0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown, isMuted(device) == false else { return }
        var writable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &address, &writable) == noErr,
              writable.boolValue, set(device, 1) else { return }
        owned = device
    }

    func restore() {
        guard let device = owned else { return }
        owned = nil
        _ = set(device, 0)
    }

    private func isMuted(_ device: AudioDeviceID) -> Bool? {
        var flag: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: flag))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &flag) == noErr else { return nil }
        return flag != 0
    }

    private func set(_ device: AudioDeviceID, _ value: UInt32) -> Bool {
        var flag = value
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: flag)), &flag) == noErr
    }
}

// Public methods and callbacks run on the main thread. All AVAudioEngine work,
// mute operations, metering, VAD and encoding run on the capture queue.
final class AudioCapture {
    var onLevel: ((Float) -> Void)?
    var onReady: ((UUID) -> Void)?
    var onReleased: (() -> Void)?
    var onStopped: ((UUID) -> Void)?
    func setMetering(_ enabled: Bool) { ring.setMetering(enabled) }
    var meter: Float { ring.meter }
    var onError: ((String) -> Void)?
    var onSegment: ((UUID, Int, Data, Bool) -> Void)?

    var receiving: Bool { ring.live }
    private var foregroundID: UUID?
    private var generation = 0
    private let ring = MicrophoneRing()
    private let queue = DispatchQueue(label: "FlowType.audio", qos: .userInitiated)
    private let mute = RecordingMute()
    private var take: DictationTake?
    private var engine: AVAudioEngine?
    private var converter: DictationResampler?
    private var observer: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private var closed = false
    private var inputError = L("麦克风不可用，请检查输入设备", "Microphone unavailable. Check your input device.")
    private let inputName = Mutex<String?>(nil)
    private var preferredUID = ""
    private var activeRoute: MicRoute?
    private var routeListeners = [AudioObjectPropertyAddress]()
    private lazy var routeChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        // Core Audio delivers this block on the capture queue.
        self?.reconcileInput()
    }

    static func inputs() -> [MicSource] { MicRoute.available().map(\.source) }
    var activeInputName: String? { inputName.withLock { $0 } }

    func preferInput(_ uid: String) {
        // Applied on the next confirmed take. Never touch HAL when idle.
        queue.async { self.preferredUID = uid }
    }

    private func unwatchInputs() {
        for var address in routeListeners {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                   queue, routeChanged)
        }
        routeListeners.removeAll()
    }

    private func watchInputs() {
        guard routeListeners.isEmpty else { return }
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                   queue, routeChanged) == noErr {
                routeListeners.append(address)
            }
        }
    }

    private func reconcileInput() {
        guard let t = take, !t.stopping, ring.armed(t.generation), !closed else { return }
        ensureRunning(recheck: true)
    }

    // Only a confirmed toggle/hold or an explicit menu action may open input.
    // The generation check invalidates a queued start immediately on cancellation.
    func begin(_ id: UUID, mute: Bool) {
        foregroundID = id
        generation += 1
        let tag = generation
        ring.arm(tag)
        queue.async {
            guard !self.closed, self.ring.armed(tag) else { return }
            if let prior = self.take { self.release(prior) }
            let t = DictationTake(id, tag)
            t.confirmed = true
            self.take = t
            self.ensureRunning()
            guard self.take === t else { return }
            guard self.ring.armed(tag) else { self.release(t); return }
            guard self.engine != nil else { self.complete(t); return }
            if mute { self.mute.mute() }
            t.lastInput = .now()
            self.schedulePoll()
        }
    }

    // When both options are enabled, give the start tone time to finish.
    // The session guard prevents muting after a fast stop or cancellation.
    func muteAfterCue(_ id: UUID, delay: Double) {
        queue.asyncAfter(deadline: .now() + delay) {
            guard let t = self.take, t.id == id, t.confirmed, !t.stopping, !self.closed else { return }
            self.mute.mute()
        }
    }

    func finish(_ id: UUID, silenceMS: Int, tailSeconds: Double) {
        let tail = tailSeconds.isFinite ? min(60, max(0, tailSeconds)) : 0.3
        let deadline = DispatchTime.now() + tail
        queue.async {
            guard let t = self.take, t.id == id, t.confirmed, !t.stopping else { return }
            self.drain(t)
            guard self.take === t else { return }
            t.stop(silenceMS: min(60_000, max(0, silenceMS)), tailSeconds: tail)
            if t.finished || DispatchTime.now() >= deadline {
                self.complete(t)
                return
            }
            // Hard wall-clock deadline, including unplugged or stalled microphones.
            self.queue.asyncAfter(deadline: deadline) { [weak self, weak t] in
                guard let self, let t, self.take === t else { return }
                self.drain(t)
                if self.take === t { self.complete(t) }
            }
        }
    }

    func cancel(_ id: UUID) {
        guard foregroundID == id else { return }
        foregroundID = nil
        ring.disarm(generation)
        queue.async {
            guard let t = self.take, t.id == id else { return }
            self.release(t)
        }
    }

    func shutdown() {
        foregroundID = nil
        ring.arm(0)
        queue.sync {
            closed = true
            if let t = take { release(t) }
        }
    }

    private func schedulePoll() {
        guard let t = take, !closed else { return }
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.setEventHandler { [weak self, weak t] in
            guard let self, let t, self.take === t else { return }
            self.poll(t)
        }
        clock.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer = clock
        clock.resume()
    }

    private func poll(_ t: DictationTake) {
        guard !closed, ring.armed(t.generation) else { return }
        drain(t)
        guard take === t else { return }
        if t.finished {
            complete(t)
        } else if t.confirmed && DispatchTime.now() > t.lastInput + 1.5 {
            inputError = L("麦克风无响应，请检查输入设备", "No response from the microphone.")
            complete(t)
        }
    }

    private func drain(_ t: DictationTake) {
        guard let converter else { return }
        var failed = false
        let intact = ring.drain(t.generation) { source, count in
            guard !t.finished else { return }
            guard let samples = converter.convert(source, count) else {
                failed = true
                return
            }
            t.append(samples)
            let now = DispatchTime.now()
            t.lastInput = now
            if t.canSplit { send(t, final: false) }
            if t.confirmed && now.uptimeNanoseconds - t.lastMeter >= 25_000_000 {
                let first = t.lastMeter == 0
                t.lastMeter = now.uptimeNanoseconds
                let level = t.level, id = t.id
                DispatchQueue.main.async {
                    guard self.foregroundID == id else { return }
                    if first { self.onReady?(id) }
                    self.onLevel?(level)
                }
            }
        }
        if (failed || !intact) && t.confirmed {
            inputError = failed ? L("麦克风音频转换失败", "Microphone audio conversion failed.") : L("音频缓冲已满", "Audio buffer full.")
            complete(t)
        }
    }

    private func complete(_ t: DictationTake) {
        guard take === t else { return }
        let failedInput = engine == nil || t.lastMeter == 0
        release(t)
        if t.confirmed && t.stopping {
            let id = t.id
            DispatchQueue.main.async {
                guard self.foregroundID == id else { return }
                self.onStopped?(id)
            }
        }
        if t.hasSamples {
            send(t, final: true)
        } else {
            let message = failedInput ? inputError : L("没有检测到声音", "No audio detected.")
            DispatchQueue.main.async {
                guard self.foregroundID == t.id else { return }
                self.foregroundID = nil
                self.onError?(message)
            }
        }
    }

    private func release(_ t: DictationTake) {
        guard take === t else { return }
        // Invalidate the take first. Already enqueued route/configuration
        // notifications cannot reopen input or recursively finalize a take.
        take = nil
        ring.disarm(t.generation)
        timer?.cancel()
        timer = nil
        unwatchInputs()
        stopEngine()
        ring.drain(t.generation) { _, _ in }
        mute.restore()
        DispatchQueue.main.async { [weak self] in self?.onReleased?() }
    }

    private func send(_ t: DictationTake, final: Bool) {
        let id = t.id, index = t.index, wav = t.popWAV(final: final)
        DispatchQueue.main.async {
            guard self.foregroundID == id else { return }
            if final { self.foregroundID = nil }
            self.onSegment?(id, index, wav, final)
        }
    }

    private func ensureRunning(recheck: Bool = false) {
        guard let t = take, !closed, !t.stopping, ring.armed(t.generation) else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            stopEngine()
            inputError = L("请在「系统设置 → 隐私与安全性 → 麦克风」中允许 FlowType", "Allow microphone access in System Settings.")
            return
        }
        let running = engine?.isRunning == true
        if running && !recheck { return }
        watchInputs()
        let devices = MicRoute.available()
        let system = (try? AudioHardwareSystem.shared.defaultInputDevice)?.id
        let selected = MicRoute.choose(devices, uid: preferredUID, system: system,
                                       keep: running && take != nil ? activeRoute : nil)
        if running, let selected, let engine, selected == activeRoute,
           currentDevice(engine.inputNode) == selected.hardwareID { return }
        stopEngine()
        guard take === t, ring.armed(t.generation) else { return }
        inputError = L("麦克风不可用，请检查输入设备", "Microphone unavailable. Check your input device.")
        // Never set the system's default input. A disappearing device, a busy
        // driver or an unsupported format must leave the default route usable.
        if let selected, selected.source.id == preferredUID {
            if startEngine(pin: selected.hardwareID, devices: devices) { return }
        }
        if system != nil { _ = startEngine(pin: nil, devices: devices) }
    }

    private func currentDevice(_ input: AVAudioInputNode) -> AudioDeviceID? {
        var actual = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: actual))
        guard let unit = input.audioUnit,
              AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                   0, &actual, &size) == noErr, actual != kAudioObjectUnknown else { return nil }
        return actual
    }

    private func startEngine(pin: AudioDeviceID?, devices: [MicRoute]) -> Bool {
        guard let t = take, ring.armed(t.generation) else { return false }
        let next = AVAudioEngine()
        let input = next.inputNode
        let deviceSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        if var device = pin {
            guard let unit = input.audioUnit,
                  AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                       0, &device, deviceSize) == noErr else { return false }
        }
        // Build both the sink and the converter from the newly selected device.
        // Using a cached default-device format here can trigger an engine assertion.
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.channelCount > 0, let converter = DictationResampler(rate: hardware.sampleRate),
              let format = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate,
                                         channels: hardware.channelCount) else { return false }
        let node = AVAudioSinkNode { [ring] _, frameCount, list in
            let buffer = list.pointee.mBuffers
            if let data = buffer.mData, buffer.mNumberChannels > 0 {
                let stride = Int(buffer.mNumberChannels)
                let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / stride
                ring.write(data.assumingMemoryBound(to: Float.self),
                           count: min(available, Int(frameCount)), stride: stride)
            }
            return noErr
        }
        next.attach(node)
        next.connect(input, to: node, format: format)
        next.prepare()
        guard ring.armed(t.generation) else { return false }
        do {
            try next.start()
        } catch {
            inputError = L("麦克风启动失败，\(error.localizedDescription)", "Couldn’t start the microphone. \(error.localizedDescription)")
            return false
        }
        let actual = currentDevice(input)
        if let pin, actual != pin {
            next.stop()
            return false
        }
        activeRoute = devices.first { $0.hardwareID == actual }
        inputName.withLock { $0 = activeRoute?.source.name }
        engine = next
        self.converter = converter
        take?.lastInput = .now()
        let identity = ObjectIdentifier(next)
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: next, queue: nil
        ) { [weak self] _ in
            self?.rebuild(identity)
        }
        return true
    }

    private func rebuild(_ identity: ObjectIdentifier) {
        // Never tear down the engine synchronously from Core Audio's notification.
        queue.async {
            guard let current = self.engine, ObjectIdentifier(current) == identity else { return }
            guard let t = self.take, !t.stopping, self.ring.armed(t.generation) else { return }
            self.stopEngine()
            self.ensureRunning()
        }
    }

    private func stopEngine() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        // Drain the stopped producer using its own sample rate before replacing it.
        if let t = take { drain(t) }
        ring.clearDeviceStatus()
        engine = nil
        converter = nil
        activeRoute = nil
        inputName.withLock { $0 = nil }
    }
}
