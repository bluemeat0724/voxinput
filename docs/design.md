# VoxInput 产品与系统设计

本文说明预发行版 v0.4.0 中的产品决策。对应应用为 VoxInput.app，发布包为 `VoxInput-0.4.0-macOS-arm64.dmg`。界面见 [界面与状态](ui.md)。构建与验证见 [构建与验证](development.md)。更早的 v0.1.0、v0.2.0 和 v0.3.0 预发行包仍名为 AudioInput，资产文件名是 `AudioInput-*.dmg`，说明见文末。

## 产品范围

应用是菜单栏听写工具，不是带可编辑草稿区的独立编辑器。Dock 图标隐藏。录音使用系统默认麦克风。每次只处理一段录音。空闲时可切换识别来源或修改快捷键。触发模式在「服务设置」中选择。

写入只做输入动作，发送由你自己触发。不能保证所有应用都暴露足够的辅助功能信息，因此不能保证自动写入或自动替换在每个输入框都成立。

## 听写与写入

默认模式是按键切换：按一次开始录音，再按一次结束。按住说话模式是按下开始、松开结束。单独的 Command 键需按住 200 毫秒后开始录音。两种模式共用同一条听写流程。

录音满 120 秒后自动进入识别，此后松开 Command 不会取消。按 Esc 可取消录音、识别或正在进行的补充识别。Command 手势的打断只允许取消录音。菜单栏显示空闲、录音、识别或写入状态。底部还会显示简短状态浮层。空闲时可在本次运行内查看、复制和清空上一次非空识别文本。退出后不再保留。

识别到音频但没有可用文本时，应用静默回到空闲，不显示失败状态。此前保留的最近文本不清空。无法自动写入时，菜单和系统日志显示失败原因。听写失败不再弹出会抢焦点的系统对话框。菜单里个别操作失败仍可能使用警告框，例如复制失败或无法切换识别来源。不另发系统通知。

结果就绪时，应用读取当前焦点，在可编辑位置按普通粘贴语义插入纯文本。可确定焦点可编辑时，暂存剪贴板，优先调用目标应用菜单中的粘贴动作。没有可用菜单动作时，使用独立事件源模拟一次 Command-V。发送前复查前台和焦点，避免把事件送到检查后才切换过去的应用。没有可编辑焦点时，包括焦点在密码框或只读位置时，结果留在剪贴板，供你进入输入框后手动粘贴。自动粘贴后，只在剪贴板仍由本次粘贴占用时恢复原内容，保留你随后复制的数据。取消、锁屏或退出后丢弃迟到的结果。

普通粘贴没有送达确认。应用会在提交后 0.8 秒内，按 70 毫秒间隔异步轮询辅助功能读回，不阻塞主线程，也不用单次固定等待做最终判断。若能证明文本已落入预期的 UTF-16 范围，才视为已确认，并记下可安全替换的凭据。字段其余部分后来又多出后缀，仍可确认。目标一直不可读时，只短暂提示已提交输入，不说已经输入，也不弹出无法确认的警告。焦点已变、读回与插入结果不符，或可读字段一直未变时，同样不说已经输入。已发出粘贴时只提示已提交输入。未写入则可不提示，或只说未完成。不因确认失败再次粘贴。不使用退格或 Command-Z 删字。剪贴板占用会保持 0.2 秒，到期后释放。较新的一次听写不会被上一次迟到的回调覆盖。

