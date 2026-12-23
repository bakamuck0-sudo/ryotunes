import Accelerate
import AudioToolbox
import AVFoundation
import Darwin
import Foundation
import MediaToolbox

// MARK: - Snapshot

/// Immutable view of the equalizer settings shared with the audio tap.
struct EqualizerSnapshot: Sendable {
    let generation: UInt64
    let settings: EqualizerSettings
    let preampLinear: Float
}

// MARK: - Tap state

/// Lock-protected state shared between `EqualizerController` (main actor) and
/// the realtime `MTAudioProcessingTap` callbacks (render thread).
///
/// Every user edit increments `generation`, so the tap can rebuild its
/// coefficients lazily on the audio thread without reattaching. `settings`
/// stored here is always normalized.
final class EqualizerTapState: @unchecked Sendable {

    private let lock = NSLock()
    private var snapshot: EqualizerSnapshot
    private var generation: UInt64 = 0

    init(settings: EqualizerSettings) {
        self.snapshot = Self.makeSnapshot(settings: settings, generation: 0)
    }

    /// Publishes new settings and bumps the generation.
    func update(with settings: EqualizerSettings) {
        lock.lock()
        generation &+= 1
        snapshot = Self.makeSnapshot(settings: settings, generation: generation)
        lock.unlock()
    }

    /// Reads the current snapshot.
    func current() -> EqualizerSnapshot {
        lock.lock()
        let copy = snapshot
        lock.unlock()
        return copy
    }

    private static func makeSnapshot(
        settings: EqualizerSettings,
        generation: UInt64
    ) -> EqualizerSnapshot {
        let normalized = settings.normalized()
        return EqualizerSnapshot(
            generation: generation,
            settings: normalized,
            preampLinear: Float(EqualizerDSP.linearPreamp(normalized.preamp))
        )
    }
}

// MARK: - Tap context

/// Per-tap state owned by the `MTAudioProcessingTap` storage.
///
/// `prepare`/`unprepare`/`process` run on the render thread and touch only the
/// audio-only fields below; the main actor only writes `EqualizerTapState`.
/// All buffers are allocated in `prepare` and released in `unprepare`/`deinit`
/// so the steady-state process callback performs no allocation.
final class EqualizerTapContext {

    private let state: EqualizerTapState
    private let maxSections = EqualizerSettings.maxBands
    private let scratchCapacity = 4096

    // MARK: Render-thread state

    private var isPrepared = false
    private var supportsFloat32 = false
    private var isNonInterleaved = false
    private var sampleRate: Double = 0
    private var channelCount: Int = 0
    private var setup: vDSP_biquad_Setup?
    private var delays: [UnsafeMutablePointer<Float>] = []
    private var delayCapacity = 0
    private var scratchInput: UnsafeMutablePointer<Float>?
    private var scratchOutput: UnsafeMutablePointer<Float>?
    private var coefficientsBuffer: UnsafeMutablePointer<Double>?
    private var currentGeneration = UInt64.max
    private var currentGain: Float = 1
    private var currentPassthrough = true

    init(state: EqualizerTapState) {
        self.state = state
    }

    deinit {
        releaseAudioResources()
    }

    // MARK: Lifecycle

    func prepare(format: AudioStreamBasicDescription) {
        releaseAudioResources()

        let isLinearPCM = format.mFormatID == kAudioFormatLinearPCM
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isPacked = (format.mFormatFlags & kAudioFormatFlagIsPacked) != 0
        let float32Supported = isLinearPCM
            && isFloat
            && isPacked
            && format.mBitsPerChannel == 32
            && format.mSampleRate > 0
            && format.mChannelsPerFrame > 0

        guard float32Supported else {
            // Unsupported formats pass through untouched.
            isPrepared = true
            supportsFloat32 = false
            return
        }

        sampleRate = format.mSampleRate
        channelCount = Int(format.mChannelsPerFrame)
        isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        delayCapacity = 2 * maxSections + 2
        var passthrough = [Double](repeating: 0, count: maxSections * 5)
        for section in 0..<maxSections {
            passthrough[section * 5] = 1
        }
        guard let createdSetup = passthrough.withUnsafeBufferPointer({ buffer in
            vDSP_biquad_CreateSetup(buffer.baseAddress!, vDSP_Length(maxSections))
        }) else {
            isPrepared = false
            supportsFloat32 = false
            return
        }
        setup = createdSetup

        let bufferChannels = isNonInterleaved ? max(1, channelCount) : 1
        delays = (0..<bufferChannels).map { _ in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: delayCapacity)
            pointer.initialize(repeating: 0, count: delayCapacity)
            return pointer
        }
        let input = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
        input.initialize(repeating: 0, count: scratchCapacity)
        scratchInput = input
        let output = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
        output.initialize(repeating: 0, count: scratchCapacity)
        scratchOutput = output
        let coefficients = UnsafeMutablePointer<Double>.allocate(capacity: maxSections * 5)
        coefficients.initialize(repeating: 0, count: maxSections * 5)
        coefficientsBuffer = coefficients

