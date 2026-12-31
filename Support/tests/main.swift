import AVFoundation
import CoreMedia
import ScreenCaptureKit

extension CaptureWriter {
    func testVideo(_ sample: CMSampleBuffer) {
        queue.sync { receive(sample, type: .screen) }
    }

    func testAudio(_ sample: CMSampleBuffer, mic: Bool) {
        queue.sync { receive(sample, type: mic ? .microphone : .audio) }
    }
}

func video(_ pts: CMTime) -> CMSampleBuffer {
    var optionalPixel: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &optionalPixel)
    let pixel = optionalPixel!
    CVPixelBufferLockBaseAddress(pixel, [])
    memset(CVPixelBufferGetBaseAddress(pixel), 80, CVPixelBufferGetDataSize(pixel))
    CVPixelBufferUnlockBaseAddress(pixel, [])
    var format: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel, formatDescriptionOut: &format)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
    let list = CMSampleBufferGetSampleAttachmentsArray(sample!, createIfNecessary: true)!
    let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
    let key = SCStreamFrameInfo.status.rawValue as NSString
    let status = NSNumber(value: SCFrameStatus.complete.rawValue)
    CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(status).toOpaque())
    return sample!
}

func audio(_ pts: CMTime, rate: Double, first: Int, count: Int, frequency: Double, amplitude: Float, channels: AVAudioChannelCount) -> CMSampleBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
    pcm.frameLength = AVAudioFrameCount(count)
    for channel in 0..<Int(channels) {
        for frame in 0..<count { pcm.floatChannelData![channel][frame] = amplitude * Float(sin(Double(first + frame) / rate * frequency * 2 * .pi)) }
    }
    var desc: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)), presentationTimeStamp: CMTimeAdd(pts, CMTime(value: Int64(first), timescale: CMTimeScale(rate))), decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: desc, sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
    CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList)
    CMSampleBufferSetDataReady(sample!)
    return sample!
}

func run() async throws {
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BETTERRECORDER_CHECK_DIR"]!).appendingPathComponent("mixed.mp4")
    try? FileManager.default.removeItem(at: url)
    let writer = try CaptureWriter(url: url, width: 320, height: 240, frameRate: 30, captureSystemAudio: true, captureMicrophone: true)
    writer.onStarted = { print("STARTED") }
    writer.onFailure = { print("FAILURE: \($0)") }
    let start = CMClockGetTime(CMClockGetHostTimeClock())
    writer.testVideo(video(start))
    // Exercise the UI's progress polling before finalization. URL resource-value
    // caching must not leave a zero-byte size cached for the completed file.
    _ = await writer.snapshot()
    for first in stride(from: 0, to: 96_000, by: 1_024) {
        writer.testAudio(audio(start, rate: 48_000, first: first, count: min(1_024,96_000-first), frequency: 440, amplitude: 0.15, channels: 2), mic: false)
    }
    for first in stride(from: 0, to: 88_200, by: 1_024) {
        writer.testAudio(audio(start, rate: 44_100, first: first, count: min(1_024,88_200-first), frequency: 880, amplitude: 0.2, channels: 1), mic: true)
    }
    try await Task.sleep(nanoseconds: 600_000_000)
    writer.setMicrophoneMuted(true)
    try await Task.sleep(nanoseconds: 600_000_000)
    writer.setMicrophoneMuted(false)
    try await Task.sleep(nanoseconds: 800_000_000)
    let output = try await writer.finish()
    let asset = AVURLAsset(url: output)
    let tracks = try await asset.load(.tracks)
    let duration = try await asset.load(.duration).seconds
    print("duration=\(duration), video=\(tracks.filter{$0.mediaType == .video}.count), audio=\(tracks.filter{$0.mediaType == .audio}.count)")
    guard duration >= 2, tracks.filter({$0.mediaType == .audio}).count == 1 else { fatalError("Invalid output") }
    let reader = try AVAssetReader(asset: asset)
    let track = tracks.first{$0.mediaType == .audio}!
    let outputAudio = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:48_000, AVNumberOfChannelsKey:2,AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsNonInterleaved:false])
    reader.add(outputAudio)
    guard reader.startReading() else { throw reader.error! }
    var values: [Float] = []
    while let sample = outputAudio.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
        let length = CMBlockBufferGetDataLength(block)
        var buffer = [Float](repeating: 0, count: length / 4)
        buffer.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        values.append(contentsOf: buffer)
    }
    func amplitude(_ frequency: Double, _ lower: Double, _ upper: Double) -> Double {
        let begin = Int(lower*48_000), end = min(Int(upper*48_000), values.count/2)
        var real=0.0, imag=0.0
        for index in begin..<end {
            real += Double(values[index*2])*cos(Double(index)*frequency*2 * .pi/48_000)
            imag += Double(values[index*2])*sin(Double(index)*frequency*2 * .pi/48_000)
        }
        return 2 * hypot(real,imag)/Double(end-begin)
    }
    let before=amplitude(880,0.15,0.4), muted=amplitude(880,0.85,1.1), after=amplitude(880,1.5,1.8), system=amplitude(440,0.85,1.1)
    print("microphone before=\(before) muted=\(muted) after=\(after); system while muted=\(system)")
    guard before>0.1, muted<0.01, after>0.1, system>0.1 else { fatalError("Mute or conversion failed") }
    print("PASS")
}

