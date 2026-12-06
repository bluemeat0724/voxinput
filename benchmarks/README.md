# VoxInput 性能测试指南

从仓库根目录运行命令。音频位于 `benchmarks/audio/`，逐请求结果、临时脚本和测量报告放在 `benchmarks/runs/`。用应用已有 CLI 和独立 HTTP 请求测性能，保持应用配置和源码原样。

## 准备音频

对比时优先复用现有 WAV。以下命令用 macOS 的 Tingting 和 FFmpeg 生成缺失样本，格式为 16 kHz、单声道、16 位 PCM WAV。生成前用 `say -v '?'` 确认可用语音名称，不同系统语言下名称显示可能不同。系统语音更新也可能改变波形和时长，重建后记录新哈希。

```sh
mkdir -p benchmarks/audio benchmarks/runs/tts
while IFS='|' read -r name transcript; do
  wav="benchmarks/audio/$name.wav"
  aiff="benchmarks/runs/tts/$name.aiff"
  [ -s "$wav" ] && continue
  say -v 'Tingting (中文（中国大陆）)' -o "$aiff" "$transcript" || break
  ffmpeg -v error -i "$aiff" -ac 1 -ar 16000 -c:a pcm_s16le "$wav" || break
done <<'SAMPLES'
short|明天上午九点半开会，请提前十分钟到。
mixed|请在 GitHub 上检查 Swift 的 pull request，然后运行单元测试。
version|把 Python 项目升级到 3.12.4，再把超时设置为 250 毫秒。
long|今天先检查 GitHub 上的构建日志，然后在终端里运行 Swift 测试。确认版本号为 1.2.3 以后，把报告交给产品同事。如果测试失败，就记录错误信息，保留现场，等明天上午十点再讨论。
SAMPLES

for wav in benchmarks/audio/*.wav; do
  ffprobe -v error -select_streams a:0 \
    -show_entries stream=codec_name,sample_rate,channels,duration "$wav"
done
shasum -a 256 benchmarks/audio/*.wav
```

转换其他来源的音频时沿用相同 WAV 参数，为新样本记录参考文本、时长和来源。准备上传云端时使用合成或可外发音频。

## 运行本地 ASR

用当前构建的 VoxInput 执行 `--transcribe-batch`。下例会在同一个进程内跑三轮，并为每次识别记录实际模型和耗时。把首条包含模型加载的计时单列。用自定义模型目录时设置 `AUDIO_INPUT_MODEL_DIR`。重新构建的方法见 [构建与验证](../docs/development.md)。

```sh
mkdir -p benchmarks/runs
set -- benchmarks/audio/short.wav benchmarks/audio/mixed.wav \
  benchmarks/audio/version.wav benchmarks/audio/long.wav
AUDIO_INPUT_LOCAL_MODEL=sensevoice-small-coreml-int8 AUDIO_INPUT_USE_ITN=1 \
  .build/release/VoxInput --transcribe-batch "$@" "$@" "$@" > benchmarks/runs/local.jsonl
```

若使用已安装的开发版，可将可执行文件路径替换为 `"$HOME/Applications/VoxInput 开发版.app/Contents/MacOS/VoxInput"`。

## 运行云端 ASR 和纠错