        currentGeneration = UInt64.max
        currentGain = 1
        currentPassthrough = true
        supportsFloat32 = true
        isPrepared = true
    }

    func unprepare() {
        releaseAudioResources()
    }

    private func releaseAudioResources() {
        if let setup {
            vDSP_biquad_DestroySetup(setup)
            self.setup = nil
        }
        for delay in delays {
            delay.deinitialize(count: delayCapacity)
            delay.deallocate()
        }
        delays.removeAll()
        delayCapacity = 0
        if let scratchInput {
            scratchInput.deinitialize(count: scratchCapacity)
            scratchInput.deallocate()
            self.scratchInput = nil
        }
        if let scratchOutput {
            scratchOutput.deinitialize(count: scratchCapacity)
            scratchOutput.deallocate()
            self.scratchOutput = nil
        }
        if let coefficientsBuffer {
            coefficientsBuffer.deinitialize(count: maxSections * 5)
            coefficientsBuffer.deallocate()
            self.coefficientsBuffer = nil
        }
        isPrepared = false
        supportsFloat32 = false
        isNonInterleaved = false
        sampleRate = 0
        channelCount = 0
        currentGeneration = UInt64.max
        currentGain = 1
        currentPassthrough = true
    }

    // MARK: Processing

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard isPrepared, supportsFloat32, frames > 0, let setup else { return }

        let snapshot = state.current()
        if snapshot.generation != currentGeneration {
            refreshCoefficients(snapshot: snapshot, setup: setup)
        }
        guard !currentPassthrough else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard !buffers.isEmpty, !delays.isEmpty else { return }

        if isNonInterleaved {
            for (index, buffer) in buffers.enumerated() {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                    continue
                }
                let delay = delays[min(index, delays.count - 1)]
                processChannel(
                    source: data,
                    destination: data,
                    stride: 1,
                    frames: frames,
                    delay: delay,
                    setup: setup
                )
            }
        } else {
            guard let buffer = buffers.first,
                  let data = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                return
            }
            let channels = max(1, Int(buffer.mNumberChannels))
            for channel in 0..<channels {
                let delay = delays[min(channel, delays.count - 1)]
                processChannel(
                    source: data + channel,
                    destination: data + channel,
                    stride: channels,
                    frames: frames,
                    delay: delay,
                    setup: setup
                )
            }
        }
    }

    private func refreshCoefficients(snapshot: EqualizerSnapshot, setup: vDSP_biquad_Setup) {
        guard let coefficientsBuffer else { return }
        let settings = snapshot.settings
        let rate = sampleRate > 0 ? sampleRate : EqualizerDSP.referenceSampleRate
        let sections = EqualizerDSP.sections(for: settings, sampleRate: rate)
        let sectionCount = min(sections.count, maxSections)

        for index in 0..<maxSections {
            let offset = index * 5
            if index < sectionCount {
                let coefficients = sections[index]
                coefficientsBuffer[offset] = coefficients.b0
                coefficientsBuffer[offset + 1] = coefficients.b1
                coefficientsBuffer[offset + 2] = coefficients.b2
                coefficientsBuffer[offset + 3] = coefficients.a1
                coefficientsBuffer[offset + 4] = coefficients.a2
            } else {
                coefficientsBuffer[offset] = 1
                coefficientsBuffer[offset + 1] = 0
                coefficientsBuffer[offset + 2] = 0
                coefficientsBuffer[offset + 3] = 0
                coefficientsBuffer[offset + 4] = 0
            }
        }
        vDSP_biquad_SetCoefficientsDouble(
            setup,
            coefficientsBuffer,
            0,
            vDSP_Length(maxSections)
        )
        for delay in delays {
            delay.update(repeating: 0, count: delayCapacity)
        }

        currentGeneration = snapshot.generation
        currentGain = snapshot.preampLinear
        let hasEnabledBands = sectionCount > 0
        currentPassthrough = !settings.enabled
            || (!hasEnabledBands && snapshot.preampLinear == 1)
    }

    private func processChannel(
        source: UnsafePointer<Float>,
        destination: UnsafeMutablePointer<Float>,
        stride: Int,
        frames: Int,
        delay: UnsafeMutablePointer<Float>,
        setup: vDSP_biquad_Setup
    ) {
        guard let scratchInput, let scratchOutput else { return }
        let gain = currentGain
        var offset = 0
        while offset < frames {
            let chunk = min(scratchCapacity, frames - offset)
            if stride == 1 {
                let src = source.advanced(by: offset)
                if gain == 1 {
                    _ = memcpy(scratchInput, src, chunk * MemoryLayout<Float>.size)
                } else {
                    var scalar = gain
                    vDSP_vsmul(src, 1, &scalar, scratchInput, 1, vDSP_Length(chunk))
                }
                vDSP_biquad(
                    setup,
                    delay,
                    scratchInput,
                    1,
                    scratchOutput,
                    1,
                    vDSP_Length(chunk)
                )
                _ = memcpy(
                    destination.advanced(by: offset),
                    scratchOutput,
                    chunk * MemoryLayout<Float>.size
                )
            } else {
                for index in 0..<chunk {
                    scratchInput[index] = source[(offset + index) * stride] * gain
                }
                vDSP_biquad(
                    setup,
                    delay,
                    scratchInput,
                    1,
                    scratchOutput,
                    1,
                    vDSP_Length(chunk)
                )
                for index in 0..<chunk {
                    destination[(offset + index) * stride] = scratchOutput[index]
                }
            }
            offset += chunk
        }
    }
}

