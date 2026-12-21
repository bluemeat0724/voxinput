<div align="center">
  <img src="scripts/resources/serif.png" width="128" height="128" alt="VoxInput" />
  <h1>VoxInput</h1>
  <p>
    适用于 Apple Silicon Mac 的轻量级菜单栏语音输入工具<br />
    Lightweight macOS menu bar dictation tool for Apple Silicon Macs
  </p>
  <p>
    <a href="#简体中文">简体中文</a> · <a href="#english">English</a>
  </p>
</div>

---

## 简体中文

**VoxInput** 是一款运行在 macOS 菜单栏的语音输入工具。按下快捷键即可开始说话，转写完成后自动将文字输入当前焦点输入框；当目标应用无法安全自动输入时，也可直接从剪贴板或菜单栏取回结果。

### 核心特性

- **中英文界面**：默认跟随 macOS，也可在「设置… → 通用 → 界面语言」即时切换中英文。
- **本地与云端双引擎识别**：支持离线本地模型（SenseVoice Core ML / ONNX、Qwen3-ASR）与云端 ASR 服务（千问、DeepSeek、Gemini），可在菜单栏随时切换。
- **灵活的触发方式**：默认使用 `Control-Option-空格` 切换开始/结束录音（最长 120 秒），也可在设置中切换为按住说话或使用单独 `Command` 快捷键；录音、识别或增强期间按 `Esc` 可随时取消。
- **双击增强与改写**：支持通过云端 ASR 重识别或 LLM 大模型对上次听写进行纠错与改写，并支持结合个人词典（Dictionary）与记忆（Memory）提升专有名词与上下文准确度。
- **安全写回与兜底**：通过辅助功能校验目标输入框状态后再执行替换或输入，确保焦点或内容变化时不误写；无法安全写回时保留结果供一键复制。

### 安装与听写

1. 在 **macOS 13 或更新版本**的 **Apple Silicon Mac** 上，前往 [GitHub Releases](https://github.com/bluemeat0724/voxinput/releases) 下载磁盘映像（`.dmg`），将 `VoxInput.app` 拖入「应用程序」。可使用随附的 `.sha256` 校验下载文件。本地签名构建未经公证，首次打开可能被 Gatekeeper 阻止。
2. 打开 VoxInput，按提示授予 **麦克风** 和 **辅助功能** 权限；若启用单独 `Command` 快捷键，请按提示授权 **输入监控**。
3. 在菜单栏「设置… → 模型服务」中准备本地模型或配置云端 ASR 服务，再从菜单栏选择识别来源。点击云端「测试转写」会把内置示例音频发送至当前配置的服务。
4. 将光标放到任意输入框，按默认快捷键 `Control-Option-空格` 开始录音，再按一次结束（最长 120 秒）。可在「设置… → 通用」切换为按住说话，也可从菜单栏修改快捷键、复制或清空上次转写。录音、识别与增强期间按 `Esc` 即可取消。

在「设置… → 通用 → 末尾句号」中可选择「保留」「仅单句时移除」（默认）或「始终移除」。本地听写、云端听写和双击增强使用同一设置，只处理末尾的 `。` 或 `.`，保留问号、感叹号和省略号。

### 增强上次听写

1. 在「模型服务」中保存云端 ASR 语音服务，或配置 LLM 大模型服务商（同时供「双击增强」纠错与「双击改写」使用）。
2. 在「双击增强」中打开所需开关并选择接收服务：
   - **云端 ASR 重识别**仅用于本地听写结果；开启后新录音会在内存中保留 5 分钟，触发时发送至所选语音服务。
   - **大模型纠错**会发送转写文本；若启用「使用词典」或「使用 Memory」，已保存的相关内容会随纠错请求一并发送。
3. 在切换模式下，听写完成后 20 秒内可双击快捷键。两种模式都可以在 5 分钟内从菜单栏选择「增强上次听写」。若当前无法安全替换，可在菜单栏查看并复制增强结果。

### 更多文档

- [项目开发入口 (AGENTS.md)](AGENTS.md)
- [构建与验证](docs/development.md)
- [macOS 签名、打包与发布](docs/release.md)
- [性能测试](benchmarks/README.md)

---

## English

**VoxInput** is a lightweight macOS menu bar dictation app for Apple Silicon Macs. Press a shortcut to speak, and VoxInput transcribes your speech and inserts the text into the active input field. If automatic insertion is not possible or safe, you can retrieve the result from the clipboard or menu bar.

### Key Features

- **English and Simplified Chinese**. Follow macOS or switch the interface language immediately in **Settings… → General → Interface Language**.
- **Local & Cloud Recognition**: Supports offline local models (SenseVoice Core ML / ONNX, Qwen3-ASR) as well as cloud ASR providers (Qwen, DeepSeek, Gemini), switchable directly from the menu bar.
- **Flexible Recording Controls**: Defaults to `Control-Option-Space` in toggle mode (up to 120 seconds per recording), with options for push-to-talk or a standalone `Command` key gesture. Press `Esc` anytime to cancel recording, recognition, or enhancement.
- **Double-Tap Enhancement & Rewrite**: Refine your last dictation via cloud ASR re-recognition or LLM-powered correction and rewriting, optionally enriched with your custom Dictionary and Memory.
- **Safe Text Insertion**: Verifies target focus and Accessibility read-back before replacing text, preventing accidental edits and keeping results available to copy if safe replacement is unavailable.

### Installation & Dictation

1. On an **Apple Silicon Mac running macOS 13 or later**, download the `.dmg` from [GitHub Releases](https://github.com/bluemeat0724/voxinput/releases) and drag `VoxInput.app` into **Applications**. You can verify the download with the accompanying `.sha256` file. Locally signed builds are not notarized and may be blocked by Gatekeeper on first launch.
2. Launch VoxInput and grant **Microphone** and **Accessibility** permissions when prompted. If you use a standalone `Command` shortcut, also grant **Input Monitoring**.
3. Open **Settings… → Model Services** from the menu bar to set up a local model or configure a cloud ASR provider, then select your recognition source from the menu bar. Running **Test Transcription** for a cloud provider sends a bundled sample audio clip to that service.
4. Focus any text field, press `Control-Option-Space` to start recording, and press it again to stop (120s max). You can switch to push-to-talk in **Settings… → General**, customize shortcuts, or copy/clear the last transcription from the menu bar. Press `Esc` to cancel during recording, recognition, or enhancement.

### Enhance Last Dictation

1. Save a cloud ASR service or configure an LLM provider in **Model Services**. The **Enhance** and **Rewrite** pages share these LLM providers.
2. Enable the desired toggles and select target services in **Enhance**:
   - **Cloud ASR re-recognition** applies only to local dictations; when enabled, recent audio is kept in memory for 5 minutes and sent to the selected ASR service when triggered.
   - **LLM correction** sends the transcribed text; if **Use Dictionary** or **Use Memory** is enabled, relevant saved entries are included with the request.
3. In toggle mode, double-tap the shortcut within 20 seconds of dictating. In either mode, choose **Enhance Last Dictation** from the menu bar within 5 minutes. If safe replacement is unavailable, you can view and copy the result from the menu bar.

### Documentation

- [Developer Entrypoint (AGENTS.md)](AGENTS.md)
- [Build & Verification](docs/development.md)
- [macOS Signing, Packaging & Release](docs/release.md)
- [Benchmarks](benchmarks/README.md)
