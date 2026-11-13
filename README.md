# AudioInput

在 Apple Silicon Mac 上用全局快捷键录音，用本地 SenseVoice Small 或千问转写，再写入当前输入框。应用在菜单栏运行。

## 安装

在 [GitHub Releases](https://github.com/bluemeat0724/audio_input/releases) 下载对应版本的 `.dmg`，打开后将 `AudioInput.app` 拖到「应用程序」。安装包适用于 Apple Silicon Mac（macOS 13 或更新版本）。首版是未经过 Apple 公证的预发行版，macOS 可能阻止打开。本地识别模型可在应用内另行下载。

## 构建和启动

需要 Apple Silicon、macOS 13 或更新版本，以及 Swift 6 工具链。

```sh
sh scripts/setup.sh
sh scripts/create-signing-identity.sh
sh scripts/build-app.sh
open .build/AudioInput.app
```

AudioInput 空闲时在菜单栏显示单色 V，听写时切换为相应的状态图标。点开图标可以查看当前状态、切换识别来源、修改快捷键和退出。听写结束后即可修改设置，菜单中的选择立即生效并保存。

首次启动时，在系统设置中为 AudioInput 开启「麦克风」和「辅助功能」。在文本编辑器里放好光标，按 `Control–Option–空格` 开始录音，再按一次结束。录音或识别时按 Esc 取消。

在菜单里打开「修改快捷键…」，按住修饰键并按下字母、数字或空格，即可预览组合。按回车保存，按 Esc 取消。「恢复默认」可预览默认组合，确认后保存。

也可以单按并松开左或右 Command，分别保存为单键快捷键。切换模式下，单独松开该键时触发。按住说话模式下，按住约 0.2 秒开始录音，松开识别。用 Command 搭配其他键时，不会提交听写。若系统要求，请在「隐私与安全性 → 输入监控」允许 AudioInput。

每次最多录音 120 秒，到时自动识别。若仍按住 Command，之后松手不会取消；需要取消时按 Esc。

听写完成时，如果没有可编辑的输入框获得焦点，结果会自动复制到剪贴板。点进目标输入框后按 `Command–V` 即可粘贴。也可以从 AudioInput 菜单选择「复制上次结果」。退出后，应用不再保留最近一次结果。

连接蓝牙耳机时，应用仍使用 macOS 的默认输入。音频切换期间可能漏录一小段；若耳机麦克风不稳定，可在「系统设置 → 声音 → 输入」选 Mac 内建麦克风，输出继续使用耳机。

签名初始化只需运行一次。它在当前用户的默认钥匙串创建 AudioInput 专用签名身份。以后构建复用该身份，保留 macOS 授权所依据的应用身份。若钥匙串询问是否允许 `codesign` 使用签名私钥，可选「始终允许」让后续构建直接签名。也可以用 `AUDIO_INPUT_SIGNING_IDENTITY` 指定已有证书的 SHA-1 指纹，每次构建使用同一身份。

重新构建前先退出 AudioInput。首次从临时签名迁移时，在「系统设置 → 隐私与安全性 → 辅助功能」移除旧条目，添加新版 `.build/AudioInput.app` 并授权。若 macOS 提示访问麦克风或读取已有云端配置，按提示授权即可。

## 识别设置

菜单中的「识别设置…」可配置识别来源，并切换「按一下开始／结束」和「按住说话」。

「本地模型」中的「启用数字格式化和标点（ITN）」默认开启，对应 SenseVoice 的 `use_itn` 参数。关闭后，数字可能以汉字输出。应用原样写入识别结果。

- **本地 · SenseVoice Small**：在「识别设置 → 本地模型」可以选择模型目录，或恢复默认的 `~/Library/Application Support/audio_input/models/sensevoice-small/`。选择直接包含 `model.int8.onnx` 和 `tokens.txt` 的目录即可复用已有模型。目录没有模型时，可点击「下载模型」安装到该目录，安装包约 155 MB。安装后可断网使用。开发脚本 `sh scripts/setup.sh --model` 仍安装到默认目录。
- **千问 · Token Plan** 与 **千问 · 按量付费**：分别填写 API Key 和 Base URL，点击「测试转写」可验证当前输入。听写会把录音发送到配置的服务，测试则发送应用自带的示例音频。请只填写信任的 Base URL。保存后可在菜单中直接切换，当前来源会在重启后保留。
- **DeepSeek ASR**：从菜单栏选「DeepSeek ASR」，填写 DeepSeek API Key 后可测试转写，再点「保存并切换」。录音结束后发送至 DeepSeek 官方接口，自动识别语种。 [DeepSeek 语音识别文档](https://api-docs.deepseek.com/zh-cn/guides/asr)
- 云端配置以明文 JSON 保存在 `~/Library/Application Support/audio_input/profiles/`，文件权限为 `0600`。首次读取时会尝试静默导入以前保存在钥匙串中的配置。若旧配置无法读取，在界面中重新填写并保存即可。Base URL 可用 ASR 的 `/api/v1` 或兼容接口的 `/compatible-mode/v1`。使用工作空间 Key 时请填写该工作空间提供的 Base URL。

[千问语音 API](https://platform.qianwenai.com/docs/api-reference/speech-recognition/qwen-audio-asr/http-api) · [Token Plan 语音 API](https://platform.qianwenai.com/docs/token-plan/best-practices/speech-recognition)

## 本地检查

```sh
sh scripts/setup.sh --model
bin=.build/AudioInput.app/Contents/MacOS/AudioInput
model=.build/vendor/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17
"$bin" --transcribe "$model/test_wavs/zh.wav" "$model"
"$bin" --self-check
log stream --level info --predicate 'subsystem == "local.audio-input"'
```

固定 WAV 应转写为「开饭时间早上9点至下午5点。」自检覆盖应用图标、取消和写入、录音格式切换、模型文件复用、快捷键及模拟千问请求。

命令行转写可用进程环境变量指定云端配置。设 `AUDIO_INPUT_SOURCE=plan` 并提供 `DASHSCOPE_API_KEY_PLAN`、`DASHSCOPE_BASE_URL_PLAN`，或设 `AUDIO_INPUT_SOURCE=pay-as-you-go` 并提供 `DASHSCOPE_API_KEY`、`DASHSCOPE_BASE_URL`，也可设 `AUDIO_INPUT_SOURCE=deepseek` 并提供 `DEEPSEEK_API_KEY`。然后运行 `"$bin" --transcribe "$wav"`。CLI 直接读取进程环境，不加载配置文件。

随应用打包的测试音频是 Luilui6666 为 Lingua Libre 录制的普通话「你好」，按 CC0 提供，已转换为 16 kHz 单声道 PCM。[原始音频和许可](https://commons.wikimedia.org/wiki/File:LL-Q9192_(cmn)-Luilui6666-%E4%BD%A0%E5%A5%BD.wav)
