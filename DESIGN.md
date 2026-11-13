# macOS 快捷键语音输入设计

应用面向 Apple Silicon Mac。在输入框中按全局快捷键说话，结束后自动填入转写文本。菜单栏显示听写状态，可切换本地 SenseVoice Small、千问 Token Plan、千问按量付费和 DeepSeek ASR，也可修改快捷键。

## 听写体验

| 场景 | 行为 |
| --- | --- |
| 按键切换 | 默认模式。按一次开始录音，再按一次结束。 |
| 按住说话 | 按下开始，松开结束。单键 Command 按住约 0.2 秒开始录音。与按键切换共用同一条听写流程。 |
| 录音与处理 | 每次只处理一段录音。录音满 120 秒自动进入识别，此后松开 Command 不取消。按 Esc 可取消录音或识别。菜单栏显示空闲、录音、识别或写入状态。 |
| 写入文字 | 结果就绪时读取当前焦点，在可编辑位置按普通粘贴语义插入纯文本。只做输入动作，发送由用户自己触发。 |
| 没有可编辑焦点 | 自动复制结果，用户可点进输入框后手动粘贴。 |
| 无法自动写入 | 菜单和系统日志显示失败原因。菜单栏的「复制上次结果」可取回最近一次成功转写，即使自动粘贴失败。空录音、识别失败或取消保留此前的结果。应用退出时清除内存中的结果。 |

录音使用系统默认麦克风。空闲时可在菜单栏切换识别来源或修改快捷键。触发模式仍通过识别设置选择。

## 语音识别

| 选项 | 请求与数据去向 |
| --- | --- |
| 本地 SenseVoice Small，默认 | 缺模型时引导下载，安装后在本机推理。 |
| 千问 Token Plan | 停止录音后，通过套餐语音端点提交音频。 |
| 千问按量付费 | 停止录音后，通过配置的按量端点提交音频。 |
| DeepSeek ASR | 停止录音后，将 16 kHz 单声道 PCM WAV 提交到官方接口的 `file` 表单字段。 |

