import AudioToolbox
import AVFoundation
import CoreMedia
import MediaToolbox

/// "Pulse with the music" (the desktop's `reactive_bg`): how loud the song playing is, for the
/// animated backdrop to swell with. Measured as the desktop's `Meter` does (src/audio.rs): the
/// RMS of every 2048 samples (all channels, ~21 ms of stereo at 48 kHz), smoothed fast up
/// (0.6 of the way) and slowly down (0.08), like a VU meter, 0...1.
///
/// The measuring runs in an `MTAudioProcessingTap` on the player item's audio track (see
/// `PulseTap`), on Core Audio's realtime thread: no allocation, no locks, no logging there.
/// It shares a few word-sized cells with the main thread (written there with plain stores,
/// read here with plain loads), which never move or go away. Nothing is published: the
/// backdrop reads `level()` as it draws a frame, which it only does while it is on screen and
/// the music plays. With no tap (an HLS stream whose audio can't be tapped, no audio track,
/// the setting off) the level stays 0 and the backdrop looks as it always did.
final class PulseMeter {
    static let shared = PulseMeter()

    /// The smoothed level of the tap that is `active`, 0...1 (audio thread writes).
    fileprivate let levelCell: UnsafeMutablePointer<Float>
    /// The tap whose level counts (main thread writes; 0: none).
    fileprivate let activeCell: UnsafeMutablePointer<Int32>
    /// The tap that has measured something above silence (audio thread writes, once per tap).
    fileprivate let heardCell: UnsafeMutablePointer<Int32>
    /// How many times the active tap was called (audio thread writes), for the log.
    fileprivate let callsCell: UnsafeMutablePointer<Int32>
    /// The active tap's audio format: 1 measurable (32-bit float), -1 not, 0 not told yet.
    fileprivate let formatCell: UnsafeMutablePointer<Int32>

    /// Main thread only.
    private var lastID: Int32 = 0

    private init() {
        levelCell = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        levelCell.initialize(to: 0)
        activeCell = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        activeCell.initialize(to: 0)
        heardCell = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        heardCell.initialize(to: 0)
        callsCell = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        callsCell.initialize(to: 0)
        formatCell = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        formatCell.initialize(to: 0)
    }

    /// The level now, 0...1; 0 with no tap measuring. Main thread.
    func level() -> Float {
        guard activeCell.pointee != 0 else { return 0 }
        let v: Float = levelCell.pointee
        guard v.isFinite else { return 0 }
        return min(1, max(0, v))
    }

    /// A new tap for the item now in the player: the one before it no longer counts. Returns
    /// the new tap's id. Main thread.
    func begin() -> Int32 {
        lastID = lastID == Int32.max ? 1 : lastID + 1
        activeCell.pointee = lastID
        callsCell.pointee = 0
        formatCell.pointee = 0
        levelCell.pointee = 0
        return lastID
    }

    /// No tap counts (a new item, before its own is on): the level is 0. Main thread.
    func stop() {
        activeCell.pointee = 0
        levelCell.pointee = 0
    }

    /// Whether tap `id` is still the one that counts. Main thread.
    func isActive(_ id: Int32) -> Bool { id != 0 && activeCell.pointee == id }

    /// The level, once tap `id` has measured sound; nil before. Main thread.
    func heard(_ id: Int32) -> Float? {
        guard isActive(id), heardCell.pointee == id else { return nil }
        return levelCell.pointee
    }

    /// For the log, when tap `id` never measured anything: was it called at all, and in
    /// what format. Main thread.
    func diagnosis(_ id: Int32) -> String {
        guard isActive(id) else { return "replaced" }
        let calls: Int32 = callsCell.pointee
        let format: Int32 = formatCell.pointee
        let kind: String = format > 0 ? "float" : (format < 0 ? "unsupported format" : "never prepared")
        return "tap called \(calls)x, \(kind)"
    }
}

/// Makes the audio mix that puts the measuring tap on an item's audio track.
enum PulseTap {
    /// An audio mix measuring `track` for tap `id`; nil if the tap couldn't be made.
    static func audioMix(for track: AVAssetTrack, id: Int32) -> AVAudioMix? {
        let meter = PulseMeter.shared
        let state = UnsafeMutablePointer<PulseTapState>.allocate(capacity: 1)
        state.initialize(to: PulseTapState(
            id: id, level: meter.levelCell, active: meter.activeCell, heard: meter.heardCell,
            calls: meter.callsCell, format: meter.formatCell,
            usable: false, acc: 0, count: 0, smooth: 0
        ))
        // `state` becomes the tap's storage (`pulseTapInit`) and is freed with the tap
        // (`pulseTapFinalize`).
        var callbacks = MTAudioProcessingTapCallbacks(
            version: Int32(kMTAudioProcessingTapCallbacksVersion_0),
            clientInfo: UnsafeMutableRawPointer(state),
            init: pulseTapInit,
            finalize: pulseTapFinalize,
            prepare: pulseTapPrepare,
            unprepare: pulseTapUnprepare,
            process: pulseTapProcess
        )
        var tapRef: Unmanaged<MTAudioProcessingTap>?
        let status: OSStatus = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks,
            MTAudioProcessingTapCreationFlags(kMTAudioProcessingTapCreationFlag_PreEffects), &tapRef
        )
        // On failure `state` is left as it is (a few bytes): whether the tap's init already
        // took it, to be freed by its finalize, can't be told from here.
        guard status == 0, let tapRef else { return nil }
        let tap = tapRef.takeRetainedValue()
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}

