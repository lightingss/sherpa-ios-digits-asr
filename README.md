# sherpa-ios-digits-asr

**iOS 端侧中文数字语音识别模板：流式 partial + 人声结束终审（两遍）+ 数字热词，基于 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)，无 Unity 依赖。**
**On-device Chinese digit ASR for iOS: streaming partials + an end-of-speech final pass (two-pass) + digit hotwords, built on sherpa-onnx. No Unity dependency.**

[中文](#中文) · [English](#english)

---

## 中文

### 这是什么

一个 Swift Package（`DigitsASR`）+ 一个 SwiftUI demo（`Examples/DigitsASRApp`），把 [9x9](https://apps.apple.com/app/id6822958189) 里跑通的中文数字识别链路抽出来：

- **第一遍（live）**：流式 Zipformer（multi-zh-hans int8）实时吐 partial → `onPartial`，做「听到…」的即时反馈
- **第二遍（终审）**：人声结束后 0.75s，从 22s 环形缓冲取整句（含句前 0.5s）——有 Paraformer 就离线整句解码，没有就流式模型新流整句重解（+0.8s 静音尾）→ `onFinal`
- **数字热词**：`hotwords.txt`（一…十）+ `modified_beam_search` + hotwordsScore 2.5，让「十」「九」这类短数字不被听成同音字

全离线、不上传音频。附带 `ChineseDigits`（「八十一」⇄ 81）。

### Demo（步骤）

1. `scripts/download_models.sh Examples/DigitsASRApp/DigitsASRApp/Models`（模型下到 demo 的 `Models/`）
2. `xcodebuild -project Examples/DigitsASRApp/DigitsASRApp.xcodeproj -scheme DigitsASRApp -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`（或用 Xcode 打开 `Examples/DigitsASRApp/DigitsASRApp.xcodeproj` 选真机 Run）
3. 真机运行 → 授权麦克风 → 说「八十一」：屏幕上方 partial 走 `八 → 八十 → 八十一`，下方 final 显示 `八十一` 和 `= 81`

（本仓库只在 `generic/platform=iOS` 免签编译 + 模拟器跑通了单元测试；没有真机截图。）

### 快速开始（3 步）

```bash
# 1. 下模型（~150 MB，不进 git；需要代理：https_proxy=http://127.0.0.1:7890 加在前面）
scripts/download_models.sh

# 2. 编译（通用 iOS 设备，免签名；首次需联网让 SwiftPM 拉官方 xcframework ≈ 50 MB）
xcodebuild -scheme DigitsASR -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

```swift
// 3. 在你的 App 里
import DigitsASR

let recognizer = try DigitsRecognizer(configuration: .init(
    modelsDirectory: modelsURL))            // 含 streaming/、offline/、hotwords.txt
recognizer.onPartial = { print("…", $0) }    // 第一遍，主线程回调
recognizer.onFinal = { text in               // 第二遍终审，主线程回调
    print(text, ChineseDigits.parse(text) ?? -1)   // 「八十一」→ 81
}
try recognizer.start()
```

`Info.plist` 记得加 `NSMicrophoneUsageDescription`。

### 架构（流式 Zipformer partial → 静音检测 → 终审）

```
AVAudioEngine tap → 16 kHz mono Float32 → RMS 人声检测（阈值 0.0025）
                                            │
             ┌──────────────────────────────┴──────────────┐
         人声开始                                        人声结束（+0.75s）
             ▼                                             ▼
  live 流式 Zipformer                          第二遍终审：offline Paraformer（有就用）
  acceptWaveform → decode                              ↓ 空 / 未配置
  → partial → onPartial                        流式新流整句重解 decodeBuffer + 0.8s 静音尾
                                                       │
                                                       ▼
                                                onFinal（3s 同文本去重）
  环形缓冲 22s（后增益 16k 采样）：句前 0.5s 回填、终审整句、连读裁剪都从它取
```

真机上踩出来的细节（代码里都有注释）：

1. `AVAudioSession` 用 `.measurement`（原始麦克风）；`.voiceChat` 的 AEC/AGC/降噪会把短数字压扁
2. **输入格式守卫**：系统/路由会悄悄改麦克风格式 → `AVAudioConverter` 每次校验、变了重建，否则「时好时坏、好音频被丢」
3. **每句开口换全新 live 流**（`recreateStream`）+ 回填句前 0.5s：长命流偶发整句不出字，换新流必出
4. **自适应增益**：目标 RMS 0.06、最多 8×、限幅 ±1
5. **兜底**：partial 停更 0.9s 直接定稿（短促单音不触发引擎端点规则）；2s 无语音复位流（防「三三」粘连）
6. **连读**（<0.75s）：新句开口先把上一句的终审跑掉，再开新流
7. `stop()` 不调 `setActive(false)`：那是全 App 共享会话，会把 App 其它声音一起停掉

### 模型下载

`scripts/download_models.sh [目标目录，默认 Models/]`，从 sherpa-onnx 官方 GitHub Release 下载（仓库里没有任何模型文件）：

| 目录 | 模型 | 大小 | 用途 |
|---|---|---:|---|
| `streaming/` | `sherpa-onnx-streaming-zipformer-multi-zh-hans-int8-2023-12-13` | 62 MB | 第一遍 live 流式（也是终审兜底） |
| `offline/` | `sherpa-onnx-paraformer-zh-small-2024-03-09` | 78 MB | 第二遍离线整句终审 |
| `hotwords.txt` | 仓库根目录 `hotwords.txt` 复制 | 40 B | 数字热词 一…十 |

运行时二进制由 `Package.swift` 的 `binaryTarget` 直接从官方 Release 拉（sherpa-onnx v1.13.8 iOS static / onnxruntime 1.28.2 iOS static），不进仓库。

### 性能（9x9 实测）

来源：[9x9](https://apps.apple.com/app/id6822958189) 项目 `DEVELOPMENT_LOG.md` 2026-11-12「三端语音模型直接 WAV 稳定性测试」。67 条 WAV 直接解码（不经麦克风），每端 3 遍、3 遍文本完全一致：

| 端 · 模型 | TTS 31 条答案 | 真实 /play/ 7 条 | 真实 /voice/ 9 条 | 延迟 · TTS | 延迟 · 真实 |
|---|---:|---:|---:|---:|---:|
| iPhone 14 · 流式 Zipformer multi-zh-hans int8（本模板第一遍同款） | 93.5% (29/31) | 85.7% (6/7) | 88.9% (8/9) | 78.6 ms | 110 / 186 ms |
| Mac M3 Max · Paraformer-zh-small int8（本模板第二遍同款） | 100% | 42.9% (3/7) | 55.6% (5/9) | 13.1 ms | 18 / 32 ms |

- 负样本 20 条 TTS：iPhone 拒识 100%
- 干净 TTS 上 Paraformer 满分、流式 Zipformer 有两个错（`10`→「十二」、`72`→「其十二」）；真实录音上流式 Zipformer 明显更强 → 所以是「流式第一遍 + 整句第二遍终审」的两遍组合，而不是单模型
- 延迟口径：解码耗时（同批 WAV），不含麦克风采集

### 谁在用

- [9x9: Times Tables Math Game](https://apps.apple.com/app/id6822958189) — 「喊出答案就开枪」的九九乘法游戏，这套识别链路就是它的 iOS 语音输入
- 不想装 App 可以先试 9x9 的免费网页练题版（浏览器 Web Speech API）：<https://vsoho.work/times-tables/>

### 许可

- 本仓库代码：MIT（见 `LICENSE`）
- `Sources/DigitsASR/SherpaOnnx.swift`：官方 `swift-api-examples/SherpaOnnx.swift` v1.13.8 的 vendored 拷贝（Apache-2.0，Xiaomi Corporation），带少量补丁（文件头有说明）
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)：Apache-2.0；[onnxruntime](https://github.com/microsoft/onnxruntime)：MIT；模型：来自 sherpa-onnx `asr-models` release，Apache-2.0

---

## English

### What it is

A Swift Package (`DigitsASR`) plus a tiny SwiftUI demo (`Examples/DigitsASRApp`). It is the Chinese digit recognition pipeline from [9x9](https://apps.apple.com/app/id6822958189), extracted with no Unity dependency:

- **Pass 1 (live)**: a streaming Zipformer (multi-zh-hans int8) emits partial text in real time → `onPartial`
- **Pass 2 (final)**: 0.75 s after speech ends, the whole utterance is taken from a 22 s ring buffer (with 0.5 s pre-roll) — an offline Paraformer decodes it if `offline/` is present, otherwise the streaming model re-decodes the utterance in a fresh stream (+0.8 s silence tail) → `onFinal`
- **Digit hotwords**: `hotwords.txt` (一…十) + `modified_beam_search` + `hotwordsScore 2.5`, so short digits like 十 / 九 are not misheard as homophones

Fully offline, no audio leaves the device. Also ships `ChineseDigits` (「八十一」⇄ 81).

### Demo (steps)

1. `scripts/download_models.sh Examples/DigitsASRApp/DigitsASRApp/Models`
2. `xcodebuild -project Examples/DigitsASRApp/DigitsASRApp.xcodeproj -scheme DigitsASRApp -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` (or open the project in Xcode and Run on a device)
3. Say 「八十一」: partial shows `八 → 八十 → 八十一`, final shows `八十一` and `= 81`

(Verified by unsigned `generic/platform=iOS` builds and simulator unit tests; no device screenshots yet.)

### Quick start (3 steps)

```bash
# 1. Download the models (~150 MB, not in git)
scripts/download_models.sh

# 2. Build for a generic iOS device (no signing; first run fetches the official xcframeworks, ~50 MB)
xcodebuild -scheme DigitsASR -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

```swift
// 3. Use it in your app
import DigitsASR

let recognizer = try DigitsRecognizer(configuration: .init(
    modelsDirectory: modelsURL))            // streaming/, offline/, hotwords.txt
recognizer.onPartial = { print("…", $0) }    // pass 1, main thread
recognizer.onFinal = { text in               // pass 2, main thread
    print(text, ChineseDigits.parse(text) ?? -1)   // 「八十一」→ 81
}
try recognizer.start()
```

Add `NSMicrophoneUsageDescription` to your `Info.plist`.

### Architecture (streaming partial → silence detection → final pass)

```
AVAudioEngine tap → 16 kHz mono Float32 → RMS voice detection (threshold 0.0025)
                                            │
             ┌──────────────────────────────┴──────────────┐
        speech starts                                  speech ends (+0.75 s)
             ▼                                             ▼
  live streaming Zipformer                      pass 2: offline Paraformer (if present)
  acceptWaveform → decode                               ↓ empty / not configured
  → partial → onPartial                        fresh-stream re-decode (decodeBuffer) + 0.8 s tail
                                                       │
                                                       ▼
                                                onFinal (same text within 3 s de-duplicated)
  22 s ring buffer of post-gain 16 kHz samples: pre-roll, final span and run-on clamping
```

Details that were learned on real devices (all commented in the code):

1. `AVAudioSession` uses `.measurement` (raw mic); `.voiceChat` AEC/AGC squashes short digits
2. **Input-format guard**: the system/route can silently change the mic format → validate the `AVAudioConverter` on every buffer and rebuild it when it changes
3. **Fresh live stream per utterance** (`recreateStream`) + 0.5 s pre-roll: long-lived streams occasionally produce nothing for a whole utterance
4. **Adaptive gain**: target RMS 0.06, up to 8×, clamped to ±1
5. **Safety nets**: partial unchanged for 0.9 s is finalized as-is (very short syllables never trip the engine endpoint rule); 2 s without speech resets the stream (prevents two utterances merging)
6. **Run-on speech** (<0.75 s gap): the previous utterance's final pass runs before the new utterance starts
7. `stop()` deliberately does not call `setActive(false)` (shared session; it would silence the rest of the app)

### Models

`scripts/download_models.sh [dest, default Models/]` fetches from the official sherpa-onnx GitHub releases (no model files in this repo):

| Folder | Model | Size | Role |
|---|---|---:|---|
| `streaming/` | `sherpa-onnx-streaming-zipformer-multi-zh-hans-int8-2023-12-13` | 62 MB | pass 1 live streaming (and final fallback) |
| `offline/` | `sherpa-onnx-paraformer-zh-small-2024-03-09` | 78 MB | pass 2 offline whole-utterance final |
| `hotwords.txt` | copy of the repo's `hotwords.txt` | 40 B | digit hotwords 一…十 |

The runtime binaries come from `Package.swift` `binaryTarget`s pointing at the official releases (sherpa-onnx v1.13.8 iOS static / onnxruntime 1.28.2 iOS static).

### Performance (measured in 9x9)

Source: 9x9 `DEVELOPMENT_LOG.md`, 2026-11-12 (“three-platform WAV stability test”). 67 WAV files decoded directly (no microphone), 3 runs per platform, identical text across runs:

| Platform · model | TTS 31 answers | real /play/ 7 | real /voice/ 9 | latency · TTS | latency · real |
|---|---:|---:|---:|---:|---:|
| iPhone 14 · streaming Zipformer multi-zh-hans int8 (same as pass 1) | 93.5% (29/31) | 85.7% (6/7) | 88.9% (8/9) | 78.6 ms | 110 / 186 ms |
| Mac M3 Max · Paraformer-zh-small int8 (same as pass 2) | 100% | 42.9% (3/7) | 55.6% (5/9) | 13.1 ms | 18 / 32 ms |

- 20 negative TTS samples: 100% rejected on iPhone
- Paraformer is perfect on clean TTS, the streaming Zipformer wins clearly on real recordings — hence the two-pass combination instead of one model
- Latency = decode time for the same WAV batch (no microphone capture)

### Used by

- [9x9: Times Tables Math Game](https://apps.apple.com/app/id6822958189) — the “say the answer, take the shot” times-tables game; this pipeline is its iOS speech input
- Free browser practice for the same times tables (no install, Web Speech API): <https://vsoho.work/times-tables/>

### License

- This repo: MIT (see `LICENSE`)
- `Sources/DigitsASR/SherpaOnnx.swift`: vendored copy of the official `swift-api-examples/SherpaOnnx.swift` v1.13.8 (Apache-2.0, Xiaomi Corporation) with a few patches (see the file header)
- [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx): Apache-2.0; [onnxruntime](https://github.com/microsoft/onnxruntime): MIT; models from the sherpa-onnx `asr-models` release (Apache-2.0)