1. 先各发一条请求确认端点、模型权限和输出格式，再按每个样本三轮串行测量，轮换服务顺序。使用同一网络和代理。凭据从本机 `.env` 或 `~/Library/Application Support/audio_input/profiles/` 读取。把密钥通过进程内的请求头或 curl 的标准输入传入，日志只记服务名、模型、状态、耗时和测试输出。
2. 云端 ASR 给每个服务发送相同 WAV。Gemini 从 `GEMINI_ASR_MODELS` 读模型 ID，用 `GEMINI_API_KEY` 作 `x-goog-api-key` 请求头。DeepSeek 和千问可用 [现有 CLI](../docs/development.md#环境变量) 做单条验证。为统一正式测速口径，按下表直接调用 HTTP 接口。 [Gemini 转写 API](https://aistudio.google.com/docs/transcribe) · [DeepSeek 请求实现](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift) · [千问请求实现](../Sources/AudioInput/Recognition/QwenRecognizer.swift)
3. 纠错阶段为所有模型提供相同的固定输入。取当前客户端的系统提示词，并把包含 `transcript`、可选 `dictionary` 和 `memory` 的 JSON 对象编码为用户消息。同一轮固定提示词和输入。请求格式、模型 ID 和思考设置以当前客户端及预设为准。比较思考档位时，把不同档位单独计时。 [纠错请求实现](../Sources/AudioInput/Enhancement/CorrectionClient.swift) · [内置模型预设](../Sources/AudioInput/Resources/correction-models.yaml)

| ASR 服务 | 请求与读回 |
| --- | --- |
| Gemini 3.5 Transcribe | POST `https://generativelanguage.googleapis.com/v1beta/interactions`。设置下方 JSON 中的 `model` 和 `data`。检查 `status=completed`，读取 `steps` 中 `type=model_output` 的文本。 |
| DeepSeek ASR | POST `https://api.deepseek.com/v1/tools/asr`。Bearer 认证，multipart 字段 `file`，类型 `audio/wav`。读取响应的 `text`。 |
| 千问 ASR | POST 已保存 ASR 主机的 `/api/v1/services/aigc/multimodal-generation/generation`。Bearer 认证，设 `X-DashScope-SSE: disable`。把同一 WAV 的 Base64 加上 `data:audio/wav;base64,` 前缀，按现有实现发送，读取 `output.text`。分别记录 Token Plan 和按量线路。 |

```json
{
  "model": "gemini-3.5-transcribe",
  "input": [{"type": "audio", "mime_type": "audio/wav", "data": "<WAV 的 Base64>"}],
  "store": false,
  "generation_config": {"transcription_config": {"mode": {"type": "verbatim"}}}
}
```

## 固定纠错用例

除「原文正确」外，各请求使用相同词典。把「丝威夫特」「给特哈布」「普尔瑞奎斯特」「派森」依次映射到 `Swift`、`GitHub`、`pull request`、`Python`。标准词放入 `standard`，误识词放入 `misrecognitions` 数组。所有用例省略 `memory`。

| 用例 | 输入 | 参考文字 |
| --- | --- | --- |
| 短句 | 请检查 1.2.3 版的代码并运行丝威夫特测试。 | 请检查 1.2.3 版的代码并运行 Swift 测试。 |
| 混读 | 请在给特哈布上检查普尔瑞奎斯特，然后运行单元测试。 | 请在 GitHub 上检查 pull request，然后运行单元测试。 |
| 版本号 | 把派森项目升级到 3.12.4 再把超时设置为 250 毫秒 | 把 Python 项目升级到 3.12.4，再把超时设置为 250 毫秒。 |
| 原文正确 | 明天上午九点半开会，请提前十分钟到。 | 明天上午九点半开会，请提前十分钟到。 |
| 长句 | 今天先检查给特哈布上的构建日志然后在终端里运行丝威夫特测试 确认版本号为 1.2.3 以后把报告交给产品同事 如果测试失败就记录错误信息保留现场等明天上午十点再讨论 | 今天先检查 GitHub 上的构建日志，然后在终端里运行 Swift 测试。确认版本号为 1.2.3 以后，把报告交给产品同事。如果测试失败，就记录错误信息，保留现场，等明天上午十点再讨论。 |

## 计时和报告

- 云端从发起请求计到完整响应收完，以秒记录。使用 curl 时可用 `--write-out '%{http_code} %{time_starttransfer} %{time_total}\n'`，其中 `time_total` 用于延迟对比。首字节时间与用户看到首段文字的时间分别记录。
- 在成功请求上算 P50 中位数和 P90 最近秩（升序第 `ceil(0.9 × n)` 项）。另列成功次数、错误码和超时次数。按样本对照数字、版本号、中英术语和标点。
- 纠错成功要求回复完整且能解析为只含 `text` 的 JSON 对象。另计与参考文字的一致次数，写明空白和标点的比较规则。避免把分阶段的中位数相加当作实测端到端耗时。
- 在本机报告中记录日期、版本、硬件平台、样本和轮数、网络、服务线路、模型档位和失败。检查 Git 忽略了 `audio/` 和 `runs/`。
