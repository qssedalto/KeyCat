import Cocoa
import AVFoundation
import CoreMedia
import ScreenCaptureKit

// A small independent onset-envelope tempo estimator. No PCM is retained or written.
// Audio processing stays on the SCStream output queue; only tempo/beat scalars reach UI.
final class DeskCatBeatOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private var low: Double = 0
    private var energy: Double = 0
    private var lowEnergy: Double = 0
    private var frames = 0
    private var previous: Double = 0
    private var floor: Double = 0.002
    private var history: [Double] = []
    private var step = 0
    private var bpm: Double = 0
    private var confidence: Double = 0
    private var lastBeat = -1000
    private var lastSignal = -1000
    private var lastReport = -1000
    var report: ((Double, Double, Bool, Bool) -> Void)?
    var failed: ((String) -> Void)?

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        failed?(error.localizedDescription)
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
              let format = AVAudioFormat(standardFormatWithSampleRate: description.mSampleRate,
                                         channels: description.mChannelsPerFrame) else { return }
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer),
                  let channels = pcm.floatChannelData, pcm.frameLength > 0 else { return }
            let n = Int(pcm.frameLength)
            let count = Int(format.channelCount)
            guard count > 0, format.sampleRate > 0 else { return }
            let window = max(1, Int(format.sampleRate / 50))
            let alpha = 1 - exp(-2 * Double.pi * 150 / format.sampleRate)
            for i in 0..<n {
                var x: Double = 0
                for ch in 0..<count { x += Double(channels[ch][i]) }
                x /= Double(count)
                guard x.isFinite else { continue }
                low += alpha * (x - low)
                energy += x*x
                lowEnergy += low*low
                frames += 1
                if frames >= window {
                    let level = sqrt(energy / Double(frames))
                    let bass = sqrt(lowEnergy / Double(frames))
                    consume(level: level, bass: bass)
                    frames = 0; energy = 0; lowEnergy = 0
                }
            }
        }
    }
    private func consume(level: Double, bass: Double) {
        step += 1
        let current = log1p(30 * (level * 0.35 + bass * 0.65))
        let flux = max(0, current - previous)
        previous = current
        floor += 0.04 * (flux - floor)
        history.append(flux)
        if history.count > 600 { history.removeFirst(history.count - 600) }
        if level > 0.0015 { lastSignal = step }
        let active = step - lastSignal < 75
        if step % 50 == 0 && history.count >= 250 {
            // Normalized autocorrelation of positive changes in the energy envelope.
            // 50 samples/s, lag 15...50 -> 60...200 BPM.
            var best = 0.0, lag = 0
            let mean = history.reduce(0, +) / Double(history.count)
            let h = history.map { max(0, $0 - mean) }
            for offset in 15...50 {
                var cross = 0.0, aa = 0.0, bb = 0.0
                for i in offset..<h.count {
                    let x = h[i], y = h[i-offset]
                    cross += x*y; aa += x*x; bb += y*y
                }
                let score = cross / max(1e-9, sqrt(aa*bb))
                // Slight preference for continuity, without fabricating a tempo.
                let candidate = 3000 / Double(offset)
                let weight = bpm > 0 && abs(candidate-bpm) < 8 ? 1.08 : 1.0
                if score * weight > best { best = score * weight; lag = offset }
            }
            confidence = min(1, best)
            if best >= 0.20 && lag > 0 && active {
                let next = 3000 / Double(lag)
                bpm = bpm > 0 && abs(next-bpm) < 12 ? 0.7*bpm + 0.3*next : next
            } else { bpm = 0 }
        }
        if !active { bpm = 0; confidence = 0 }
        let interval = bpm > 0 ? 3000 / bpm : 25
        let beat = active && flux > max(0.018, floor * 2.7) &&
            Double(step-lastBeat) >= max(10, interval * 0.70)
        if beat { lastBeat = step }
        if beat || step-lastReport >= 13 {
            lastReport = step
            report?(bpm, confidence, beat, active)
        }
    }
}

@MainActor
final class DeskCatMusicBeatMonitor {
    private var stream: SCStream?
    private var output: DeskCatBeatOutput?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let queue = DispatchQueue(label: "DeskCat.music.audio", qos: .userInitiated)
    private(set) var status = "未开启"
    private(set) var bpm: Double = 0
    private(set) var confidence: Double = 0
    private(set) var active = false
    private var lastAudioReport: TimeInterval = -100
    var hasRecentSound: Bool {
        active && ProcessInfo.processInfo.systemUptime - lastAudioReport < 2.5
    }
    var onUpdate: ((Double, Double, Bool, Bool) -> Void)?
    func start() {
        guard stream == nil, task == nil else { return }
        let token = UUID(); generation = token
        status = "正在连接系统音频"
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard self.generation == token, !Task.isCancelled else { return }
                guard let display = content.displays.first else {
                    throw NSError(domain: "DeskCatMusic", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有可用显示器"])
                }
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 24000
                config.channelCount = 1
                config.captureMicrophone = false
                config.width = 2; config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                config.showsCursor = false
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let out = DeskCatBeatOutput()
                out.report = { [weak self] bpm, confidence, beat, active in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.lastAudioReport = ProcessInfo.processInfo.systemUptime
                        self.bpm = bpm; self.confidence = confidence; self.active = active
                        self.status = active ? (bpm > 0 ? "已检测节拍" : "正在估计 BPM") : "等待系统声音"
                        self.onUpdate?(bpm, confidence, beat, active)
                    }
                }
                out.failed = { [weak self] reason in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.stop()
                        self.status = "音频检测失败：" + reason
                    }
                }
                let capture = SCStream(filter: filter, configuration: config, delegate: out)
                try capture.addStreamOutput(out, type: .audio, sampleHandlerQueue: self.queue)
                try await capture.startCapture()
                guard self.generation == token, !Task.isCancelled else {
                    try? await capture.stopCapture()
                    return
                }
                self.stream = capture; self.output = out; self.task = nil
                self.status = "等待系统声音"
            } catch {
                guard self.generation == token else { return }
                self.task = nil
                self.status = "音频检测失败：" + error.localizedDescription
                self.active = false
                self.onUpdate?(0, 0, false, false)
            }
        }
    }
    func stop() {
        generation = UUID()
        task?.cancel(); task = nil
        let old = stream
        stream = nil; output = nil
        bpm = 0; confidence = 0; active = false; lastAudioReport = -100; status = "未开启"
        onUpdate?(0, 0, false, false)
        if let old { Task { try? await old.stopCapture() } }
    }
}
