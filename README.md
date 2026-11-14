# AudioInput

macOS 菜单栏语音输入。按全局快捷键录音，结束后将转写写入当前输入框。没有可编辑的输入框时，结果会自动复制到剪贴板。

## 安装和使用

适用于 Apple Silicon Mac（macOS 13 或更新版本）。从 [GitHub Releases](https://github.com/bluemeat0724/audio_input/releases) 下载 DMG，将 AudioInput 拖入「应用程序」。发布包使用本地证书签名，未经过 Apple 公证。

首次打开后，按提示授予麦克风和辅助功能权限。默认按 `Control–Option–空格` 开始录音，再按一次结束。录音或识别期间可按 Esc 取消。开启后没有说话会静默回到空闲，不提示失败。空闲菜单显示上一次非空识别文本，可复制到剪贴板或清空；退出后不再保留。菜单栏可修改快捷键，「服务设置」可切换按住说话模式。

## 识别来源

- **本地模型**。macOS 14 起默认使用 SenseVoice Small Core ML INT8，并开启数字格式化和标点（ITN）。在「服务设置 → 本地模型」可下载模型、指定目录，或手动选择 SenseVoice ONNX INT8 和 Qwen3-ASR 0.6B INT8。Core ML 在进入本地模式后后台预热，预热期间、模型缺失或识别失败时使用已安装的 SenseVoice ONNX。macOS 13 默认使用 ONNX。
- **千问 Token Plan / 按量付费**。填写对应的 API Key 和 Base URL，两者均使用 `qwen-audio-3.0-asr-flash`。
- **DeepSeek ASR**。填写 DeepSeek API Key，使用官方接口。

各来源都可以用「测试转写」查看示例音频的转写结果和耗时。云端测试会把示例音频发送到所选服务。

## 本地构建

使用 Swift 6 工具链。签名身份只需创建一次，重新打包前先退出 AudioInput。

```sh
sh scripts/setup.sh
sh scripts/create-signing-identity.sh
sh scripts/build-app.sh
.build/AudioInput.app/Contents/MacOS/AudioInput --self-check
open .build/AudioInput.app
```

随包示例音频「你好」由 Luilui6666 为 Lingua Libre 录制，采用 CC0。 [音频来源和许可](https://commons.wikimedia.org/wiki/File:LL-Q9192_(cmn)-Luilui6666-%E4%BD%A0%E5%A5%BD.wav)

下面的命令用同一个模型连续转写多段 16 kHz 单声道 PCM WAV。

```sh
AUDIO_INPUT_LOCAL_MODEL=qwen3-asr-0.6b-int8 \
  .build/AudioInput.app/Contents/MacOS/AudioInput --transcribe-batch first.wav second.wav
```

每行 JSON 含路径、转写、实际使用的模型和识别耗时（秒）。首段包含模型加载。显式选择 Core ML 用 `AUDIO_INPUT_LOCAL_MODEL=sensevoice-small-coreml-int8`，选择 ONNX 用 `AUDIO_INPUT_LOCAL_MODEL=sensevoice-small`。`AUDIO_INPUT_USE_ITN=0` 关闭 SenseVoice 的 ITN。可用 `AUDIO_INPUT_MODEL_DIR` 指定自定义模型目录。

用 `--verify-coreml SHORT_WAV LONG_WAV` 可通过听写控制器复测预热期间出字、Core ML 就绪后出字和 120 秒转写。短句需包含「你好」，长音频为正好 120 秒且末尾为「你好」。
