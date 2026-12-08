# VoxInput 构建与验证

本文说明 VoxInput 的开发、命令行和验证。日常开发从 [AGENTS.md](../AGENTS.md) 进入。签名、打包和发布见 [macOS 签名、打包与发布](release.md)。

## 构建

在 Apple Silicon Mac 上使用 Swift 6。从仓库根目录准备 sherpa-onnx 依赖。`setup.sh --model` 还会安装默认 SenseVoice ONNX 模型。

```sh
sh scripts/setup.sh
```

只验证编译与命令行时，直接构建 SwiftPM 产物。把模块缓存放在工作区内。

```sh
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
swift build -c release --manifest-cache local -debug-info-format none &&
bin_dir="$(swift build -c release --manifest-cache local --show-bin-path)" &&
"$bin_dir/VoxInput" --self-check
```

若受限执行环境报 `sandbox-exec: sandbox_apply: Operation not permitted`，可在现有外层沙箱中给两条 `swift build` 命令加 `--disable-sandbox`，处理 SwiftPM 无法启动嵌套沙箱的情况。涉及 App 资源、系统权限或跨应用操作时，使用固定路径的签名开发版。 [构建签名开发版](release.md#本机签名与开发版)

## 命令行

可执行文件的用法如下。包内也提供名为 `AudioInput` 的符号链接，指向同一个 `VoxInput` 二进制。

```sh
VoxInput --self-check
VoxInput --settings-ui-check
VoxInput --dictionary-ui-check
VoxInput --transcribe WAV [MODEL_DIRECTORY]
VoxInput --transcribe-batch WAV...
VoxInput --verify-coreml SHORT_WAV LONG_WAV
```

`--transcribe-batch` 用同一个本地模型连续转写多段 16 kHz 单声道 PCM WAV。每行 JSON 含路径、转写、实际使用的模型和识别耗时。耗时单位为秒。首段包含模型加载。

```sh
AUDIO_INPUT_LOCAL_MODEL=qwen3-asr-0.6b-int8 \
  "$HOME/Applications/VoxInput 开发版.app/Contents/MacOS/VoxInput" --transcribe-batch first.wav second.wav
```

`--verify-coreml` 通过听写控制器复测预热期间出字、Core ML 就绪后出字，以及 120 秒转写。短句需包含「你好」。长音频为正好 120 秒，且末尾为「你好」。

随包示例音频「你好」由 Luilui6666 为 Lingua Libre 录制，采用 CC0。[音频来源和许可](https://commons.wikimedia.org/wiki/File:LL-Q9192_%28cmn%29-Luilui6666-%E4%BD%A0%E5%A5%BD.wav)

## 环境变量

命令行读取下列进程环境变量。名称在产品更名后仍然不变。

- `AUDIO_INPUT_LOCAL_MODEL`：本地模型标识。可选 `sensevoice-small-coreml-int8`、`sensevoice-small` 或 `qwen3-asr-0.6b-int8`。
- `AUDIO_INPUT_MODEL_DIR`：自定义模型目录。`--transcribe` 也可以把目录作为第二个参数传入。
- `AUDIO_INPUT_USE_ITN`：设为 `0` 时关闭 SenseVoice 的 ITN。
- `AUDIO_INPUT_SOURCE`：`--transcribe` 的识别来源。可选 `local`、`plan`、`pay-as-you-go`、`deepseek` 或 `gemini`。默认 `local`。

当 `AUDIO_INPUT_SOURCE` 不是 `local` 时，`--transcribe` 还会读取对应云端凭证。千问使用 `DASHSCOPE_API_KEY_PLAN`、`DASHSCOPE_API_KEY`、`DASHSCOPE_ASR_BASE_URL`、`DASHSCOPE_BASE_URL_PLAN`、`DASHSCOPE_BASE_URL`，以及可选的 `DASHSCOPE_ASR_MODELS`。DeepSeek 使用 `DEEPSEEK_API_KEY`。Gemini 使用 `GEMINI_API_KEY` 和可选的 `GEMINI_ASR_MODELS`，默认模型为 `gemini-3.5-transcribe`。把凭据放在本机配置并传给进程。

## 验证

| 检查 | 何时运行 |
| --- | --- |
| `VoxInput --self-check` | 验证听写、取消、识别请求夹具、增强、写回和反馈逻辑。无需录音权限或云端凭证。从 `.app` 内运行时也检查 App 图标和菜单栏图标资源。 |
| `VoxInput --settings-ui-check` | 在 AppKit 会话里验证中英文设置页在最小窗口下的布局，以及长悬浮提示的换行。 |
| `VoxInput --dictionary-ui-check` | 修改词典界面后，在 AppKit 会话里验证键盘焦点、取消、保存和冲突提示。检查使用临时词典。 |
| `sh scripts/codex-context-probe/run.sh --self-check` | 修改 Codex 探针后，用当前分支构建的开发版检查会话链接解析和历史分页。自检使用夹具。入口仅在定义 `VOXINPUT_DEV` 的开发版中启用。 |

若 `--self-check` 在受限环境只报剪贴板写入失败，先在可访问 macOS 剪贴板服务的登录会话重跑。自检使用独立的临时剪贴板。若更改范围涉及录音授权、全局快捷键、目标应用焦点或写回，另用签名 `.app` 验证受影响路径，并记录目标应用、操作和结果。真实云端验证使用可外发的样本，并记录所用服务。

按改动范围选择桌面检查。

- 录音和快捷键。验证组合键与单独 Command、按键切换与按住说话、Esc、120 秒上限和音频设备切换。检查可编辑焦点下只粘贴一次，以及无可编辑焦点时的剪贴板回退。
- 识别与增强配置。验证自定义模型目录和配置在重启后保留，校验失败时保留最近一次有效配置。修改凭据保存时复用现有原子写入与文件权限。云端重识别与纠错各自运行，也要能在另一阶段失败时使用已有结果。 [配置和迁移](../Sources/AudioInput/Configuration.swift) · [增强编排](../Sources/AudioInput/Enhancement/SupplementRecognition.swift)
- 设置和反馈。验证键盘焦点、VoiceOver 标签、明暗外观及窄窗口滚动。浮层拖动或变更屏幕时保持输入焦点，错误详情留在菜单。按写入读回区分「已提交」与「已确认」。 [反馈状态](../Sources/AudioInput/UI/FeedbackState.swift)

## 写回回归检查

普通听写和增强替换都使用 `InsertionConfirmation`。核对每条路径的写前选区、写后读回以及调用方对未确认结果的处理。使用现有的可注入焦点、读回和时钟夹具，覆盖延迟、取消、焦点变化及清理。只有原值、目标和本次选区仍匹配时，增强才可在 AX 写入报成功但原文未变后发起一次定向粘贴。 [写入确认](../Sources/AudioInput/Insertion/InsertionConfirmation.swift) · [替换安全自检](../Sources/AudioInput/Insertion/InsertionSafetySelfCheck.swift)

修改确认逻辑时，单独核对以下输入。若现有自检未覆盖该场景，修复时加入对应夹具。

| 用例 | 预期 |
| --- | --- |
| 前值为「你好世界」、光标在开头，插入「你好」后仍读回「你好世界」。 | 判为原文未变，拒绝授予替换凭据；若真实单次写入得到「你好你好世界」，则正常确认。 |
| 选中「你好你好」并替换为「你好」。AX 报成功，字段和选区一直未变。 | 判为原文未变。通过安全检查后定向粘贴一次，只留下「你好」。 |
| 在「世界」前插入「你好」，读回「你好你好世界！」。 | 将重复读回留在未确认状态，拒绝授予替换凭据。 |
| 在同一位置插入一次「你好」，读回「你好世界！」。 | 首个预期范围内只有一份插入文本，尾部编辑可保留。 |
| 第一次读回旧选区，随后读到本次选区。 | 等待选区确认，只写入一次。超时或取消时，仅在原目标、原内容和操作选区仍匹配时恢复先前选区。 |

在真实编辑器的草稿中，保留听写位置前后文字，触发一次会改变结果的增强。检查新文字只出现一次、光标移到新文字末尾、前后文字完整。再测焦点变化、改字和取消后重试。旧任务的清理应保留用户的新选区、剪贴板内容及新任务状态。排查时查看 `Paste: path=menu` 或 `keyboard`、`selection-unconfirmed` 和 `confirmation`。 [取消与重试自检](../Sources/AudioInput/Enhancement/SupplementRecognitionSelfCheck.swift)

## 维护 Codex 探针

探针是开发版命令，目前独立于听写增强。运行 `sh scripts/codex-context-probe/run.sh` 后，在本机 Codex 测试会话的输入框按 `⌃⌥⌘J`，检查终端读回的轮次。用 `Ctrl+C` 退出。

若将探针接入增强，写回前核对会话 ID 与原输入目标。仅核对窗口和输入框会漏掉同一窗口内的会话切换。读取本机已完成轮次时过滤工具输出和附件，并保护用户后复制的内容。会话读取失败时继续普通纠错。发送上下文前应由用户启用该选项，并明确显示接收服务。 [探针实现](../Sources/AudioInput/Enhancement/CodexContextProbe.swift)
