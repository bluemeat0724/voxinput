# VoxInput 性能测试

- `benchmarks/audio/` 放本机的 WAV 样本。原始样本缺失时，按 [测试指南](README.md) 重建。
- `benchmarks/runs/` 放逐请求 JSONL、临时脚本和合成中间文件。这两个目录均被 Git 忽略。
- [测试指南](README.md) 记录音频生成命令、服务配置、请求格式和计时方法。`benchmarks/results/` 放可提交的 Markdown 报告，[Gemini 首测](results/2026-12-04-gemini.md) 包含固定纠错用例。
- 独立测 ASR 和纠错，复用相同输入。云端使用合成或其他可外发的样本，凭据从本机读取。提交前检查 `git diff --cached --name-only` 只包含预期的文本文件，并用 `git check-ignore` 验证样本和日志路径。
