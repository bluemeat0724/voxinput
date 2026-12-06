# VoxInput 开发指南

VoxInput 是 Apple Silicon 上的 macOS 菜单栏听写工具。项目使用 Swift 6、SwiftPM 和 AppKit，部署目标为 macOS 13。

## 从哪里读代码

| 任务 | 入口 |
| --- | --- |
| 启动、配置和流程编排 | [App.swift](Sources/AudioInput/App.swift) · [Configuration.swift](Sources/AudioInput/Configuration.swift) |
| 快捷键、录音、状态与取消 | [Dictation/](Sources/AudioInput/Dictation/) |
| 本地模型和云端转写 | [Recognition/](Sources/AudioInput/Recognition/) |
| 双击手势、重识别、纠错、词典和 Memory | [Enhancement/](Sources/AudioInput/Enhancement/) |
| 粘贴、辅助功能读回和安全替换 | [Insertion/](Sources/AudioInput/Insertion/) |
| 菜单、设置和反馈 | [UI/](Sources/AudioInput/UI/) |

## 开发与验证

- 修复前用 `rg` 找齐调用方，沿实际入口追到共享逻辑。优先复用现有代码，保持改动小且可读。改配置时覆盖旧数据和迁移。
- 涉及写回时，同时核对普通听写和增强。只有同一目标的读回证据足以确认写入时才授予替换凭据。核对取消、迟到结果、焦点或内容变化，以及选区和剪贴板的清理。 [写回回归用例](docs/development.md#写回回归检查)
- 非平凡改动在现有 `selfCheck` 中加一个能复现问题的最小校验，运行相关检查。报告时区分构建、夹具和桌面实测。 [构建与验证](docs/development.md)
- 代码改动与自检完成后，主动询问用户是否需要构建、签名并启动开发版（`~/Applications/VoxInput 开发版.app`）进行桌面实测。 [本机签名与开发版](docs/release.md#本机签名与开发版)
- 新的修改完成后，如旧的开发版仍是启动状态，可直接关闭应用
- 凭据、私人录音、转写和会话内容留在本机。云端夹具使用合成或可外发样本。 [性能测试目录指引](benchmarks/AGENTS.md)

## 文档导航

- [安装与使用](README.md)
- [构建与验证](docs/development.md)
- [macOS 签名、打包与发布](docs/release.md)
- [性能测试](benchmarks/README.md)
