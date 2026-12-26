// DigitsRecognizer.swift
//
// 中文数字「两遍」识别（端侧、全离线）：
//   第一遍  live 流式 Zipformer 实时吐 partial → onPartial（「听到…」的即时反馈）
//   第二遍  人声结束 → 从环形缓冲取整句 → 终审（offline/ 有 Paraformer 就用它，否则流式新流整句重解）→ onFinal
//
// 逻辑提取自 9x9: Times Tables Math Game 的 iOS 桥（SherpaBridge.swift），去掉 Unity 依赖。
// 数字热词：hotwords.txt（一…十）+ modified_beam_search + hotwordsScore 2.5。

import AVFoundation
import Foundation

public final class DigitsRecognizer {

    public struct Configuration {
        /// 模型根目录（scripts/download_models.sh 生成）：含 streaming/ 与 offline/
        public var modelsDirectory: URL
        /// 热词文件（每行一个词，一…十）；nil = 关闭热词偏置
        public var hotwordsFile: URL?
        public var hotwordsScore: Float = 2.5
        /// offline/ 存在时用它（Paraformer）做第二遍终审；关掉则两遍都用流式模型
        public var usesOfflineFinalPass: Bool = true
        /// 人声起点阈值（增益前 RMS；9x9 真机校准值）
        public var voiceThreshold: Float = 0.0025
        /// 人声结束后等多久做终审（秒）：0.75 → 句尾若还有半截音也能收进来
        public var finalDelay: TimeInterval = 0.75
        /// partial 停更超过该秒数 → 用 partial 兜底定稿（短促单音不满足引擎端点规则）
        public var stalePartialTimeout: TimeInterval = 0.9
        /// 连续无语音超过该秒数 → 复位流，保证每次作答都是独立一句（防跨句粘连）
        public var idleResetTimeout: TimeInterval = 2.0
        public var numThreads: Int = 2

        public init(modelsDirectory: URL) {
            self.modelsDirectory = modelsDirectory
            let hotwords = modelsDirectory.appendingPathComponent("hotwords.txt")
            self.hotwordsFile = FileManager.default.fileExists(atPath: hotwords.path) ? hotwords : nil
        }
    }

    public enum SetupError: Error, LocalizedError {
        case missingModelFile(String)

        public var errorDescription: String? {
            switch self {
            case .missingModelFile(let path):
                return "模型文件不存在：\(path)（先运行 scripts/download_models.sh）"
            }
        }
    }

    /// 第一遍：流式 partial（主线程回调）
    public var onPartial: ((String) -> Void)?
    /// 第二遍：终审定稿（主线程回调）
    public var onFinal: ((String) -> Void)?

    public static let sampleRate = 16_000

    private let config: Configuration
    private let recognizer: SherpaOnnxRecognizer
    private let offlineRecognizer: SherpaOnnxOfflineRecognizer?

