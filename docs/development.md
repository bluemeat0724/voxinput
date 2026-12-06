# VoxInput 构建与验证

本文说明 VoxInput 的开发、打包和验证。产品决策见 [产品与系统设计](design.md)。日常使用下载包时，见 [README](../README.md)。

## 目录

| 路径 | 内容 |
| --- | --- |
| `Sources/AudioInput/` | 应用入口、共享配置、Swift 源码与内置预设。源码按听写、识别、增强、写入和界面归组。 [源码路径](design.md#程序结构) |
| `Sources/CSherpaOnnx/` | sherpa-onnx 的 C 模块声明。 |
| `scripts/` | 构建、签名和打包入口。`resources/` 包含打包配置、图标、示例音频和许可证。 |
| `docs/` | 产品设计、界面及开发文档。 |
| `benchmarks/` | 性能测试指南和报告。 [测试指南](../benchmarks/README.md) |
| `.build/` | SwiftPM 产物、`vendor/` 依赖和 `dist/` 发布文件。 |

## 构建

| 版本 | 固定运行路径 | Bundle ID |
| --- | --- | --- |
| VoxInput 开发版 | `~/Applications/VoxInput 开发版.app` | `local.audio-input.phase1-check` |
| VoxInput 正式版 | `/Applications/VoxInput.app` | `local.audio-input` |

使用 Swift 6 工具链。第一次准备依赖和签名身份。已有 `AudioInput Local Signing` 证书时，签名脚本会复用它。

```sh
sh scripts/setup.sh
sh scripts/create-signing-identity.sh
```

每次开发验证先退出正在运行的开发版。

```sh
sh scripts/build-app.sh
"$HOME/Applications/VoxInput 开发版.app/Contents/MacOS/VoxInput" --self-check
open "$HOME/Applications/VoxInput 开发版.app"
```

开发版沿用原「VoxInput 验证版」的 Bundle ID。日常调试、Gemini 验证和 Codex 上下文探针都使用这一个应用。两个版本的偏好设置分开，模型和服务配置共用 `~/Library/Application Support/audio_input/`。可用 `sh scripts/setup.sh --model` 安装默认 SenseVoice ONNX 模型。测试全局快捷键时只运行要验证的版本。

首次启动时，在「隐私与安全」按提示授权麦克风和辅助功能。辅助功能在新版 macOS 中显示为「设备控制和数据访问」。使用单独 Command 快捷键时，若应用提示需要输入监控，再到对应页面授权。旧实验包停用后，可按各自的 Bundle ID 清理授权，例如 `tccutil reset All local.audio-input.gemini-test`。日常重建复用固定路径、Bundle ID 和同一张签名证书。 [Apple 签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)

## 制作磁盘映像

打包命令独立构建并自检正式版。

```sh
sh scripts/package-dmg.sh
(cd .build/dist && shasum -a 256 -c VoxInput-0.4.0-macOS-arm64.dmg.sha256)
```

磁盘映像和对应的 `.sha256` 文件生成在 `.build/dist/`。版本号来自 `scripts/resources/Info.plist`。安装或升级时，先退出已安装的正式版，再从磁盘映像把 `VoxInput.app` 拖到「应用程序」并替换原文件。更早的预发行资产 `AudioInput-*.dmg` 保留在对应的 GitHub Release 中。

## 命令行

可执行文件的用法如下。包内也提供名为 `AudioInput` 的符号链接，指向同一个 `VoxInput` 二进制。

```sh
VoxInput --self-check
VoxInput --transcribe WAV [MODEL_DIRECTORY]
VoxInput --transcribe-batch WAV...
VoxInput --verify-coreml SHORT_WAV LONG_WAV
```

`--self-check` 不需要录音权限或云端凭证。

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
- `AUDIO_INPUT_SIGNING_IDENTITY`：构建和打包所用证书的 SHA-1 指纹。若有多张同名证书，用此变量指定之前使用的证书。

当 `AUDIO_INPUT_SOURCE` 不是 `local` 时，`--transcribe` 还会读取对应云端凭证。千问使用 `DASHSCOPE_API_KEY_PLAN`、`DASHSCOPE_API_KEY`、`DASHSCOPE_ASR_BASE_URL`、`DASHSCOPE_BASE_URL_PLAN`、`DASHSCOPE_BASE_URL`，以及可选的 `DASHSCOPE_ASR_MODELS`。DeepSeek 使用 `DEEPSEEK_API_KEY`。Gemini 使用 `GEMINI_API_KEY` 和可选的 `GEMINI_ASR_MODELS`，默认模型为 `gemini-3.5-transcribe`。把凭据放在本机配置并传给进程。

## 验证

`--self-check` 不需要录音权限或云端凭证。它覆盖听写流程中的取消与结果传递、静音回到空闲、可编辑焦点与剪贴板回退、音频格式变化和 120 秒上限、模型下载进度与目录复用、快捷键捕获，以及千问和 DeepSeek 的请求夹具。它还覆盖补充识别、写入确认和反馈策略，包括过期、缺失配置、双击与单击或按住模式不冲突、取消或失败不覆盖原文、乱序结果不写回、Unicode 插入范围，以及清洗后完全一致则不调用替换。插入确认自检使用可注入的读回、焦点和时序，并覆盖直接写入回报成功但原文未变时的安全定向粘贴回退、延迟确认不二次粘贴、焦点变化或你改字或取消后不重试，以及失败时只在选区仍属于这次操作时恢复、不扰动你的新选择。未确认的写入不会报成成功。反馈策略自检覆盖简短状态文案、阶段图标、录音时长格式、所有终态自动消失且无操作提醒或复制按钮。浮层布局自检覆盖默认底部居中、记住位置后尺寸变化时中心不跳回默认处，以及屏幕变化后仍约束在可见区域内。这些仍然不是真实的跨应用辅助功能验证。

你已在本机真实输入框中确认：本地听写写入成功后，用补充服务双击重识别，并成功替换原文。这是你的实测，不是注入自检，也不能推广为所有应用都能替换。

桌面验证仍需要覆盖两种快捷键与触发模式、120 秒上限、Esc 取消、蓝牙设备切换、当前焦点粘贴和无焦点时自动复制。本地设置应验证选择已有模型、重启后保留目录和恢复默认，并用「测试转写」检查各来源的转写结果和耗时。真实云端请求、各应用的自动粘贴，浮层的拖动、焦点、透明度和光效观感，以及从「应用程序」里的 AudioInput.app 升级到 VoxInput.app，不在自检范围内，也尚未全部做发行验收。

### 双击增强选中原文后未替换

2026-11-17 在 Codex 输入框复现。原听写已输入，双击后原文被高亮，浮层提示「原文选区未确认」。日志为 `selection-unconfirmed`，`failedStages=0`，确认增强结果在写入前的选区校验处被拦下。

v0.4.0（`66dcf3c`）已对写入后的文本读回做了限时轮询。这轮加强写入前的校验时，设置选区后立即只读一次。若辅助功能暂时仍返回旧选区或空值，替换就提前退出。稍后生效的选区会留下高亮。同样的时序问题出现在了写入前，原有的写后延迟测试覆盖不到这一步。早期日志把写前校验失败和写入失败合并为 `text-write-failed`，只能定位到回写阶段。

- 写入前和写入后都需要确认。请求选中原文一次，在限时等待期间继续核对焦点、内容和范围。读回匹配后才写入。检测到其他选区时停止。中止后，仅在原输入框、原内容和本次选区仍匹配时恢复先前的选区。
- 修改任何写回路径时，运行最终签名包的 `--self-check`。保留首次读回旧选区、下一次读到正确选区的用例，断言只写入一次。另核对超时、取消清理、等待期间改选，以及旧任务的清理无法覆盖新任务。 [写回自检](../Sources/AudioInput/Insertion/InsertionSafety.swift) · [取消与重试自检](../Sources/AudioInput/Enhancement/SupplementRecognition.swift)
- 实机从固定路径启动验证包并确认辅助功能授权。在 Codex 草稿中，用本地模型听写一段可稳定产生不同增强文本的样例，保留前后文字，等原文输入后双击。检查增强文本只出现一次、光标收起、前后文字完整。此次复测成功，直接写入和定向粘贴回退均记录了 `confirmation=confirmed`。

### 普通听写重复粘贴与原位置未确认

用户报告菜单中的识别结果只有一份，输入框出现两份。历史日志记录了一轮写入，结果为 `unverified reason=value-diverged`，随后增强因缺少已确认的位置而退出。历史重复送达的具体触发源尚未确定。

2026-12-03 调整为优先调用目标应用的菜单粘贴动作，键盘回退使用独立事件源，两条写入入口共用同一选择逻辑。发送后不再因一次中间读回立即结束确认，剪贴板至少保留 0.2 秒。自检覆盖中间内容随后稳定、出现两份文本，以及早期匹配后又出现重复。复测时同时检查一轮听写只出现一份文本、增强成功替换，以及日志中的 `Paste: path=menu` 或 `keyboard`。

同日，用户在最新验证版复测后确认听写和双击增强正常，未再发现上述问题。