// MARK: - EqualizerTap

/// Helpers for attaching an equalizer `MTAudioProcessingTap` to progressive or
/// local `AVPlayerItem`s. HLS items are skipped (they play flat on iOS 17).
enum EqualizerTap {

    // MARK: Eligibility

    /// Whether `url` points at an HLS playlist (`.m3u8`, case-insensitive).
    static func isHLS(url: URL?) -> Bool {
        url?.pathExtension.lowercased() == "m3u8"
    }

    /// Whether the item's asset is an `AVURLAsset` with an `.m3u8` URL.
    /// Assets without a URL are treated as eligible (not HLS).
    static func isHLS(item: AVPlayerItem) -> Bool {
        let url = (item.asset as? AVURLAsset)?.url
        return isHLS(url: url)
    }

    /// Whether the equalizer tap may be attached to `item`.
    static func isEligible(item: AVPlayerItem) -> Bool {
        !isHLS(item: item)
    }

    // MARK: Attaching

    /// Creates and installs a post-effects processing tap on `item`, or
    /// returns immediately for HLS items. Safe to call whenever an item is
    /// created, enqueued or rebuilt; live setting changes need no reattach.
    @MainActor
    static func attach(to item: AVPlayerItem, state: EqualizerTapState) {
        guard isEligible(item: item) else { return }
        let asset = item.asset

        // Prefer the synchronous track lookup: local/progressive assets that
        // have already loaded tracks install the mix immediately.
        if let track = asset.tracks(withMediaType: .audio).first {
            installTap(on: item, track: track, state: state)
            return
        }

        // Otherwise load tracks asynchronously and install when they arrive.
        Task { @MainActor [weak item] in
            guard let item else { return }
            do {
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard let track = tracks.first, item.audioMix == nil else { return }
                installTap(on: item, track: track, state: state)
            } catch {
                // No audio tracks or unreadable asset: leave the item flat.
            }
        }
    }

    @MainActor
    private static func installTap(
        on item: AVPlayerItem,
        track: AVAssetTrack,
        state: EqualizerTapState
    ) {
        guard let tap = makeTap(state: state) else { return }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }

    /// Creates a post-effects tap with the given shared state. The context is
    /// retained as `clientInfo`, handed to tap storage by the init callback and
    /// released by the finalize callback.
    static func makeTap(state: EqualizerTapState) -> MTAudioProcessingTap? {
        let context = EqualizerTapContext(state: state)
        let clientInfo = Unmanaged.passRetained(context).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: initCallback,
            finalize: finalizeCallback,
            prepare: prepareCallback,
            unprepare: unprepareCallback,
            process: processCallback
        )
        var unmanagedTap: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &unmanagedTap
        )
        if status != noErr || unmanagedTap == nil {
            Unmanaged<EqualizerTapContext>.fromOpaque(clientInfo).release()
            return nil
        }
        // Create rule: MTAudioProcessingTapCreate returns a +1 reference.
        return unmanagedTap?.takeRetainedValue()
    }

    // MARK: Callbacks

    private static let initCallback: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
        // Hand the retained context from clientInfo to the tap's storage.
        tapStorageOut.pointee = clientInfo
    }

    private static let finalizeCallback: MTAudioProcessingTapFinalizeCallback = { tap in
        let storage = MTAudioProcessingTapGetStorage(tap)
        Unmanaged<EqualizerTapContext>.fromOpaque(storage).release()
    }

    private static let prepareCallback: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
        let storage = MTAudioProcessingTapGetStorage(tap)
        let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
        context.prepare(format: processingFormat.pointee)
    }

    private static let unprepareCallback: MTAudioProcessingTapUnprepareCallback = { tap in
        let storage = MTAudioProcessingTapGetStorage(tap)
        let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
        context.unprepare()
    }

    private static let processCallback: MTAudioProcessingTapProcessCallback = {
        tap,
        numberFrames,
        _,
        bufferListInOut,
        numberFramesOut,
        flagsOut in
        let status = MTAudioProcessingTapGetSourceAudio(
            tap,
            numberFrames,
            bufferListInOut,
            flagsOut,
            nil,
            numberFramesOut
        )
        guard status == noErr else { return }
        // Only the first `numberFramesOut` frames are valid (the source may
        // return fewer frames than requested); the remainder is left alone.
        let frames = Int(numberFramesOut.pointee)
        guard frames > 0 else { return }
        let storage = MTAudioProcessingTapGetStorage(tap)
        let context = Unmanaged<EqualizerTapContext>.fromOpaque(storage).takeUnretainedValue()
        context.process(bufferList: bufferListInOut, frames: frames)
    }
}
