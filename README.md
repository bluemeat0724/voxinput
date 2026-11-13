# AudioInput

macOS 菜单栏语音输入。按全局快捷键录音，结束后将转写写入当前输入框。没有可编辑的输入框时，结果会自动复制到剪贴板。

## 安装和使用

适用于 Apple Silicon Mac（macOS 13 或更新版本）。从 [GitHub Releases](https://github.com/bluemeat0724/audio_input/releases) 下载 DMG，将 AudioInput 拖入「应用程序」。发布包使用本地证书签名，未经过 Apple 公证。

首次打开后，按提示授予麦克风和辅助功能权限。默认按 `Control–Option–空格` 开始录音，再按一次结束。录音或识别期间可按 Esc 取消。菜单栏可修改快捷键，「识别设置」可切换按住说话模式。

## 识别来源

- **本地 SenseVoice Small**。在设置中下载模型，或选择包含 `model.int8.onnx` 和 `tokens.txt` 的目录。安装后可离线使用。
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