本地模型使用 sherpa-onnx 的 SenseVoice Small INT8 ONNX 发行包，通过 Swift 调用 C API，在 Apple Silicon CPU 上推理。下载经用户点击触发，校验固定发行包的 SHA-256 后，将 `model.int8.onnx` 和 `tokens.txt` 解压到所选目录下的临时目录，再移动缺少的模型文件。已有可用模型和目录内的其他文件均保留。 [sherpa-onnx SenseVoice 文档](https://k2-fsa.github.io/sherpa/onnx/sense-voice/) · [SenseVoice C API](https://k2-fsa.github.io/sherpa/onnx/sense-voice/c-api.html)

云端识别使用独立的 DashScope HTTP 请求。将录音转成 16 kHz、单声道、16 位 PCM WAV，以 Base64 Data URI 写入 `input_audio.data`，设置音频格式，读取最终的 `output.text`。本地与云端共用「结束后出字」的交互。 [千问非实时语音识别 HTTP API](https://platform.qianwenai.com/docs/api-reference/speech-recognition/qwen-audio-asr/http-api)

## 配置与迁移

桌面应用从系统偏好读取当前来源、触发模式、快捷键和自定义模型目录。模型目录默认为 `~/Library/Application Support/audio_input/models/sensevoice-small/`，空闲时可切换，下一次本地听写使用新目录。各云端来源的 API Key 和 Base URL 保存在各自的 JSON 文件中。千问第一次读取时尝试静默导入旧钥匙串记录。DeepSeek 固定使用官方地址。CLI 可读取显式传入的进程环境变量。

两套云端配置共用 `qwen-audio-3.0-asr-flash`。Base URL 使用 HTTPS，兼容路径 `/compatible-mode/v1` 转换为 `/api/v1`，保留所填主机。测试转写使用随应用附带的公开短句。配置和识别错误显示在设置或菜单中，失败时保留当前来源。

## 代码架构

采用单个 Swift 可执行 target，使用本机已有的 SwiftPM 构建。用一个脚本将产物和 `Info.plist` 打成 `.app`。AppKit 提供事件循环，`LSUIElement` 隐藏 Dock 图标，固定 bundle ID，重复本机签名时沿用同一签名身份。麦克风使用声明放在 `Info.plist`，跨应用写入使用辅助功能权限。 [SwiftPM 构建文档](https://www.swift.org/documentation/server/guides/building.html) · [Apple LSUIElement](https://developer.apple.com/documentation/bundleresources/information-property-list/lsuielement) · [Apple 麦克风权限](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos)

组合快捷键用 Carbon 的 `RegisterEventHotKey`，单键 Command 用 Quartz 只读事件监听。Esc 只在录音和识别时注册。Command 手势的打断只允许取消录音，Esc 仍能取消正在进行的识别。用 AVAudioEngine 采集麦克风，AVAudioConverter 输出 16 kHz 单声道 Float32 样本。SwiftPM 静态链接 sherpa-onnx 2.0.1 的 macOS ARM64 ASR 静态库及同包 ONNX Runtime。千问用 URLSession 请求，WAV 编码留在千问实现内。 [Apple AVAudioConverter](https://developer.apple.com/documentation/avfaudio/avaudioconverter) · [sherpa-onnx 2.0.1](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.1)

| 文件 | 职责 |
| --- | --- |
| `App.swift` | 入口、事件循环、权限检查。读取配置，组装听写、全局快捷键和菜单栏。 |
| `StatusMenu.swift` | 显示听写状态，提供复制上次结果、识别来源和快捷键设置。 |
| `DictationController.swift` | 管理一次听写的生命周期、超时、取消和最近结果。入口调用 `start()`、`stop()` 和 `cancel()` 驱动状态。 |
| `HotKey.swift` | 注册组合键、监听单键 Command，把按键和手势打断交给听写入口。 |
| `AudioRecorder.swift` | 管理麦克风和音频转换，停止后交出一段样本。 |
| `SenseVoiceRecognizer.swift` | 解析模型路径，在后台串行复用识别器，每段创建并释放自己的识别流。 |
| `TextInserter.swift` | 检查当前焦点，执行粘贴并恢复剪贴板。 |
| `Configuration.swift` | 保存识别选项及默认值，读写本地千问配置。 |
| `RecognitionSettings.swift` | 管理来源配置、模型目录选择、下载进度和测试转写。 |
| `SenseVoiceModel.swift` | 检查、下载、校验和安装本地模型。 |
| `QwenRecognizer.swift`、`DeepSeekRecognizer.swift` | 负责各云端来源的认证、请求和转写解析，共用 WAV 编码。 |

Swift 文件都放在 `Sources/AudioInput/` 下。录音器和写入器直接使用具体类型。识别只需要一个入口 `([Float]) async throws -> String`，由 `App.swift` 根据配置传入本地或云端方法。控制器始终拿同样的样本、接同样的文本，也可以传入一个固定结果验证流程。

控制器在主线程依次更新空闲、录音、识别和写入状态。停止时立即释放麦克风，进入识别时取得当前识别闭包。音频设备变更导致引擎停止时，录音器最多重启三次，按实际输入格式转换并保留已录样本；无法恢复时，结束录音并识别已录内容，没有可用样本则报告错误。取消、锁屏或退出后丢弃迟到的结果。本地 C 调用若已开始则等待它在后台返回，同一识别器串行使用。云端请求可以取消，超时为 15 秒。空音频、空转写和识别错误统一报告给调用方。

状态和最近结果由控制器提供只读访问。状态回调更新菜单栏图标和系统日志。写入期间暂停手动复制，正常退出等剪贴板收尾后执行。入口在空闲时切换识别来源或保存云端配置和快捷键；快捷键注册失败时保留原组合。

结果就绪后先缓存可复制文本，再通过辅助功能检查前台应用和焦点。可确定焦点可编辑时，暂存剪贴板并模拟一次 Command-V，发送前复查前台和焦点，避免把事件送到检查后才切换过去的应用。没有可编辑焦点时，将结果留在剪贴板供手动粘贴，包括焦点在密码框或只读位置时。自动粘贴后，只在剪贴板仍由本次粘贴占用时恢复原内容，保留用户随后复制的数据。对无法确认插入成功的应用，菜单栏仍保留结果，避免自动重发造成重复。 [Apple 前台应用 API](https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication) · [Apple 辅助功能 API](https://developer.apple.com/documentation/applicationservices/1462085-axuielementcopyattributevalue) · [Apple 剪贴板变更计数](https://developer.apple.com/documentation/appkit/nspasteboard/changecount)

## 验收

- 按 README 运行自检和固定 WAV 转写。自检不需要录音权限或云端凭证。
- 桌面验证两种快捷键与触发模式、120 秒上限、Esc 取消、蓝牙设备切换、当前焦点粘贴和失败后手动复制。
- 本地设置验证选择已有模型、重启后保留目录和恢复默认。云端用设置中的「测试转写」分别检查两种配置。
