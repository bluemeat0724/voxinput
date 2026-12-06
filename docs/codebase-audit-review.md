# VoxInput 第二至第四阶段的代码质量隐患

2026-12-07 · 复审基于 `b6a9350` 及工作区改动。 [原审计](codebase-audit.md)

## 复审发现

### P1 · #12 写回确认可能把原有文字当成本次写入（已修复）

前值为「你好世界」、光标在开头，普通听写提交「你好」后，如果编辑器没有粘贴，读回仍是「你好世界」。夹具中 `confirm` 返回 `.confirmed({0, 2})`，该范围又能通过增强的原文检查，导致增强可能覆盖用户原有文字。原确认器先校验目标范围的文字，随后才比较整段前值。同一确认器还会把在「世界」前粘贴「你好」后读到的「你好你好世界！」判为已确认，因为重复检测只比较整段文本，尾部多出「！」即可绕过判断。

- **修复与自检**：已将 `value == baseline.valueBefore` 检查提前至 `.confirmed` 之前，并将重复检测改为按 UTF-16 范围对 `duplicatedValue` / `doubledInserted` 做前缀比对；在 `InsertionConfirmation.selfCheck()` 补齐未写入、前缀重叠单次写入、单次写入后尾部变化、重复写入后尾部变化及占位符重置重复写入回归，Release 构建与 `--self-check` 通过，真实编辑器复测按桌面检查执行。 [写回确认](../Sources/AudioInput/Insertion/InsertionConfirmation.swift#L33-L109) · [写回回归要求](development.md#写回回归检查)

### P2 · #24 超限云端配置保存后无法重读（已修复）

识别配置读取限制 16 KiB，纠错服务商配置读取限制 128 KiB，原保存入口缺少对应的编码字节数检查，导致超限写入后无法重读；纠错保存还会先读取旧文件以保留归档条目，超限后再次保存失败且设置重开后禁用编辑。

- **修复与自检**：已在 `CloudProfile.save` 与 `CorrectionProvider.save` 原子替换前校验最终编码 JSON 字节数（纠错配置计入 `providers + archived`），超限时拒绝写入并保留原文件；读取超限报错补充了重新保存/清理文件名指引。新增 `CloudProfile.selfCheck()` 并在 `CorrectionClient.selfCheck()` 覆盖临界大小、超限保底、含归档超限及恢复路径。 [识别配置读写](../Sources/AudioInput/Configuration.swift#L191-L265) · [纠错配置读写](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L195-L220) · [纠错自检](../Sources/AudioInput/Enhancement/CorrectionSelfCheck.swift#L182-L239)

### P3 · #11 录音浮层未即时响应「减少透明度」（已修复）

录音计时改走 `updateElapsed` 后，每秒更新不再读取「减少透明度」，原实现也没有监听系统显示辅助功能设置变化，录音中切换设置后背景会延用旧透明度直到下一次完整展示。

- **修复与自检**：已在 `StatusOverlay` 中监听 `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`（`deinit` 移除观察者），浮层显示期间即时刷新背景透明度与 spinner（「减弱动态效果」）；新增 `StatusOverlay.selfCheck()` 覆盖录音计时中的透明度切换、处理态动态效果切换及隐藏态忽略通知，签名版桌面复测按需执行。 [浮层实现与自检](../Sources/AudioInput/UI/StatusOverlay.swift#L163-L253) · [自检入口](../Sources/AudioInput/AppCLI.swift#L106-L109)

## 待实测的隐患

- **#6 · AX 超时可能累积。** 250 ms 限制作用于单次消息。普通听写与增强还会在主线程同步遍历菜单并连续读回。目标应用无响应时，多个调用可能累积阻塞，需用慢目标测量操作总耗时。 [菜单遍历](../Sources/AudioInput/Insertion/TextInserter.swift#L248-L275) · [AX 超时](../Sources/AudioInput/Insertion/TextInserter.swift#L401-L418)
- **#26 · 本地推理可能占用协作执行器。** 本地模型仍在 actor 内同步加载和推理，设置测试与听写可独立发起。现有测量未覆盖二者重叠时的排队和界面响应。 [本地识别](../Sources/AudioInput/Recognition/LocalRecognizer.swift#L126-L183) · [设置测试](../Sources/AudioInput/UI/RecognitionSettings.swift#L647-L684)
