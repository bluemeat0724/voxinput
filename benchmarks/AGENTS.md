# VoxInput 性能测试

- `benchmarks/audio/` 放本机的 WAV 样本。原始样本缺失时，按 [测试指南](README.md) 重建。
- `benchmarks/runs/` 放逐请求 JSONL、临时脚本和合成中间文件。这两个目录均被 Git 忽略。
- [测试指南](README.md) 记录音频生成、服务配置、固定用例和计时方法。测量报告也放在 `benchmarks/runs/`。
- 独立测 ASR 和纠错，复用相同输入。云端使用合成或其他可外发的样本，凭据从本机读取。提交前用 `git check-ignore` 验证样本、日志和报告路径。