@MainActor
func checkSourceLoss(in directory: URL) async throws {
    let url = directory.appendingPathComponent("source-lost.mp4")
    let writer = try CaptureWriter(url: url, width: 320, height: 240, frameRate: 30, captureSystemAudio: true, captureMicrophone: false)
    let model = RecorderModel(outputFolder: directory)
    try await model.startStream(SyntheticStream(), writer: writer, at: url)
    let start = CMClockGetTime(CMClockGetHostTimeClock())
    writer.testVideo(video(start))
    writer.testAudio(audio(start, rate: 48_000, first: 0, count: 4_800, frequency: 440, amplitude: 0.2, channels: 2), mic: false)
    try await Task.sleep(nanoseconds: 300_000_000)
    model.endCaptureAfterInterruption("The selected window closed.")
    model.endCaptureAfterInterruption("Duplicate terminal event.")
    await model.stopRecording()
    guard model.state == .idle, !model.hasSource, !model.canRecord,
          model.latestRecording == url, model.errorMessage?.contains("recording was saved") == true else {
        fatalError("Source loss did not save and clear the source")
    }
    _ = try await checkReadableTracks(at: url)
    print("SOURCE LOSS PASS")
}

// A truncated MP4 can still advertise a duration and tracks in its metadata.
// Require actual encoded samples from the file we actually kept.
func checkReadableTracks(at url: URL) async throws -> Double {
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration).seconds
    let tracks = try await asset.load(.tracks)
    guard duration.isFinite, duration > 0, tracks.count == 2,
          let video = tracks.first(where: { $0.mediaType == .video }),
          let audio = tracks.first(where: { $0.mediaType == .audio }) else {
        fatalError("Missing media in \(url.lastPathComponent)")
    }

    for track in [video, audio] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        defer { reader.cancelReading() }
        guard reader.startReading() else { fatalError("Could not open \(url.lastPathComponent)") }
        var bytes = 0
        while let sample = output.copyNextSampleBuffer() {
            bytes += CMSampleBufferGetTotalSampleSize(sample)
        }
        guard reader.status == .completed, bytes > 0 else {
            fatalError("Unreadable \(track.mediaType.rawValue) track in \(url.lastPathComponent)")
        }
    }
    return duration
}

func checkRetainedFragments(at url: URL, forceExit: Bool = false, forceLinkFailure: Bool = false) async throws {
    let writer = try CaptureWriter(url: url, width: 320, height: 240, frameRate: 30, captureSystemAudio: true, captureMicrophone: false)
    writer.testVideo(video(CMClockGetTime(CMClockGetHostTimeClock())))
    // Let a static recording commit at least one fragment without finalizing.
    try await Task.sleep(nanoseconds: 8_000_000_000)
    let liveDuration = try await AVURLAsset(url: url).load(.duration).seconds
    guard liveDuration > 0 else { fatalError("Recording has no playable checkpoint") }
    if forceExit {
        try JSONEncoder().encode(liveDuration).write(to: url.appendingPathExtension("duration.json"), options: .atomic)
        // Keep the writer alive and bypass all normal app and writer cleanup.
        withExtendedLifetime(writer) {
            guard kill(getpid(), SIGKILL) == 0 else { fatalError("Could not send SIGKILL") }
            pause()
        }
        fatalError("Forced exit did not terminate the process")
    }
    let partial: URL
    if forceLinkFailure {
        let occupied = url.deletingPathExtension().appendingPathExtension("partial.mp4")
        let marker = Data("Existing partial".utf8)
        try marker.write(to: occupied)
        partial = try CaptureWriter.protectOutput(at: url) { _, _ in
            throw CocoaError(.fileWriteUnsupportedScheme)
        }
        _ = await writer.cancel()
        guard partial != occupied, try Data(contentsOf: occupied) == marker else {
            fatalError("Fallback replaced an existing partial")
        }
    } else {
        guard let retained = await writer.cancel(), retained != url else {
            fatalError("Writer cancellation discarded the committed media")
        }
        guard await writer.cancel() == retained else {
            fatalError("A duplicate cancellation lost the retained file")
        }
        partial = retained
    }
    let duration = try await checkReadableTracks(at: partial)
    guard duration >= liveDuration else { fatalError("Committed fragment was lost") }
    let check = forceLinkFailure ? "RENAME FALLBACK" : "FRAGMENTS"
    print("\(check) PASS (retained \(duration) seconds)")
}

// A stalled media reader should fail the test instead of leaving it waiting forever.
DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
    fatalError("Timed out checking generated media")
}

Task { @MainActor in
    do {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BETTERRECORDER_CHECK_DIR"]!)
        let crashURL = directory.appendingPathComponent("forced-exit.mp4")
        switch CommandLine.arguments.dropFirst().first {
        case "--check-startup":
            try await checkStreamStartup(in: directory)
        case "--force-exit":
            try await checkRetainedFragments(at: crashURL, forceExit: true)
        case "--verify-forced-exit":
            let data = try Data(contentsOf: crashURL.appendingPathExtension("duration.json"))
            let checkpoint = try JSONDecoder().decode(Double.self, from: data)
            let duration = try await checkReadableTracks(at: crashURL)
            guard duration >= checkpoint else { fatalError("Forced exit lost a committed fragment") }
            print("FORCED EXIT PASS (retained \(duration) seconds)")
        default:
            try await checkStreamStartup(in: directory)
            try await run()
            try await checkSourceLoss(in: directory)
            try await checkRetainedFragments(at: directory.appendingPathComponent("interrupted-writer.mp4"))
            try await checkRetainedFragments(at: directory.appendingPathComponent("unsupported-links.mp4"), forceLinkFailure: true)
        }
        exit(0)
    } catch {
        print("ERROR: \(error)")
        exit(1)
    }
}
dispatchMain()
