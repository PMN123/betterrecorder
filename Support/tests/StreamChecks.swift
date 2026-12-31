import Foundation
import CoreMedia

/// Delay a stream reply independently of frame delivery and writer errors.
@MainActor
final class SyntheticStream: RecordingStream {
    enum Delay { case none, start, stop }
    private let delay: Delay
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var stopCount = 0
    private(set) var didStop = false
    var isWaiting: Bool { pending != nil }

    init(delay: Delay = .none) { self.delay = delay }

    func startCapture() async {
        if delay == .start { await withCheckedContinuation { pending = $0 } }
    }

    func resume() {
        pending?.resume()
        pending = nil
    }

    func stopCapture() async {
        precondition(!isWaiting, "Overlapping stream calls")
        stopCount += 1
        if delay == .stop { await withCheckedContinuation { pending = $0 } }
        didStop = true
    }
}

@MainActor
private func waitUntil(_ message: String, _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !ready() {
        if ContinuousClock.now >= deadline { throw StreamCheckFailure(message: message) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private struct StreamCheckFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

@MainActor
func checkStreamStartup(in directory: URL) async throws {
    try await checkStop(in: directory, delayedStart: false, hasFrame: false)
    try await checkStop(in: directory, delayedStart: true, hasFrame: false)
    try await checkStop(in: directory, delayedStart: true, hasFrame: true)
    try await checkStop(in: directory, delayedStart: false, hasFrame: true)
    try await checkWriterFailure(in: directory, during: .start)
    try await checkWriterFailure(in: directory, during: .stop)
    print("STREAM STARTUP PASS")
}

@MainActor
private func checkStop(in directory: URL, delayedStart: Bool, hasFrame: Bool) async throws {
    let stream = SyntheticStream(delay: delayedStart ? .start : .none)
    let model = RecorderModel(outputFolder: directory)
    let url = directory.appendingPathComponent("stop-\(delayedStart)-\(hasFrame).mp4")
    let writer = try CaptureWriter(url: url, width: 320, height: 240, frameRate: 30,
                                   captureSystemAudio: false, captureMicrophone: false)
    let start = Task { try await model.startStream(stream, writer: writer, at: url) }
    if delayedStart {
        try await waitUntil("Stream did not start") { stream.isWaiting }
    } else {
        try await start.value
    }

    if hasFrame {
        writer.testVideo(video(CMClockGetTime(CMClockGetHostTimeClock())))
        try await waitUntil("The first frame did not start recording") { model.state == .recording }
    }

    let stop = Task { await model.stopRecording() }
    if delayedStart {
        try await waitUntil("Early stop was ignored") { model.state == .finishing }
        stream.resume()
        try await start.value
    }
    try await waitUntil("Stop never reached the stream") { stream.stopCount > 0 }
    try await waitUntil("Stop did not return to idle") { model.state == .idle }
    await stop.value
    precondition(stream.stopCount == 1, "Stream stopped more than once")
    if hasFrame {
        precondition(model.latestRecording == url, "Lost the first frame")
    } else {
        precondition(model.latestRecording == nil, "Empty source produced a recording")
    }
}

@MainActor
private func checkWriterFailure(in directory: URL, during delay: SyntheticStream.Delay) async throws {
    let model = RecorderModel(outputFolder: directory)
    let stream = SyntheticStream(delay: delay)
    let url = directory.appendingPathComponent("failure-during-\(delay).mp4")
    let writer = try CaptureWriter(url: url, width: 320, height: 240, frameRate: 30,
                                   captureSystemAudio: false, captureMicrophone: false)
    let start = Task { try await model.startStream(stream, writer: writer, at: url) }
    if delay == .stop {
        try await start.value
        Task { await model.stopRecording() }
    }
    try await waitUntil("Stream reply was not delayed") { stream.isWaiting }
    writer.onFailure?(StreamCheckFailure(message: "Synthetic writer failure"))
    try await waitUntil("Failure did not release the writer") { model.state == .idle }
    precondition(stream.stopCount == (delay == .stop ? 1 : 0))

    // The previous stream can reply after the next recording has started.
    let replacement = SyntheticStream()
    let nextURL = directory.appendingPathComponent("replacement-\(delay).mp4")
    let nextWriter = try CaptureWriter(url: nextURL, width: 320, height: 240, frameRate: 30,
                                       captureSystemAudio: false, captureMicrophone: false)
    try await model.startStream(replacement, writer: nextWriter, at: nextURL)
    stream.resume()
    try await start.value
    try await waitUntil("Abandoned stream was never stopped") { stream.didStop }
    precondition(model.state == .starting && replacement.stopCount == 0)
    await model.stopRecording()
    precondition(stream.stopCount == 1 && replacement.stopCount == 1)
}