[Apple 前台应用 API](https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication) · [Apple 辅助功能 API](https://developer.apple.com/documentation/applicationservices/1462085-axuielementcopyattributevalue) · [Apple 剪贴板变更计数](https://developer.apple.com/documentation/appkit/nspasteboard/changecount)

## 语音识别

可选来源如下。

- 本地模型。macOS 14 起默认 SenseVoice Small Core ML INT8，并开启数字格式化和标点。也可选择 SenseVoice ONNX INT8，或 Qwen3-ASR 0.6B INT8。macOS 13 默认使用 ONNX。
- 千问 Token Plan。停止录音后，通过套餐语音端点提交音频。
- 千问按量付费。停止录音后，通过配置的按量端点提交音频。
- DeepSeek ASR。停止录音后，将 16 kHz 单声道 PCM WAV 提交到官方接口的 `file` 表单字段。

Core ML 在 CPU 上做音频预处理，通过 `cpuAndNeuralEngine` 执行 SenseVoice INT8 编码。前处理每次最多接收 30 秒音频。较长录音在每个切分点前两秒内选低能量位置，连续转写并拼接。应用启动时若处于本地模式，或后来切到本地，或模型安装完成后，会在后台预热 Core ML。预热期间、模型缺失或运行失败时，使用已安装的 SenseVoice ONNX INT8。ONNX 模型通过 sherpa-onnx 在 CPU 上运行。下载由你点击触发，校验固定模型文件或发行包的 SHA-256，在临时目录准备完整文件，再安装缺少的文件。 [SenseVoice Core ML](https://huggingface.co/FluidInference/sensevoice-small-coreml) · [sherpa-onnx SenseVoice](https://k2-fsa.github.io/sherpa/onnx/sense-voice/)

云端识别使用独立的 DashScope HTTP 请求。将录音转成 16 kHz、单声道、16 位 PCM WAV，以 Base64 Data URI 写入 `input_audio.data`，设置音频格式，读取最终的 `output.text`。两套千问配置共用 `qwen-audio-3.0-asr-flash`。本地与云端共用「结束后出字」的交互。 [千问非实时语音识别 HTTP API](https://platform.qianwenai.com/docs/api-reference/speech-recognition/qwen-audio-asr/http-api)

千问请求与资源超时为 15 秒。DeepSeek 请求超时为 60 秒，资源超时为 120 秒。云端请求可以取消。更早文档曾把云端超时写成统一的 15 秒，与 DeepSeek 实现不一致，这里按源码记录。

## 配置与权限

桌面应用从系统偏好读取当前来源、触发模式、快捷键、本地模型选择、补充服务和边缘光效开关。三个模型在 `~/Library/Application Support/audio_input/models/` 下分别使用 `sensevoice-small-coreml-int8`、`sensevoice-small` 和 `qwen3-asr-0.6b-int8`，也各自保留自定义目录。首次升级到支持 Core ML 的版本会选用 Core ML 并启用 ITN，之后保留你的选择。空闲时可切换，下一次本地听写使用新选择。

各云端来源的 API Key 和 Base URL 保存在各自的 JSON 文件中。千问第一次读取时尝试静默导入旧钥匙串记录。DeepSeek 固定使用官方地址。CLI 可读取显式传入的进程环境变量。环境变量名以 `AUDIO_INPUT_` 为前缀，完整列表见 [构建与验证](development.md)。

Base URL 使用 HTTPS。兼容路径 `/compatible-mode/v1` 会转换为 `/api/v1`，并保留所填主机。各来源的测试转写使用随应用附带的公开短句，显示调用识别器到收到结果的耗时。本地测试复用所选模型、目录和 SenseVoice 的 ITN 设置。首次测试耗时包含模型加载。配置和识别错误显示在设置或菜单中。失败时保留当前来源。

正式版 `VoxInput.app` 使用 `local.audio-input`，开发版 `VoxInput 开发版.app` 沿用原验证版的 `local.audio-input.phase1-check`。各自在固定路径安装并复用原签名证书。两个版本的偏好设置独立，共用本地模型和服务配置。跨应用写入需要辅助功能权限，录音需要麦克风权限，输入监控按单独 Command 快捷键的提示授权。 [构建与验证](development.md)

如果本机「应用程序」里已经有 AudioInput.app，不要同时再放一份 VoxInput.app。两者使用相同的 Bundle ID，并排安装会在 Finder 中出现两个应用。构建脚本不会删除或移动 `/Applications` 中已有的应用。显示名和安装路径变化后，系统仍可能再次询问权限。这条从 AudioInput.app 换到 VoxInput.app 的升级路径尚未按发行安装步骤单独实测。

## 补充识别

仅本地听写结果可重识别。补充服务默认关闭，在「服务设置」中选择已保存的线上服务，不改变当前识别来源。成功的本地听写在内存中保留最近一段音频，默认 5 分钟。新录音、锁屏、休眠或退出后清除，不写入磁盘。

默认的按键切换模式下，若当前有可重识别的本地录音，并且已经配置补充服务，第一次按下会先等待 300 毫秒，以区分双击。双击把上一段音频交给补充服务。超时则开始新录音。没有可用录音时，手感与原来相同。这 300 毫秒的等待窗口内，不会出现录音浮层或屏幕光效。按住说话模式不使用双击，补充识别通过菜单「用补充服务重新识别」触发。Esc 也可取消正在进行的补充识别。

触发时重新加载并校验配置，把同一段音频交给该线上语音识别服务，而不是对本地文本做润色。先等线上成功，再决定是否写入。比较对象是该次保留的原始本地识别结果，不是输入框里后来改过的文本。两边都先去掉首尾空白和换行，再用 Swift 字符串相等判断，也就是 Unicode 规范等价。标点、大小写或内部空格不同即视为不同，也不做语义相同判断。

结果一致时，在任何选区、写入或剪贴板操作之前结束，并提示识别结果一致。结果不同时才尝试替换原文，绝不先删除，也不用退格或 Command-Z。只有前台进程、输入元素和刚插入文本都仍能对上时，才自动替换。设置选区后，短暂轮询并核对焦点、输入内容和选区。核对通过后，若选中文本属性可写，则直接写入并读回确认。若直接写入回报成功，但在时限内读回仍能证明原文和周围文本都未变、目标仍相同，并且当前选区仍是这次设置的范围，则再对该选区做一次定向粘贴并再次读回。焦点已变、字段不可读、你改过字、任务已取消，读回已显示部分写入或写入成功，或选区已不再属于这次操作时，不再粘贴，以免重复或覆盖。若系统只报告选区可写，一开始就走定向粘贴。直接设置选中文本不能只凭设置成功就当作已替换。写成功并读回确认后，把光标收起到新文本末尾，范围按 UTF-16 计算。已确认写入但只是光标未能收起，仍视为已用补充结果替换。

替换中止或写入失败时，仅在同一目标、当前选区仍属于这次操作、并且原文也未变时，才尝试恢复替换前的选区。若你已改选或改字，或焦点已变，不再改选区，也不盲目收起。已发出写入但辅助功能未能确认时，只短暂显示已提交替换，不说已替换，也不弹出无法确认的警告。未发出替换时不说已替换，可短暂显示未替换。无法确认时，不把原文说成仍保留，也不收起选区来掩盖未替换。菜单仍可复制上次结果。取消、失败、超时、空结果或乱序的晚到结果不得写回，也不得提示为结果一致。公开日志只记录补充服务名、请求是否返回、取消、比较为相同或不同、写入路径、是否回退、确认子原因，以及替换成功或降级原因类别，不含识别文本、音频或密钥。补充识别未得到文本时提示失败，并保留原文。触发补充识别会再次把音频发送到所选云端服务。

你已在本机真实输入框中确认：本地听写写入成功后，用补充服务双击重识别，并成功替换原文。这是你的实测，不是注入自检，也不能推广为所有应用都能替换。

## 状态反馈

应用使用默认底部居中的非激活浮层，以及可选的低透明边缘光效。浮层只描述执行状态，不展示转写正文，也不提供操作提醒。可以拖动浮层，并记住相对所在屏幕的位置。状态切换不会把位置弹回默认处。背景比完全实心更透明，文字和图标保持清晰。听写失败时，完整原因仍写入菜单和系统日志。具体文案、消失时间和光效条件见 [界面与状态](ui.md)。

## 程序结构

应用采用单个 Swift 可执行 target，使用本机已有的 SwiftPM 构建，再用脚本将产物和 `Info.plist` 打成 `.app`。AppKit 提供事件循环，`LSUIElement` 隐藏 Dock 图标。 [SwiftPM 构建文档](https://www.swift.org/documentation/server/guides/building.html) · [Apple LSUIElement](https://developer.apple.com/documentation/bundleresources/information-property-list/lsuielement) · [Apple 麦克风权限](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos)

组合快捷键用 Carbon 的 `RegisterEventHotKey`。单键 Command 用 Quartz 只读事件监听。Esc 在录音、识别和补充识别时注册。用 AVAudioEngine 采集麦克风，AVAudioConverter 输出 16 kHz 单声道 Float32 样本。SwiftPM 静态链接 sherpa-onnx 2.0.1 的 macOS ARM64 ASR 静态库及同包 ONNX Runtime。千问用 URLSession 请求，WAV 编码留在千问实现内。 [Apple AVAudioConverter](https://developer.apple.com/documentation/avfaudio/avaudioconverter) · [sherpa-onnx 2.0.1](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.1)

| 文件（相对于 `Sources/AudioInput/`） | 职责 |
| --- | --- |
| `App.swift` | 入口、事件循环、权限检查。读取配置，组装听写、全局快捷键、菜单栏和反馈。 |
| `UI/StatusMenu.swift` | 显示听写状态，提供识别来源、补充识别和快捷键设置。 |
| `Dictation/DictationController.swift` | 管理一次听写的生命周期、超时、取消和最近结果。入口包括 `start()`、`stop()`、`cancel()` 和 `refine()`。 |
| `Dictation/HotKey.swift` | 注册组合键、监听单键 Command，把按键和手势打断交给听写入口。 |
| `Dictation/AudioRecorder.swift` | 管理麦克风和音频转换，停止后交出一段样本。 |
| `Recognition/LocalRecognizer.swift` | 解析模型路径，在后台串行复用识别器，每段创建并释放自己的识别流。 |
| `Insertion/TextInserter.swift` | 检查当前焦点，执行粘贴或安全替换，并恢复剪贴板。 |
| `Insertion/InsertionConfirmation.swift` | 根据辅助功能读回判断写入是否已落入预期范围。 |
| `Insertion/InsertionSafety.swift` | 计算插入范围，并在确认原文位置后执行替换。 |
| `Configuration.swift` | 保存识别选项及默认值，读写本地千问配置。 |
| `UI/RecognitionSettings.swift` | 管理来源配置、模型目录选择、补充服务、下载进度和测试转写。 |
| `Recognition/SenseVoiceCoreML.swift` | 复用 Core ML 模型，分段识别较长录音。 |
| `Recognition/LocalModel.swift` | 检查、下载、校验和安装本地模型。 |
| `Recognition/QwenRecognizer.swift`、`Recognition/DeepSeekRecognizer.swift` | 负责各云端来源的认证、请求和转写解析，共用 WAV 编码。 |
| `Enhancement/RefineTake.swift`、`Enhancement/RefineGesture.swift`、`Enhancement/SupplementRecognition.swift` | 负责补充录音的有界保留、双击消歧，以及补充识别的配置加载与写回。 |
| `UI/FeedbackState.swift`、`UI/FeedbackPresenter.swift`、`UI/StatusOverlay.swift`、`UI/ScreenGlow.swift` | 负责统一可见状态、底部浮层和可选光效。边缘光效只作用在目标显示屏上，不申请屏幕录制权限。 |

录音器和写入器直接使用具体类型。识别只需要一个入口 `([Float]) async throws -> String`，由 `App.swift` 根据配置传入本地或云端方法。控制器始终拿同样的样本、接同样的文本，也可以传入一个固定结果验证流程。

控制器在主线程依次更新空闲、录音、识别和写入状态。停止时立即释放麦克风，进入识别时取得当前识别闭包。音频设备变更导致引擎停止时，录音器最多重启三次，按实际输入格式转换并保留已录样本。无法恢复时，结束录音并识别已录内容；没有可用样本则报告错误。本地 C 调用若已开始，则等待它在后台返回，同一识别器串行使用。空音频和识别错误报告给调用方。识别到有效音频但没有可用文本时，静默回到空闲状态。

状态回调更新菜单栏图标、状态浮层和系统日志。正常退出等剪贴板收尾后执行。入口在空闲时切换识别来源，或保存云端配置和快捷键。快捷键注册失败时保留原组合。

## 更早的预发行版

v0.1.0、v0.2.0 和 v0.3.0 的产品名、包名和可执行文件名都是 AudioInput，构建产物为 `AudioInput.app`。这些标签对应的发布资产仍是 `AudioInput-*.dmg`，并作为预发行版保留。v0.3.0 对应提交 `499b726`。那些版本没有补充识别、写入确认、底部状态浮层或产品更名。文档目录是在 v0.4.0 整理时从根目录 `DESIGN.md` 迁过来的，不再恢复 `design/` 或根目录设计文档。
