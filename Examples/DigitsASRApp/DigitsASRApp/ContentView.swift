import DigitsASR
import SwiftUI

/// 最小 demo：进 App 自动开麦 → 说「一…十」→ 看 partial 与终审结果，并把中文数字解析成整数。
final class RecognizerModel: ObservableObject {
    @Published var status = "加载模型…"
    @Published var partial = ""
    @Published var finalText = ""
    @Published var number: Int?

    private var recognizer: DigitsRecognizer?

    func start() {
        guard recognizer == nil else { return }
        guard let models = Bundle.main.url(forResource: "Models", withExtension: nil) else {
            status = "bundle 里没有 Models/：先在仓库根目录跑 scripts/download_models.sh Examples/DigitsASRApp/DigitsASRApp/Models"
            return
        }
        do {
            let recognizer = try DigitsRecognizer(configuration: .init(modelsDirectory: models))
            recognizer.onPartial = { [weak self] text in self?.partial = text }
            recognizer.onFinal = { [weak self] text in
                self?.finalText = text
                self?.number = ChineseDigits.parse(text)
            }
            try recognizer.start()
            self.recognizer = recognizer
            status = "对着麦克风说一个数字（一 … 十）"
        } catch {
            status = "启动失败：\(error.localizedDescription)"
        }
    }

    func stop() {
        recognizer?.stop()
        recognizer = nil
        status = "已停止"
    }
}

struct ContentView: View {
    @StateObject private var model = RecognizerModel()

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 4) {
                Text("partial（第一遍·流式）").font(.caption).foregroundStyle(.secondary)
                Text(model.partial.isEmpty ? "…" : model.partial)
                    .font(.system(.title2, design: .monospaced))
            }
            VStack(spacing: 4) {
                Text("final（第二遍·终审）").font(.caption).foregroundStyle(.secondary)
                Text(model.finalText.isEmpty ? "—" : model.finalText)
                    .font(.system(size: 40, weight: .bold, design: .monospaced))
                if let number = model.number {
                    Text("= \(number)").font(.title3).foregroundStyle(.tint)
                }
            }
            Text(model.status)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .onAppear { model.start() }
    }
}