/// One tap's own state: set up on the main thread, then used by the tap's thread only.
private struct PulseTapState {
    var id: Int32
    var level: UnsafeMutablePointer<Float>
    var active: UnsafeMutablePointer<Int32>
    var heard: UnsafeMutablePointer<Int32>
    var calls: UnsafeMutablePointer<Int32>
    var format: UnsafeMutablePointer<Int32>
    /// The audio comes as 32-bit floats (what AVPlayer hands a tap).
    var usable: Bool
    /// Sum of squares and number of samples in the window so far, and the smoothed level.
    var acc: Float
    var count: Int32
    var smooth: Float
}

private let pulseTapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

private let pulseTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    let raw: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
    guard let raw else { return }
    let state = raw.assumingMemoryBound(to: PulseTapState.self)
    state.deinitialize(count: 1)
    state.deallocate()
}

private let pulseTapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
    let raw: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
    guard let raw else { return }
    let state = raw.assumingMemoryBound(to: PulseTapState.self)
    let f: AudioStreamBasicDescription = processingFormat.pointee
    let isFloat: Bool = (f.mFormatFlags & AudioFormatFlags(kAudioFormatFlagIsFloat)) != 0
    let usable: Bool = f.mFormatID == AudioFormatID(kAudioFormatLinearPCM) && isFloat && f.mBitsPerChannel == 32
    state.pointee.usable = usable
    state.pointee.acc = 0
    state.pointee.count = 0
    state.pointee.smooth = 0
    if state.pointee.active.pointee == state.pointee.id {
        state.pointee.format.pointee = usable ? 1 : -1
    }
}

private let pulseTapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    let raw: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
    guard let raw else { return }
    raw.assumingMemoryBound(to: PulseTapState.self).pointee.usable = false
}

/// Passes the audio through untouched, measuring it on the way.
private let pulseTapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
    let status: OSStatus = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
    guard status == 0 else { return }
    let raw: UnsafeMutableRawPointer? = MTAudioProcessingTapGetStorage(tap)
    guard let raw else { return }
    pulseMeasure(raw.assumingMemoryBound(to: PulseTapState.self), bufferListInOut, Int(numberFramesOut.pointee))
}

/// The desktop's `Meter` on one buffer list: frame by frame (all channels of a frame, as the
/// desktop's interleaved samples come), a measurement every `pulseWindow` samples. Realtime
/// thread: no allocation, no locks.
private func pulseMeasure(_ state: UnsafeMutablePointer<PulseTapState>, _ list: UnsafeMutablePointer<AudioBufferList>, _ frames: Int) {
    // Samples per measurement, all channels counted (the desktop's 2048), and the smoothing per
    // measurement: fast attack, slow release (the desktop's `Meter`). Locals, not globals: a
    // global is initialized lazily (`swift_once`), which mustn't happen on this thread.
    let pulseWindow: Int32 = 2048
    let pulseAttack: Float = 0.6
    let pulseRelease: Float = 0.08
    let id: Int32 = state.pointee.id
    // Not the song the backdrop follows (an item on its way out).
    guard state.pointee.active.pointee == id else { return }
    state.pointee.calls.pointee &+= 1
    guard state.pointee.usable, frames > 0 else { return }
    let buffers = UnsafeMutableAudioBufferListPointer(list)
    let bufferCount: Int = buffers.count
    var acc: Float = state.pointee.acc
    var count: Int32 = state.pointee.count
    var smooth: Float = state.pointee.smooth
    for frame in 0..<frames {
        for b in 0..<bufferCount {
            let buffer: AudioBuffer = buffers[b]
            guard let data = buffer.mData else { continue }
            let channels: Int = max(1, Int(buffer.mNumberChannels))
            let samples: Int = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let first: Int = frame * channels
            if first + channels > samples { continue }
            let p = data.assumingMemoryBound(to: Float.self)
            for c in 0..<channels {
                let s: Float = p[first + c]
                acc += s * s
            }
            count += Int32(channels)
        }
        if count >= pulseWindow {
            let mean: Float = acc / Float(count)
            let rms: Float = mean.isFinite ? mean.squareRoot() : 0
            let k: Float = rms > smooth ? pulseAttack : pulseRelease
            smooth += (rms - smooth) * k
            if !smooth.isFinite { smooth = 0 }
            acc = 0
            count = 0
            let shown: Float = min(1, max(0, smooth))
            // Checked again: the main thread may have moved on to another item meanwhile.
            if state.pointee.active.pointee == id {
                state.pointee.level.pointee = shown
                if shown > 0, state.pointee.heard.pointee != id {
                    state.pointee.heard.pointee = id
                }
            }
        }
    }
    state.pointee.acc = acc
    state.pointee.count = count
    state.pointee.smooth = smooth
}