    // 音频采集
    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "digits-asr", qos: .userInitiated)
    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var tapInstalled = false
    private var running = false

    // 环形缓冲：最近 22 秒 16k 单声道采样（后增益）。pre-roll 与终审都从这里取。
    private var ring = [Float](repeating: 0, count: 16_000 * 22)
    private var ringWrite = 0
    private var fedCount = 0  // 已写入采样总数（绝对采样号）

    private let preRollSamples = 8_000   // 句前 0.5s：补回被能量阈值漏掉的起始清音（「四」的 s）
    private let clampSamples = 1_600     // 连读时离上一句至少 0.1s，不把上句尾音吞进下一句
    private let minFinalSamples = 3_200  // 短于 0.2s 不值得终审

    // 识别状态（只在 queue 上读写）
    private struct PendingFinal {
        let id: Int
        let start: Int
        let end: Int
    }
    private var voiceActive = false
    private var utteranceID = 0
    private var utteranceStart = 0
    private var prevVoiceEnd: Int?
    private var pendingFinal: PendingFinal?
    private var lastPartial = ""
    private var lastPartialChange: CFAbsoluteTime = 0
    private var lastVoiceAt: CFAbsoluteTime = 0
    private var lastIdleReset: CFAbsoluteTime = 0
    private var lastDeliveredText = ""
    private var lastDeliveredAt: CFAbsoluteTime = 0

    // MARK: - 生命周期

    public init(configuration: Configuration) throws {
        self.config = configuration
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: Double(Self.sampleRate), channels: 1,
                                         interleaved: false) else {
            throw SetupError.missingModelFile("16 kHz mono float format")
        }
        self.targetFormat = format

        let models = configuration.modelsDirectory
        let streamingDir = models.appendingPathComponent("streaming", isDirectory: true)
        let feat = sherpaOnnxFeatureConfig(sampleRate: Self.sampleRate, featureDim: 80)
        let transducer = sherpaOnnxOnlineTransducerModelConfig(
            encoder: try Self.modelFile(prefix: "encoder", in: streamingDir),
            decoder: try Self.modelFile(prefix: "decoder", in: streamingDir),
            joiner: try Self.modelFile(prefix: "joiner", in: streamingDir))
        let onlineModel = sherpaOnnxOnlineModelConfig(
            tokens: streamingDir.appendingPathComponent("tokens.txt").path,
            transducer: transducer,
            numThreads: configuration.numThreads,
            modelingUnit: "cjkchar")

        // 数字热词：短数字声学置信度低，「十」「九」要靠热词偏置才不被听成同音字
        let hotwordsPath = configuration.hotwordsFile?.path ?? ""
        var onlineConfig = sherpaOnnxOnlineRecognizerConfig(
            featConfig: feat, modelConfig: onlineModel,
            enableEndpoint: true,
            rule1MinTrailingSilence: 1.2,
            rule2MinTrailingSilence: 0.6,
            rule3MinUtteranceLength: 20,
            decodingMethod: hotwordsPath.isEmpty ? "greedy_search" : "modified_beam_search",
            maxActivePaths: 4,
            hotwordsFile: hotwordsPath,
            hotwordsScore: configuration.hotwordsScore)
        self.recognizer = SherpaOnnxRecognizer(config: &onlineConfig)

        // 第二遍终审模型：Paraformer 离线整句（offline/ 目录缺失或关闭 → 退回流式新流整句重解）
        var offline: SherpaOnnxOfflineRecognizer?
        let offlineDir = models.appendingPathComponent("offline", isDirectory: true)
        if configuration.usesOfflineFinalPass,
           let modelPath = try? Self.modelFile(prefix: "model", in: offlineDir) {
            let paraformer = sherpaOnnxOfflineParaformerModelConfig(model: modelPath)
            let offlineModel = sherpaOnnxOfflineModelConfig(
                tokens: offlineDir.appendingPathComponent("tokens.txt").path,
                paraformer: paraformer,
                numThreads: configuration.numThreads)
            var offlineConfig = sherpaOnnxOfflineRecognizerConfig(
                featConfig: feat, modelConfig: offlineModel, decodingMethod: "greedy_search")
            offline = SherpaOnnxOfflineRecognizer(config: &offlineConfig)
        }
        self.offlineRecognizer = offline
    }

    deinit {
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
    }

    /// 开始监听：激活麦克风会话 + 装 tap。
    public func start() throws {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // .measurement = 原始麦克风；.voiceChat 的 AEC/AGC/降噪会把短数字（「九」）压扁削顶
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP])
        } catch {
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP])
        }
        try session.setActive(true)

        let input = engine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0 else { return }
        converter = AVAudioConverter(from: hwFormat, to: targetFormat)
        if tapInstalled { input.removeTap(onBus: 0) }
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            self?.handleTap(buffer)
        }
        tapInstalled = true
        engine.prepare()
        try engine.start()
        running = true
    }

    /// 停止监听。不调用 setActive(false)：那是全 App 共享的会话，会让其它音频一起哑掉。
    public func stop() {
        guard running || tapInstalled else { return }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine.stop()
        running = false
        queue.async { [weak self] in self?.resetState() }
    }

    // MARK: - 音频线程 → 识别队列

    /// tap 回调：转 16k 单声道后丢给识别队列（解码不占音频线程）。
    private func handleTap(_ buffer: AVAudioPCMBuffer) {
        // 输入格式会被系统/路由悄悄改掉（蓝牙、其它 App 改会话）→ 每次校验，变了重建转换器，
        // 否则一次性转换器会持续产出垃圾数据，表现为「时好时坏、好音频被丢」。
        if converter == nil || converter!.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter, let out = convert(buffer, using: converter),
              out.frameLength > 0, let ch = out.floatChannelData else { return }
        let samples = Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
        queue.async { [weak self] in self?.process(samples) }
    }

    private func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = Double(Self.sampleRate) / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return nil
        }
        var error: NSError?
        var supplied = false
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    // MARK: - 每个音频块（~21ms @ 16k）

    private func process(_ raw: [Float]) {
        let now = CFAbsoluteTimeGetCurrent()
        let level = rms(raw)  // 增益前电平（人声判定用）

        if !voiceActive && level > config.voiceThreshold {
            beginUtterance()
        }

        var chunk = raw
        applyGain(&chunk)
        appendRing(chunk)
        if rms(chunk) > 0.008 { lastVoiceAt = now }

        if voiceActive && level <= config.voiceThreshold {
            endUtterance()
        }

        feedStream(chunk, now: now)
        checkWatchdogs(now: now)
    }

    /// 人声起点：换全新 live 流 + 回填句前 0.5s（上一句的终审若还没跑，先把它跑掉）。
    private func beginUtterance() {
        if pendingFinal != nil { runPendingFinal() }  // <0.75s 连读：先终审上一句
        utteranceID += 1
        voiceActive = true
        utteranceStart = max(0, fedCount - preRollSamples)
        if let prev = prevVoiceEnd { utteranceStart = max(utteranceStart, prev + clampSamples) }

        // 长命 live 流偶发整句不出字（流状态病根）→ 每句开口都换新流，换新流必出。
        recognizer.recreateStream()
        lastPartial = ""
        let preRoll = ringSlice(from: utteranceStart, to: fedCount)
        if !preRoll.isEmpty { recognizer.acceptWaveform(samples: preRoll, sampleRate: Self.sampleRate) }
    }

    /// 人声结束：记下整句区间，finalDelay 后做第二遍终审。
    private func endUtterance() {
        voiceActive = false
        prevVoiceEnd = fedCount
        let pending = PendingFinal(id: utteranceID, start: utteranceStart, end: fedCount)
        pendingFinal = pending
        queue.asyncAfter(deadline: .now() + config.finalDelay) { [weak self] in
            self?.runPendingFinal(expected: pending.id)
        }
    }

    /// 第二遍终审：整句缓冲 → Paraformer（或流式新流整句重解）→ onFinal。
    private func runPendingFinal(expected: Int? = nil) {
        guard let pending = pendingFinal else { return }
        if let expected, pending.id != expected { return }  // 已被更新的句子取代
        pendingFinal = nil

        let live = lastPartial
        recognizer.recreateStream()
        lastPartial = ""

        let span = ringSlice(from: pending.start, to: pending.end)
        guard span.count >= minFinalSamples else { return }

        var text = ""
        if let offlineRecognizer {
            text = offlineRecognizer.decode(samples: span, sampleRate: Self.sampleRate).text
        }
        if text.isEmpty {
            text = recognizer.decodeBuffer(span, sampleRate: Self.sampleRate)  // 新流整句重解 + 0.8s 静音尾
        }
        let result = text.isEmpty ? live : text
        if !result.isEmpty { deliver(result) }
    }

    /// 第一遍：live 流式解码（partial 变了就回调）；引擎端点 → 定稿并复位。
    private func feedStream(_ chunk: [Float], now: CFAbsoluteTime) {
        recognizer.acceptWaveform(samples: chunk, sampleRate: Self.sampleRate)
        while recognizer.isReady() {
            recognizer.decode()
            let text = recognizer.getResult().text
            if text != lastPartial {
                lastPartial = text
                lastPartialChange = now
                if !text.isEmpty { emit(onPartial, text) }
            }
        }
        if recognizer.isEndpoint() {
            let text = recognizer.getResult().text
            recognizer.recreateStream()
            lastPartial = ""
            if !text.isEmpty { deliver(text) }
        }
    }

    /// 兜底：partial 停更 0.9s 就定稿（短促单音不满足引擎端点规则）；
    /// 连续 2s 无语音且无待定文本 → 复位流（否则下一句会把两句并成「三三」）。
    private func checkWatchdogs(now: CFAbsoluteTime) {
        if !lastPartial.isEmpty, pendingFinal == nil,
           now - lastPartialChange > config.stalePartialTimeout {
            let text = lastPartial
            lastPartial = ""
            recognizer.recreateStream()
            deliver(text)
        }
        if !voiceActive, lastPartial.isEmpty, lastVoiceAt > lastIdleReset,
           now - lastVoiceAt > config.idleResetTimeout {
            recognizer.recreateStream()
            lastIdleReset = now
        }
    }

    private func resetState() {
        recognizer.recreateStream()
        voiceActive = false
        pendingFinal = nil
        prevVoiceEnd = nil
        lastPartial = ""
        utteranceID += 1
    }

    // MARK: - 回调 / 环形缓冲 / 电平

    /// 两遍 + 引擎端点可能对同一句各投一次 → 3 秒内同文本只投一次。
    private func deliver(_ text: String) {
        let now = CFAbsoluteTimeGetCurrent()
        if text == lastDeliveredText, now - lastDeliveredAt < 3.0 { return }
        lastDeliveredText = text
        lastDeliveredAt = now
        emit(onFinal, text)
    }

    private func emit(_ callback: ((String) -> Void)?, _ text: String) {
        DispatchQueue.main.async { callback?(text) }
    }

    private func appendRing(_ samples: [Float]) {
        for v in samples {
            ring[ringWrite] = v
            ringWrite = (ringWrite + 1) % ring.count
        }
        fedCount += samples.count
    }

    /// 取绝对采样区间 [from, to)；已被环形缓冲覆盖掉的部分自动裁掉。
    private func ringSlice(from: Int, to: Int) -> [Float] {
        let lo = max(from, fedCount - ring.count)
        let hi = min(to, fedCount)
        guard hi > lo else { return [] }
        var out = [Float]()
        out.reserveCapacity(hi - lo)
        for i in lo..<hi { out.append(ring[i % ring.count]) }
        return out
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for v in samples { sum += v * v }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// 自适应增益：measurement 模式正常人声 RMS 0.01~0.10；目标 0.06，最多 8×，限幅到 [-1, 1]。
    private func applyGain(_ samples: inout [Float]) {
        let gain = max(1, min(8, 0.06 / max(rms(samples), 0.001)))
        guard gain > 1 else { return }
        for i in samples.indices { samples[i] = max(-1, min(1, samples[i] * gain)) }
    }

    /// 目录里按前缀找 onnx（优先 int8 量化版）。
    private static func modelFile(prefix: String, in dir: URL) throws -> String {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let hits = names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".onnx") }.sorted()
        guard let name = hits.first(where: { $0.contains(".int8.") }) ?? hits.first else {
            throw SetupError.missingModelFile(dir.appendingPathComponent("\(prefix)*.onnx").path)
        }
        return dir.appendingPathComponent(name).path
    }
}
