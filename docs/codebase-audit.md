# VoxInput 代码库全面审计与重构建议

日期：2026-12-06

## 范围与约束

审计基线为 VoxInput 0.5.0（`26fb7b5`）。范围包括应用 Swift 源码、sherpa-onnx C 接口、SwiftPM 配置，以及依赖准备、签名和打包脚本。全文按 4 个实施阶段组织条目顺序，并保留原审计编号（#1–#35）以便对照历史记录。

重构应保留命令行、用户配置及迁移、真实编辑器写回、键盘焦点和无障碍行为。用户可见的缺陷修复和端点兼容策略分别验证。

## 复核结论

优先修 #7、#8 的任务取消竞态、#9 的模型校验内存峰值、#13 的范围校验、#14 的剪贴板恢复所有权和 #15 的过期计时。#3 和 #20 可独立删除死代码。#1 的会话创建、#6 的 AX 超时和 #35 的构建路径按各条复核证据处理。

### 应保留的基线

- **写回安全** · `TextInserter` 拒绝已识别的 AX 密码框。普通听写和增强依赖同一目标的读回结果判断写入是否确认，写回日志记录路径与结果状态。
- **模型与依赖完整性** · `LocalModel` 与 `scripts/setup.sh` 都验证固定 SHA-256 摘要。应用内 `LocalModel` 只解压清单中的文件，`setup.sh` 解压校验过的完整归档。 [应用内安装](../Sources/AudioInput/Recognition/LocalModel.swift#L192-L211) · [依赖脚本](../scripts/setup.sh#L9-L28)
- **现有兼容** · 纠错 `Thinking` 枚举保留旧配置值。凭据从旧文件型钥匙串迁移到 `0700` 目录内的 `0600` 配置文件，以适配本地签名版。sherpa-onnx 互操作已用 `withCString`、`defer` 和 `deinit` 管理指针和句柄生命周期。

### 本次验证

- **构建** · Release 构建通过。Swift 6.4.2 从仓库外用 `--package-path` 强制重新链接通过。
- **已有自检** · `VoxInput --self-check` 在可访问 macOS 剪贴板服务的登录会话中通过，`VoxInput --dictionary-ui-check` 通过。
- **本机小夹具** · 验证睡眠返回和取消交错、直接取消控制器任务、非法 `NSRange`、大文件 SHA-256 峰值 RSS、Foundation 会话和子进程释放、临时文件权限。具体结果见各条。
- **待桌面或性能验证** · 真实编辑器的普通与增强写回、录音设备切换、全局快捷键、多屏、真实模型耗时和云端连接复用。现有自检和合成夹具只覆盖各自场景。 [开发验证说明](development.md#验证)

---

## 分阶段重构计划与验证策略

### 已确认的策略决定

- **#28**：无需支持自建 HTTPS 反代。将千问按量付费 Base URL 统一限制在官方阿里/千问主机白名单与 443 端口，并同步修正纠错端点的空 DNS 标签校验（已纳入第 3 批执行）。
- **#22**：按建议先修复 `ScreenGlow` 内容视图透明度，暂不提前改造绘制方式（已在第 2 批修复，录音开始/结束、全屏、多屏与无障碍设置的签名版桌面实测可按需补测）。

### 建议执行顺序

| 顺序 | 状态 | 条目 | 最小改动 | 验证 |
| --- | --- | --- | --- | --- |
| **1. 已确认的缺陷** | **已完成** | #7、#8、#9、#13、#14、#15 | 修任务归属和取消、逐块释放哈希缓冲、验证范围、保护剪贴板恢复、统一过期时钟，并顺带修复富文本空框占位文字写回确认及复核发现的边界问题。#9 的解压线程与取消策略另行评估。 | Release 构建、完整 `--self-check`（含新增回归）、878 MB 文件摘要与峰值 RSS 复测、以及签名开发版 Gemini 空框/非空框写回实测均已通过。 |
| **2. 独立的小改动** | **已完成** | #3、#17、#20、#22、#23 | 删除录音音量采集与浮层废弃控件死代码，透传配置加载 `AudioInputError`，修复 `ScreenGlow` 内容视图透明度，内置预设改为 JSON 并移除 `Yams`（零外部依赖）。 | Release 构建、`--self-check`、`--dictionary-ui-check` 及临时签名 `.app` 包预设加载与自检均已通过；桌面实测按需跳过。 |
| **3. 独立的边界修复** | **已完成** | #4、#6、#12、#16、#18、#19、#21、#24、#25、#28、#30、#31、#32 | 补齐录音转换缓冲复用与格式校验、AX 250ms 超时与去重/延迟菜单探测、轮询基线预计算、Core ML 取消区分、设置页边界与关窗清密钥、凭据 `0600` 排他暂存与脚本加固、Codex 探针恢复与游标环路检测、云端响应与配置读取上限、千问官方域名与 443 端口校验（含空标签检查）、剪贴板隐私标记、非增强错误日志隐私分级与 `CommandGesture` 丢键自愈。 | Release 构建、`--self-check`、`--dictionary-ui-check`、`VOXINPUT_DEV` 探针 `--self-check` 与脚本语法检查已通过；真实编辑器、剪贴板管理器、设备切换与权限路径待桌面实测。 |
| **4. 按测量或实际改动推进** | **已完成** | #1、#2、#5、#10、#11、#26、#27、#29、#33、#34、#35 | 共享无 Cookie/凭据/缓存的云端 `URLSession`；优化 Core ML 指针类型分支、尾部清零、`vImageConvert_Planar16FtoPlanarF`、`vDSP_svesq` 与静态正则；`AudioRecorder.wav` 改为单次预分配写入并预留 DeepSeek multipart 容量；下载进度 50ms 节流；录音计时拆分轻量 `onElapsedTick` 避免重复布局和全量刷新；测试 WAV 解码移至后台任务；拆分 `AppCLI.swift`、`SupplementRecognitionSelfCheck.swift` 与 `InsertionSafetySelfCheck.swift`；启用词典表格单元格复用并清理重复刷新与魔数/类型往返；#26 经实测保留同步 actor 隔离以避免 macOS 13 重入风险。 | Release 构建、`--self-check`、`--dictionary-ui-check`、`--verify-coreml`、`--transcribe-batch` 与 120 秒 WAV 编码基准测试均已通过；多屏录音跟随、界面键盘焦点与 VoiceOver 待桌面实测。 |

涉及写回的改动，无论在哪批，都按开发指南同时验证普通听写和增强替换，覆盖取消、迟到结果、焦点或内容变化，以及选区和剪贴板清理。 [写回回归检查](development.md#写回回归检查)

---

## 阶段一 · 已确认的缺陷（已完成）

### 7. `HotKey` 中 `holdDelay` 任务取消竞态可能导致按住说话卡在录音状态（已完成）
- **状态**：已在第 1 批修复（`ebd51fd`）并补充 `HotKey.selfCheck()` 回归。
- **维度**：健壮性与资源安全 · 并发与类型安全
- **位置**：[HotKey.swift](../Sources/AudioInput/Dictation/HotKey.swift#L229-L238)（`HotKey.handleCommandEvent`）
- **复核结果** · 本机主 actor 计时夹具复现了 `Task.sleep` 正常返回且 `Task.isCancelled == true`。`holdDelay` 唤醒后只检查 `commandAllowed()`。如果松键或中断恰好发生在计时已结束、任务尚未继续运行时，旧任务仍可能设置 `commandRecording` 并打开麦克风。真实全局快捷键的触发频率待桌面验证。
- **建议** · 唤醒后确认任务仍有效、模式仍为按住说话、同一侧 Command 仍待处理，再启动录音。加入阈值附近松键和中断的最小回归。

### 8. `DictationController` 的任务归属与录音超时竞态（已完成）
- **状态**：已在第 1 批修复（`ebd51fd`）并补充 `DictationController.selfCheck()` 回归。
- **维度**：健壮性与资源安全 · 并发与类型安全
- **位置**：[DictationController.swift](../Sources/AudioInput/Dictation/DictationController.swift#L40-L45)（`start`）、[L85-L94](../Sources/AudioInput/Dictation/DictationController.swift#L85-L94)（`transcribe`）、[L120-L128](../Sources/AudioInput/Dictation/DictationController.swift#L120-L128)（`refine`）
- **复核结果** · 用真实 `DictationController` 注入无网络识别器并立即取消返回的任务。转写仍调用了识别器，最终停在 `.recognizing`，增强停在 `.refining`。现有云端识别器在入口已有取消检查，因此夹具结果只证明控制器仍会调用识别器。
- **超时路径** · 120 秒任务从 `Task.sleep` 返回后直接调用 `stop()`。若旧任务在恢复执行前被取消，新录音可能被旧超时停止。#7 的计时夹具已复现这一取消时序，真实 120 秒录音路径待复测。
- **建议** · 在识别前及超时唤醒后检查取消。用录音与工作任务的归属决定谁可以停止录音或复位状态。增强结果应用期间保持原有清理契约，避免旧任务重置新任务或提早结束写回。

### 9. 大模型校验的内存峰值与同步归档解压（哈希内存峰值已完成）
- **状态**：逐块 `autoreleasepool` 与校验自检已在第 1 批完成（`ebd51fd`，878 MiB 合成文件峰值 RSS 降至约 6.7–7.8 MiB）；同步归档解压线程与安装取消策略按计划另行评估。
- **维度**：健壮性与资源安全 · 性能优化 · 并发与类型安全
- **位置**：[LocalModel.swift](../Sources/AudioInput/Recognition/LocalModel.swift#L117-L118)（`download`）、[L179-L190](../Sources/AudioInput/Recognition/LocalModel.swift#L179-L190)（`verify`）、[L193-L211](../Sources/AudioInput/Recognition/LocalModel.swift#L193-L211)（`installArchive`）
- **复核结果** · 在 macOS 27.2.1 上对 878 MB 合成文件运行同样的 `FileHandle.read(upToCount: 1_048_576)` 和 SHA-256 循环。一组对照中，原循环进程峰值 RSS 约 846 MiB，逐块加 `autoreleasepool` 后约 7.6 MiB，摘要一致。实际安装的耗时与进程峰值待测。
- **取消边界** · `verify` 逐块检查取消。`installArchive` 同步等待 `tar` 退出，等待期间不响应任务取消。当前 `defer` 在等待后才清理暂存目录，报告原先描述的退出前目录删除竞态缺少依据。设置在校验安装阶段也会禁用取消按钮。
- **建议** · 第一批单独给哈希循环加逐块 `autoreleasepool`。若需要把解压等待移出协作线程池或支持安装取消，单独处理子进程退出、校验、提交与清理顺序。

### 13. `InsertionSafety` 的范围检查可被负长度和整数回绕绕过（已完成）
- **状态**：已在第 1 批修复（`ebd51fd`）并在 `InsertionSafety.selfCheck()` 补齐负长度与回绕用例。
- **维度**：健壮性与资源安全 · 并发与类型安全
- **位置**：[InsertionSafety.swift](../Sources/AudioInput/Insertion/InsertionSafety.swift#L378-L394)（`utf16Length`、`applyingInsertion`、`text(in:range:)`）
- **复核结果** · 本机夹具中，负长度通过现有上界判断后触发未捕获的 `NSInvalidArgumentException`，`NSMaxRange` 溢出时回绕成负数，也能通过上界判断。`TextInserter.selectedRange` 已挡住这两类外部 AX 输入。共享函数仍应自己校验。 [AX 输入检查](../Sources/AudioInput/Insertion/TextInserter.swift#L323-L330)
- **建议** · 先验证位置和长度非负、位置不超过文本的 UTF-16 长度，再比较 `length <= count - location`。在现有 `InsertionSafety.selfCheck()` 中加入负长度和回绕输入。

### 14. 普通听写写入剪贴板失败后的所有权检查（已完成）
- **状态**：已在第 1 批及复核跟进中完成，普通听写与增强定向粘贴共用暂存/恢复逻辑，成功与失败路径均以本次 `clearContents()` 版本为所有权依据并在发送粘贴前复核版本，已通过自检与签名开发版实测。
- **维度**：健壮性与资源安全 · 代码精简 · 性能优化
- **位置**：[TextInserter.swift](../Sources/AudioInput/Insertion/TextInserter.swift#L39-L52)、[L65-L77](../Sources/AudioInput/Insertion/TextInserter.swift#L65-L77)、[L86-L89](../Sources/AudioInput/Insertion/TextInserter.swift#L86-L89)、[L99-L103](../Sources/AudioInput/Insertion/TextInserter.swift#L99-L103)（`insert`）、[L176-L203](../Sources/AudioInput/Insertion/TextInserter.swift#L176-L203)（`pasteReplacement`）
- **当前行为** · 普通听写在 `setString` 失败之后才读取 `ownedChange`。若其他进程已写入剪贴板，随后恢复快照可能覆盖对方的新内容。增强的定向粘贴在同一失败路径使用 `clearContents()` 返回的版本。
- **建议** · 先修普通听写失败分支，使恢复以本次清空取得的版本为依据。两条路径若共用快照和恢复逻辑，仍应在恢复前核对版本。若把深拷贝移到真正写入前，要在等待前记住初始版本，保持对等待期间外部写入的检测。
- **验证** · 同时覆盖普通听写、增强、写入失败、其他应用写入，以及取消后的剪贴板清理。

### 15. `RefineTakeStore` 的两个时钟可能让音频错过过期清理（已完成）
- **状态**：已在第 1 批及复核跟进中完成，统一使用计入系统睡眠的单调连续时钟（`CLOCK_MONOTONIC_RAW` / `ContinuousClock`）并加归属与提前唤醒补睡，自检已独立断言定时器完成清理。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：[RefineTake.swift](../Sources/AudioInput/Enhancement/RefineTake.swift#L38-L44)（`record`）、[L77-L81](../Sources/AudioInput/Enhancement/RefineTake.swift#L77-L81)（`prune`）
- **当前行为** · `record` 用 `systemUptime` 记下捕获时间，再用默认连续时钟等待五分钟。系统睡眠期间连续时钟继续走，`systemUptime` 只累计唤醒时间。若唤醒时年龄尚不足五分钟，这次 `prune` 跳过后便没有下一次定时清理。音频和可增强状态会留到下一次读取、清理或录音。
- **建议** · 让期限判断与定时等待使用同一时钟，明确五分钟是否计入系统睡眠。保留活跃增强租约的原有语义，验证过期、取消后替换录音，以及跨系统睡眠的情况。 [Swift 时钟](https://developer.apple.com/documentation/swift/time-and-duration) · [systemUptime](https://developer.apple.com/documentation/foundation/processinfo/systemuptime?changes=_2_2)

---

## 阶段二 · 独立的小改动（已完成）

### 3. 废弃的音量采集逻辑在实时音频锁内每秒派发约 23 个 `@MainActor` 任务（已完成）
- **状态**：已在第 2 批完成，移除 `AudioRecorder` 中未使用的 `onLevel`、`lastLevel`、`levelHandler`、`setLevelHandler(_:)` 及 `Capture.append` 锁内 RMS 计算与主 actor 派发。
- **维度**：性能优化 · 代码精简
- **位置**：[AudioRecorder.swift](../Sources/AudioInput/Dictation/AudioRecorder.swift#L15-L35)（`onLevel`、`start`）、[L95-L97](../Sources/AudioInput/Dictation/AudioRecorder.swift#L95-L97)（`stop`）、[L162-L166](../Sources/AudioInput/Dictation/AudioRecorder.swift#L162-L166) 与 [L190-L198](../Sources/AudioInput/Dictation/AudioRecorder.swift#L190-L198)（`Capture.append`）
- **当前问题**：`AudioRecorder` 是 `DictationController` 的私有成员，全仓库没有调用方安装 `onLevel` 回调。但 `start()` 仍无条件注册 `levelHandler`，导致 `Capture.append(_:)` 在实时音频回调线程持有 `NSLock` 期间逐采样计算 RMS，并每次有输出采样的回调（按 48 kHz、每次 2048 采样估算约 23 次/秒）新建一个 `Task { @MainActor in ... }`，最终只调用了为 `nil` 的 `self.onLevel?`。
- **建议方案**：移除 `onLevel`、`lastLevel`、`levelHandler`、`setLevelHandler(_:)` 及 `Capture.append` 中的 RMS 计算与任务派发代码。
- **预期收益**：省去这段 RMS 计算、锁内派发和主 actor 调度。

### 17. 增强配置加载器吞掉具体 `AudioInputError` 诊断信息（已完成）
- **状态**：已在第 2 批完成，`CorrectionMemory.load`、`DictionaryEntry.load` 与 `CorrectionProvider.Preset.load` 均在兜底 `catch` 前透传 `AudioInputError`，并在 `CorrectionSelfCheck` 补齐超限、非 UTF-8、缺失与无效预设报错回归。
- **维度**：健壮性与资源安全 · 代码精简
- **位置**：
  - [CorrectionMemory.swift](../Sources/AudioInput/Enhancement/CorrectionMemory.swift#L8-L22)（`load`）
  - [DictionaryEntry.swift](../Sources/AudioInput/Enhancement/DictionaryEntry.swift#L17-L29)（`load`）
  - [CorrectionProvider.swift](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L61-L73)（`Preset.bundled`）
- **当前问题**：三处都在 `do` 块内显式抛出具体诊断 `AudioInputError`（如“超过 8 KiB 或不是 UTF-8”），但紧跟在后的兜底 `catch` 把它们立即捕获并覆写成笼统的读取失败提示，致使这些具体错误提示成为不可达死代码（对比 `SupplementRecognition.loadRecognizer` 第 41–42 行正确写了 `catch let error as AudioInputError { throw error }`）。
- **建议方案**：在 `CorrectionMemory.load` 与 `DictionaryEntry.load` 的通用 `catch` 前增加 `catch let error as AudioInputError { throw error }`；在 `Preset.bundled` 中同样透传或移除不可达的内层错误文案。
- **预期收益**：向用户呈现原本编写的明确排查信息，消除死路径。
- **潜在风险**：极低；`CorrectionSelfCheck.swift:59,83` 仅断言加载返回失败（`== nil`）。

### 20. 浮层中已废弃的关闭/复制控件层级与不可达回调（已完成）
- **状态**：已在第 2 批完成，移除 `StatusOverlay`、`FeedbackPresenter` 与 `FeedbackState` 中废弃的关闭/复制控件、容器视图、约束与不可达回调，保留浮层拖动与菜单复制路径。
- **维度**：代码精简
- **位置**：
  - [FeedbackState.swift](../Sources/AudioInput/UI/FeedbackState.swift#L46)（`isCard`）、[L52](../Sources/AudioInput/UI/FeedbackState.swift#L52)（`FeedbackDismiss.persist`）
  - [FeedbackPresenter.swift](../Sources/AudioInput/UI/FeedbackPresenter.swift#L22-L23)、[L85-L90](../Sources/AudioInput/UI/FeedbackPresenter.swift#L85-L90)、[L106-L109](../Sources/AudioInput/UI/FeedbackPresenter.swift#L106-L109)、[L152-L154](../Sources/AudioInput/UI/FeedbackPresenter.swift#L152-L154)
  - [StatusOverlay.swift](../Sources/AudioInput/UI/StatusOverlay.swift#L163-L164)、[L172-L177](../Sources/AudioInput/UI/StatusOverlay.swift#L172-L177)、[L219-L221](../Sources/AudioInput/UI/StatusOverlay.swift#L219-L221)、[L331-L386](../Sources/AudioInput/UI/StatusOverlay.swift#L331-L386)
- **当前问题**：`closeButton`、`copyButton` 与 `actions` 始终 `isHidden = true`，`OverlayChromeView.hitTest`（第 438 行）拦截全部点击用于拖动，`FeedbackSnapshot.allowsCopy` 恒为 `false`，`isCard`、`FeedbackDismiss.persist`、`kindAllowsPreviousCopy`、`copyCurrent`、`dismissCurrent` 均无有效调用路径。
- **建议方案**：移除浮层中不可达的按钮、容器视图、约束、回调与方法（若保持 `FeedbackState.selfCheck()` 不动，可保留 `FeedbackSnapshot.copyText` 与 `allowsCopy` 字段）。
- **预期收益**：删减约 65 行死代码并减少浮层窗口内多余的视图与自动布局约束。
- **验证** · 保留菜单中可用的复制操作和浮层拖动，运行现有反馈与布局自检。

### 22. 已开启的 `ScreenGlow` 内容视图始终透明（已完成）
- **状态**：已在第 2 批完成，将 `GlowView` 内容视图透明度修正为 `1` 并补充 `ScreenGlow.selfCheck()`（签名开发版桌面实测本次未执行）。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：[ScreenGlow.swift](../Sources/AudioInput/UI/ScreenGlow.swift#L89-L115)（`show`）、[L159-L196](../Sources/AudioInput/UI/ScreenGlow.swift#L159-L196)（`GlowView.draw`、`drawEdge`）
- **当前行为** · `show` 将内容视图的 `alphaValue` 设为 `0`，后续只改变面板透明度。设置明确承诺为录音开始和结束显示边缘光效，因此应作为现有功能的缺陷处理。动画持续约 0.24 秒，正常路径还有 2 秒限频，常规触发下的动画重入缺少依据。 [设置文案](../Sources/AudioInput/UI/RecognitionSettings.swift#L245-L249)
- **建议** · （已确认按此执行）先修复内容视图透明度。在签名版实测录音开始和结束、全屏、多屏、减少动态效果与减少透明度。全屏绘制成本及动画任务竞争只有在测得影响后才值得单独调整。

### 23. 将 16 行内置模型预设改为 JSON，彻底移除唯一第三方依赖 `Yams`（及 C `LibYAML`）（已完成）
- **状态**：已在第 2 批完成，将内置纠错模型预设替换为 `Resources/correction-models.json` 并改用 `JSONDecoder`，移除 `Yams` 依赖、`Package.resolved`、`Yams-LICENSE.txt` 及相关打包与文档引用；SwiftPM 与临时签名 `.app` 包构建及 `--self-check` 均通过。
- **维度**：安全与依赖卫生 · 代码精简 · 性能优化
- **位置**：
  - [Package.swift](../Package.swift#L16)、[L22](../Package.swift#L22)、[L24](../Package.swift#L24)
  - [CorrectionProvider.swift](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L2)、[L66](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L66)、[L76](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L76)
  - `Sources/AudioInput/Resources/correction-models.yaml`（已替换为 [correction-models.json](../Sources/AudioInput/Resources/correction-models.json)）
  - [CorrectionSelfCheck.swift](../Sources/AudioInput/Enhancement/CorrectionSelfCheck.swift#L114)、[build-app.sh](../scripts/build-app.sh#L88-L89)
- **当前问题**：`Yams` 6.2.2（附带 C `LibYAML`）是整个 VoxInput 唯一的外部 SwiftPM 依赖，全库仅在一处导入，只为解析应用签名包内一份 16 行、4 个条目的静态 YAML 文件。项目其余所有配置均已使用 Foundation 的 `JSONDecoder`。
- **建议方案**：将 `Resources/correction-models.yaml` 替换为等价的 `Resources/correction-models.json`，改用 `JSONDecoder` 解码；从 `Package.swift`、`Package.resolved` 和 `scripts/build-app.sh` 中移除 `Yams` 及 `Yams-LICENSE.txt`；同步更新 `CorrectionSelfCheck.swift:114` 的非法格式夹具。
- **预期收益**：外部 SwiftPM 依赖清零，移除 C `LibYAML` 体积与攻击面，简化打包与许可证合规，加快冷构建。
- **潜在风险**：中（仅因涉及构建脚本 `scripts/build-app.sh` 与基准说明 `benchmarks/README.md` 中的资源文件名变更；不涉及任何用户配置文件格式）。

---

## 阶段三 · 独立的边界修复（已完成）

### 4. `AudioRecorder.Capture` 的转换缓冲分配与格式边界（已完成）
- **状态**：已在第 3 批完成，校验输入采样率/声道数与换算容量边界，复用输出转换缓冲并在 `finish()` 时移出样本、释放转换器与缓冲，补充缓冲复用与 `finish()` 清理自检。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：[AudioRecorder.swift](../Sources/AudioInput/Dictation/AudioRecorder.swift#L168-L207)（`Capture.append`、`Capture.finish`）
- **当前行为** · `Capture.append` 在锁内为每次转换新建 `AVAudioPCMBuffer`。引擎启动前已校验输入格式，回调容量换算仍直接除以回调缓冲的采样率。非法采样率或越界容量会影响 `AVAudioFrameCount` 转换，尚未复现设备切换把这类格式送进 tap。
- **生命周期** · `finish()` 返回样本后，`Capture` 仍持有数组和转换器。停录会移除 tap 并清空外层引用，额外持有时间取决于 tap 闭包何时释放，尚未证实长期滞留。
- **建议** · 在回调中校验采样率和换算容量，再按需要复用输出缓冲。验证转换器重建、缓冲复用时的 `frameLength`、设备切换及 120 秒录音。若主动移出样本并清理转换器，保留返回数组供识别使用。

### 6. `TextInserter` 的主线程 AX 调用缺少超时策略（已完成）
- **状态**：已在第 3 批完成，为 `TextInserter` 创建和获取的应用、焦点、字段及菜单元素统一设置 `0.25s` 消息超时（不影响全局进程默认值）。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：[TextInserter.swift](../Sources/AudioInput/Insertion/TextInserter.swift#L13)（`prepareFocusedApplication`）、[L32](../Sources/AudioInput/Insertion/TextInserter.swift#L32)（`insert`）、[L133](../Sources/AudioInput/Insertion/TextInserter.swift#L133)（`replace`）、[L186](../Sources/AudioInput/Insertion/TextInserter.swift#L186)（`pasteReplacement`）
- **当前行为** · `TextInserter` 在主线程同步读写 AX 元素、遍历菜单并轮询确认，四处创建应用句柄时均未设置超时。卡住的目标应用可能拖慢 UI 和事件处理。默认单次时长、累计阻塞和事件监听是否因此超时均待测。
- **建议** · 测试无响应目标后再选超时。Apple 的 API 对普通 AX 对象单独生效，焦点、字段和菜单元素需要各自覆盖。若考虑进程级默认值，先核对它对其他 AX 路径的影响。单次超时只限制一次调用，写回操作的总时长还取决于调用次数。
- **验证** · 在普通听写和增强路径测试慢响应、关键读回失败、选区恢复、剪贴板清理及快捷键响应。 [AXUIElementSetMessagingTimeout](https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout)

### 12. 写回确认轮询中的全量文档字符串分配与 `InsertionSafety` 重复 AX 前置校验（已完成）
- **状态**：已在第 3 批完成，`InsertionConfirmation.Baseline` 在轮询外一次性预计算预期范围、前缀与重复写入值，`InsertionSafety.replace` 合并了定向粘贴回退前重复的 AX 前置校验。
- **维度**：性能优化 · 代码精简
- **位置**：
  - [InsertionConfirmation.swift](../Sources/AudioInput/Insertion/InsertionConfirmation.swift#L32-L51)（`observe`）、[L89-L110](../Sources/AudioInput/Insertion/InsertionConfirmation.swift#L89-L110)（`confirm`）
  - [InsertionSafety.swift](../Sources/AudioInput/Insertion/InsertionSafety.swift#L229-L238)（`replace`）、[L249-L279](../Sources/AudioInput/Insertion/InsertionSafety.swift#L249-L279)（`canFallbackToDirectedPaste`、`pasteAfterUnchangedAxWrite`）
- **当前行为** · `confirm` 生成一份完整字符串判断基线有效。轮询中的 `observe` 又构造一次写入和两次写入的预期值，其中一次写入只用到范围。增强回退之前也连续读两组相似的 AX 状态。
- **建议** · 在轮询外计算预期范围和重复写入值，保留 UTF-16 范围与 Unicode 比较语义。相邻同步 AX 调用期间，目标进程仍能改变焦点、原文和选区。可合并冗余查询，实际定向粘贴前仍需校验当前目标、原文和操作选区。
- **验证** · 覆盖重复写入、尾部编辑、原文未变、焦点变化和取消。整篇字符串分配与 AX 调用的实际收益按文档大小和目标应用测量。

### 16. Core ML 预热取消会标记失败，识别重复检查模型文件（已完成）
- **状态**：已在第 3 批完成，`LocalRecognizer.prepare()` 区分 `CancellationError` 与真实预热故障，`recognize()` 在已预热路径上按需延迟检查回退模型文件。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：[LocalRecognizer.swift](../Sources/AudioInput/Recognition/LocalRecognizer.swift#L103-L121)（`prepare`）、[L126-L149](../Sources/AudioInput/Recognition/LocalRecognizer.swift#L126-L149)（`recognize`）
- **当前行为** · `prepare()` 的通用 `catch` 会把 `CancellationError` 记为 `coreMLFailed`，此后该实例会回退。当前生产调用方启动预热或等待其结果，未见直接取消预热任务的入口。Core ML 识别每次仍会检查模型与回退文件，即使已预热。
- **建议** · 小范围区分取消和真实预热故障。若磁盘查询有可见成本，再按实际回退需要延迟检查，并核对模型文件被移除、替换或重新下载时的行为。

### 18. 设置界面的防御性检查、测试状态与重复刷新（已完成）
- **状态**：已在第 3 批完成，为 `changeModel` 补齐索引边界检查、防御下载测速无效数值、`cancelTest()` 空闲时提前返回、收口编程切页 `selectPage` 避免重复刷新，并在 `CorrectionSettingsView.testCorrection` 补充任务重入守卫。
- **维度**：健壮性与资源安全 · 性能优化 · 代码精简
- **位置**：
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L723)（`changeModel`）、[L768](../Sources/AudioInput/UI/RecognitionSettings.swift#L768)（`downloadModel`）、[L690-L702](../Sources/AudioInput/UI/RecognitionSettings.swift#L690-L702)（`updateTestControls`、`cancelTest`）、[L361-L362](../Sources/AudioInput/UI/RecognitionSettings.swift#L361-L362) / [L473-L474](../Sources/AudioInput/UI/RecognitionSettings.swift#L473-L474) / [L556-L569](../Sources/AudioInput/UI/RecognitionSettings.swift#L556-L569)（侧栏切页）
  - [CorrectionSettingsView.swift](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L175-L198)（`testCorrection`）
- **当前行为** · `changeModel` 直接使用下拉菜单索引，未选中时需要防御性检查。下载测速在至少一次睡眠后计算 `Int64`，正常路径给出了正的采样间隔，仍可防御无效数值。纠错测试入口缺少任务重入守卫，现有按钮在任务运行时立即禁用。
- **重复工作** · `cancelTest()` 即使空闲也刷新下载控件并同步检查模型文件。编程切页既改变侧栏选中项，又显式调用 `showPage`，可能重复布局、滚动复位和键盘焦点计算。
- **建议** · 增加就地边界与重入检查，按需刷新模型下载状态，核对程序触发和用户触发的切页行为。普通交互中的崩溃与重入尚未复现。

### 19. 凭据暂存权限、关窗后密钥与签名脚本口令（已完成）
- **状态**：已在第 3 批完成，`Configuration.saveProfile` 改用 `0600` 排他创建并保留实际 `POSIXError`；关窗时清空 `CorrectionSettingsView` 字段并在重开时回填；`create-signing-identity.sh` 改用 `-passout file:` 与 `security -i` 避免命令行传口令并补齐信号清理；`setup.sh` 限制 HTTPS/TLS 1.2 并清理 `.part`；`package-dmg.sh` 补齐信号清理；`build-app.sh` 修正相对输出路径基准。
- **维度**：安全与依赖卫生 · 健壮性与资源安全
- **位置**：
  - [Configuration.swift](../Sources/AudioInput/Configuration.swift#L39-L50)（`Configuration.saveProfile`）
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L839-L849)（`windowWillClose`）与 [CorrectionSettingsView.swift](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L102-L107)（`resetDrafts`）、[L211](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L211)（`refreshProviders`）
  - [create-signing-identity.sh](../scripts/create-signing-identity.sh#L12)、[L25-L27](../scripts/create-signing-identity.sh#L25-L27)
  - [setup.sh](../scripts/setup.sh#L9-L34)、[package-dmg.sh](../scripts/package-dmg.sh#L5-L6)、[build-app.sh](../scripts/build-app.sh#L3-L10)
- **落盘** · 合成文件在 `umask 022` 下复现 `0644` 暂存文件。`saveProfile` 在写文件前已将父目录设为 `0700`，其他普通本机用户无法经该目录读文件。仍可用 `0600` 排他创建，保留实际 `rename` 错误，继续使用同目录原子替换。
- **界面** · 关窗时清空了 ASR 密钥框，纠错 `resetDrafts()` 却会通过 `refreshProviders()` 把已保存密钥重新填回控件。可在关闭时清理控件，在打开相关页面时回填。
- **脚本** · 签名脚本用 `umask 077` 保护含私钥的临时目录，但仍把 PKCS#12 口令传给进程参数。单独验证可用的非命令行传参方式和信号清理。`setup.sh` 的下载协议、`.part` 清理和完整归档解压，以及打包脚本的中断和相对路径行为，可分别加固。现有固定 SHA-256 校验应保留。

### 21. 开发版 Codex 探针的剪贴板恢复、分页与进程退出（已完成）
- **状态**：已在第 3 批完成，`copyThreadId` 在失焦报错前按版本校验恢复剪贴板；`recentText` 用 `Set<String>` 拒绝多页重复游标并补齐自检；`AppServer.readLine` 复用 64 KiB 缓冲并增加 4 MiB 单行上限。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：[CodexContextProbe.swift](../Sources/AudioInput/Enhancement/CodexContextProbe.swift#L137-L156)（`copyThreadId`）、[L179-L191](../Sources/AudioInput/Enhancement/CodexContextProbe.swift#L179-L191)（`recentText`）、[L299-L302](../Sources/AudioInput/Enhancement/CodexContextProbe.swift#L299-L302)（`AppServer.deinit`）、[L321-L343](../Sources/AudioInput/Enhancement/CodexContextProbe.swift#L321-L343)（`readLine`）
- **剪贴板** · 读到新会话链接后，失焦分支先抛错，跳过条件恢复，可能留下该链接。可在确认版本仍属本次操作时恢复，然后报告失焦，保留用户在此期间新复制的内容。
- **读取** · `readLine` 每次分配 64 KiB 缓冲，未限制单行长度，但已有整个请求的截止时间。分页只拒绝相邻重复游标，可用小夹具覆盖多页环路并拒绝重复游标。缓冲复用按实测开销决定。
- **进程** · 析构关闭输入并发送终止信号。普通 Foundation `Process` 夹具中，子进程退出后无需显式 `waitUntilExit()` 即已被回收。探针如果遇到未退出的 App Server，仍需单独验证收尾，现有证据不足以将其列为已确认的进程泄漏。

### 24. 为云端响应和纠错配置读取补齐大小上限（已完成）
- **状态**：已在第 3 批完成，抽离共享 `URLSession.boundedBytes`（复用 `NoRedirect.shared`）为 Qwen、DeepSeek、Gemini 与 `CorrectionClient` 统一 128 KiB 响应硬上限，并为 `CorrectionProvider.read`（128 KiB）与 `CloudProfile.load`（16 KiB）补齐读取上限与自检回归。
- **维度**：性能优化 · 健壮性与资源安全 · 代码精简 · 并发与类型安全
- **位置**：
  - [GeminiRecognizer.swift](../Sources/AudioInput/Recognition/GeminiRecognizer.swift#L59-L80)
  - [CorrectionClient.swift](../Sources/AudioInput/Enhancement/CorrectionClient.swift#L88-L133)
  - [QwenRecognizer.swift](../Sources/AudioInput/Recognition/QwenRecognizer.swift#L21-L22)、[L74](../Sources/AudioInput/Recognition/QwenRecognizer.swift#L74)、[L113-L119](../Sources/AudioInput/Recognition/QwenRecognizer.swift#L113-L119)（`NoRedirect`）
  - [DeepSeekRecognizer.swift](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift#L10)、[L41](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift#L41)
  - [CorrectionProvider.swift](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L120)、[L179-L187](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L179-L187)（`read`）
  - [DictionaryEntry.swift](../Sources/AudioInput/Enhancement/DictionaryEntry.swift#L31-L36)、[L68](../Sources/AudioInput/Enhancement/DictionaryEntry.swift#L68)（`save`、`validated`）
- **当前行为** · Qwen 与 DeepSeek 使用一次收齐响应的 `data(for:delegate:)`，没有应用层响应上限。纠错服务商配置也通过无上限的 `Data(contentsOf:)` 同步读取。Gemini 与纠错客户端已限长，但逐字节迭代和追加，每字节调用 `next()` 的成本与实际挂起次数需要分别量测。
- **建议** · 优先给 Qwen、DeepSeek 的响应和配置文件加硬上限。保留各服务的 HTTP 状态、取消、重定向及错误语义。若流式限长读取形成重复，再收口共享实现。请求体类型化、`NoRedirect` 复用、API Key 字符校验及词典重复编码可独立处理。
- **验证** · 补齐超限响应及旧配置读取用例，运行现有 `URLProtocol` 请求夹具，确保模型路由、JSON 键和重定向行为一致。

### 25. 减少重复 AX 查询，把粘贴能力探测延迟到需要时（已完成）
- **状态**：已在第 3 批完成，`TextInserter` 复用已解析的 `editableField`、在 `focus == field` 时跳过重复属性检查，并将增强替换中的菜单粘贴能力探测延迟到需要定向粘贴时执行。
- **维度**：性能优化
- **位置**：[TextInserter.swift](../Sources/AudioInput/Insertion/TextInserter.swift#L33-L37)（`insert`）、[L137-L164](../Sources/AudioInput/Insertion/TextInserter.swift#L137-L164)（`replace`）、[L186-L190](../Sources/AudioInput/Insertion/TextInserter.swift#L186-L190)（`pasteReplacement`）、[L253-L254](../Sources/AudioInput/Insertion/TextInserter.swift#L253-L254)（`isCurrentTarget`）、[L276-L279](../Sources/AudioInput/Insertion/TextInserter.swift#L276-L279)（`confirmationSample`）、[L344-L364](../Sources/AudioInput/Insertion/TextInserter.swift#L344-L364)（`isEditable`）
- **当前行为** · 多条写回路径重复解析 `AXEditableAncestor`，原生输入框的焦点与字段相同时还会重复检查属性。增强替换在判断 AX 直写之前就探测菜单，定向粘贴时再次查询。
- **建议** · 在同一次检查中复用已解析的字段并去重。可先判断 AX 直写能力，把菜单探测延迟到需要定向粘贴时。保留粘贴前对当前目标、内容和选区的重新核对，以及缺少粘贴能力时的错误语义。
- **验证** · 配合 #12 检查普通听写和增强，尤其是 AX 报成功但原文未变、有无定向粘贴能力、焦点变化和用户改字。实际 IPC 降幅按目标应用测量。

### 28. 千问按量付费自定义端点的信任边界（已完成）
- **状态**：已在第 3 批完成，通过 `Configuration.Source.isOfficialQwenHost(_:isPlan:)` 将千问 ASR 与纠错端点统一收紧至官方阿里/千问主机白名单和 443 端口，同步修复五段工作空间域名的空 DNS 标签校验并补齐自检。
- **维度**：安全与依赖卫生
- **位置**：
  - [QwenRecognizer.swift](../Sources/AudioInput/Recognition/QwenRecognizer.swift#L28-L36)（`init`）
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L505)、[L684-L688](../Sources/AudioInput/UI/RecognitionSettings.swift#L684-L688)
  - 参照实现：[CorrectionProvider.swift](../Sources/AudioInput/Enhancement/CorrectionProvider.swift#L139-L157)（`endpoint`）
- **当前行为** · `.payAsYouGo` 接受通过现有 HTTPS 和路径校验的自定义主机和端口，所填端点会接收到 Bearer API Key 与音频。设置页允许编辑 Base URL，CLI 也有相应环境变量。另有一处独立校验问题，纠错端点在匹配五段工作空间域名时接受空 DNS 标签。 [CLI 配置](development.md#环境变量)
- **建议** · （已确认无需支持自建 HTTPS 反代）将 `.payAsYouGo` 与纠错端点统一收紧到官方阿里/千问主机白名单和 443 端口，并同步修正纠错端点的空 DNS 标签校验。核对既有官方配置、CLI 环境变量与云端请求自检夹具的兼容性。

### 30. 临时粘贴写入剪贴板缺少 `org.nspasteboard.TransientType` 隐私标记（已完成）
- **状态**：已在第 3 批完成，`TextInserter.stageClipboard` 写入 `org.nspasteboard.TransientType` 与 `org.nspasteboard.AutoGeneratedType`，保持手动复制与剪贴板回退不变，并在 `TextInserter.selfCheck()` 中验证标记存在与恢复清理。
- **维度**：安全与依赖卫生
- **位置**：[TextInserter.swift](../Sources/AudioInput/Insertion/TextInserter.swift#L68-L69)（`insert`）、[L195-L196](../Sources/AudioInput/Insertion/TextInserter.swift#L195-L196)（`pasteReplacement`）
- **当前行为** · 普通听写和增强的临时粘贴只写入 `.string`，剪贴板历史工具可能在恢复前记录文本。支持的工具可识别 `org.nspasteboard.TransientType` 和 `org.nspasteboard.AutoGeneratedType`。
- **建议** · 给两处临时写入加标记，保持用户主动复制与剪贴板回退的现有行为。用目标应用和所用剪贴板管理器验证。标记的隐私效果取决于管理器是否遵循约定。 [剪贴板标记约定](https://nspasteboard.org/)

### 31. `App.reportError` 对非增强错误字符串使用 `privacy: .public` 落日志（已完成）
- **状态**：已在第 3 批完成，将 `App` 启动失败与非增强错误日志改为 `privacy: .private`。
- **维度**：安全与依赖卫生
- **位置**：[App.swift](../Sources/AudioInput/App.swift#L462)、[L676-L679](../Sources/AudioInput/App.swift#L676-L679)（`reportError`）
- **当前问题**：增强失败已刻意收敛为 `"Enhancement failed."`，但普通错误仍将 `message` 按 `privacy: .public` 写入系统日志。底层 `URLError` 或 `CocoaError` 的 `localizedDescription` 可能包含本机用户名路径或完整 URL。
- **建议方案**：对未知来源的 `error.localizedDescription` 改用默认 `privacy: .private`（或仅公开固定错误码/类别）。
- **预期收益**：进一步收紧 macOS 统一日志中的本机路径与网络信息暴露。
- **潜在风险**：低；本机排查详细系统报错文本时需启用 private 日志查看。

### 32. `CommandGesture` 丢键自愈与 `HotKey` 指针生命周期及滚动开销优化（已完成）
- **状态**：已在第 3 批完成，`CommandGesture.flagsChanged` 在后续修饰键事件表明原侧已抬起时清除过期手势并允许新按压生效（附回归自检）；`HotKey.handleCommandEvent` 在无活跃手势或录音时跳过空闲滚轮/鼠标中断调用。
- **维度**：健壮性与资源安全 · 并发与类型安全 · 性能优化
- **位置**：
  - [CommandGesture.swift](../Sources/AudioInput/Dictation/CommandGesture.swift#L26-L34)（`flagsChanged`）
  - [HotKey.swift](../Sources/AudioInput/Dictation/HotKey.swift#L81-L86)、[L106](../Sources/AudioInput/Dictation/HotKey.swift#L106)、[L129](../Sources/AudioInput/Dictation/HotKey.swift#L129)、[L154](../Sources/AudioInput/Dictation/HotKey.swift#L154)、[L171-L181](../Sources/AudioInput/Dictation/HotKey.swift#L171-L181)、[L209-L212](../Sources/AudioInput/Dictation/HotKey.swift#L209-L212)
- **当前行为** · 如果松键事件丢失，后续修饰键事件可能没有清掉 `pending`。C 回调用 `passUnretained`，应用正常退出时已调用 `invalidate()`。空闲时收到滚轮等事件也会进入中断逻辑，实际调度开销待测。
- **建议** · 优先在后续事件表明当前侧已抬起时清除过期手势。复用现有退出清理，只有出现新的拥有者或销毁入口时才需要重新设计 C 回调生命周期。快捷键 ID 命名可随相关改动处理。

---

## 阶段四 · 按测量或实际改动推进（已完成）

### 1. 云端客户端重复创建 `URLSession`，连接复用机会待测（已完成）
- **状态**：已在第 4 批完成，新增共享无状态会话 `URLSession.cloud15s` / `cloud30s` / `cloud60s120s`（显式禁用 `httpCookieStorage`、`httpShouldSetCookies`、`urlCredentialStorage`、`urlCache`），由 Qwen、DeepSeek、Gemini 与 `CorrectionClient` 复用，保留原超时设置与测试会话注入入口，并在 `QwenSelfCheck` 校验隔离属性。
- **维度**：健壮性与资源安全 · 性能优化
- **位置**：
  - [QwenRecognizer.swift](../Sources/AudioInput/Recognition/QwenRecognizer.swift#L47-L50)（`QwenRecognizer.init`）
  - [DeepSeekRecognizer.swift](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift#L14-L17)（`DeepSeekRecognizer.init`）
  - [GeminiRecognizer.swift](../Sources/AudioInput/Recognition/GeminiRecognizer.swift#L33-L36)（`GeminiRecognizer.init`）
  - [CorrectionClient.swift](../Sources/AudioInput/Enhancement/CorrectionClient.swift#L68-L80)（`CorrectionClient.init`）
  - [SupplementRecognition.swift](../Sources/AudioInput/Enhancement/SupplementRecognition.swift#L32-L46)（`SupplementRecognition.loadRecognizer`）
  - [App.swift](../Sources/AudioInput/App.swift#L525-L529)（`reloadCloudProfiles`）、[App.swift](../Sources/AudioInput/App.swift#L821-L835)（`requestRefine`）
- **当前行为** · 四个客户端在未注入会话时各自创建 ephemeral 会话。启动、打开设置或保存云端配置时，`reloadCloudProfiles()` 最多为四个来源构造识别器来判断配置是否有效。每次增强也可能新建识别和纠错会话。
- **复核结果** · 在本机用 `URLProtocol` 夹具检查无会话级 delegate 的配置。未发请求的会话、请求完成后的会话和任务级 delegate 均释放。Mach 端口泄漏和 TCP/TLS 握手收益尚无实测。
- **建议** · 若要减少配置查询开销，先复用同一套校验，避免仅为判断配置状态创建会话。需要改善连续请求延迟时，再测连接复用，保留原有超时与注入入口。ephemeral 会话仍有默认的内存 Cookie 存储，共享时应明确 Cookie 和凭据的隔离策略。 [URLSession](https://developer.apple.com/documentation/foundation/urlsession) · [Cookie 存储](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/httpcookiestorage?changes=_6)

### 2. Core ML CTC 解码的指针类型、Float16 转换与冗余清零（已完成）
- **状态**：已在第 4 批完成，在 `SenseVoiceCoreML.transcribe` 中按 `dataType` 分支后再绑定指针、按需分配 `row`、对 `waveform`/`speech` 改为仅清零尾部填充、用 `vImageConvert_Planar16FtoPlanarF` 加速 Float16 特征与 logits 转换，并补充 Float16 转换与标签清理自检；`--verify-coreml` 与 `--transcribe-batch` 转写结果一致，120 秒样本实测耗时 0.30–0.38s（基线 0.34–0.38s）。
- **维度**：性能优化 · 并发与类型安全
- **位置**：[SenseVoiceCoreML.swift](../Sources/AudioInput/Recognition/SenseVoiceCoreML.swift#L91-L153)（`SenseVoiceCoreML.transcribe`）
- **当前行为** · `assumingMemoryBound(to: Float.self)` 在数据类型分支之前执行。它不会重新绑定内存，`.float16` 路径也没有用这个 `Float` 指针读值。这里可以消除不正确的指针类型假设，尚未证实发生错误类型读取或实际故障。
- **开销** · Float16 路径每帧标量转换 25,055 个值。按代码支持的 1,804 帧上限估算，单段约 4,520 万次转换。两种类型都分配 `row`，`waveform` 和 `speech` 都先整块清零再覆盖有效前缀。非 `.float32` 特征还逐元素经 `NSNumber` 读取。
- **建议** · 先按数据类型分支，按需分配缓冲，只清零尾部填充。若采样显示标量转换占比较大，再评估 `vImageConvert_Planar16FtoPlanarF`。验证 stride、非有限值、并列最大值和最终 CTC 输出，用真实模型比较耗时。

### 5. WAV 编码逐样本追加，云端请求另有组包开销（已完成）
- **状态**：已在第 4 批完成，120 秒合成音频实测逐样本追加 20.5ms、单次预分配写入 2.4ms（快约 8.6 倍且字节完全一致）；`AudioRecorder.wav` 已改为单次预分配写入并校验 32 位 RIFF 上限，`DeepSeekRecognizer` 预留 multipart 容量，`AudioRecorder.selfCheck()` 补齐 WAV 头与边界样本校验。
- **维度**：性能优化 · 并发与类型安全
- **位置**：
  - [AudioRecorder.swift](../Sources/AudioInput/Dictation/AudioRecorder.swift#L101-L124)（`AudioRecorder.wav`）
  - [DeepSeekRecognizer.swift](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift#L29-L31)（`recognize`）
  - [QwenRecognizer.swift](../Sources/AudioInput/Recognition/QwenRecognizer.swift#L58-L70)（`recognize`）
  - [GeminiRecognizer.swift](../Sources/AudioInput/Recognition/GeminiRecognizer.swift#L44-L55)（`recognize`）
- **当前行为** · 120 秒、16 kHz 的录音会执行 192 万次逐样本 `Data.append`。DeepSeek 在小型 multipart 头部之后追加完整 WAV，Qwen 和 Gemini 则把 WAV 转成 base64 后组装 JSON。实际扩容次数、桥接成本与端到端收益尚无测量。
- **建议** · 先用 120 秒合成音频量 WAV 编码和请求组包。若逐样本调用占主要成本，可一次写入预分配的 WAV 缓冲，保留小端 PCM、舍入、削波和非有限样本处理，校验 RIFF 长度。按热点再决定是否预留 multipart 容量或类型化 JSON。
- **验证** · 现有云端识别自检比较三家服务的请求结构和 WAV 字节。优化时补测长录音和边界样本。

### 10. 模型下载进度回调逐次切到主 actor（已完成）
- **状态**：已在第 4 批完成，`LocalModel.ModelDownload` 按 50ms 节流进度回调，同时保证首包与完成必报，并在 `LocalModel.selfCheck()` 补齐多分块节流验证。
- **维度**：性能优化
- **位置**：[LocalModel.swift](../Sources/AudioInput/Recognition/LocalModel.swift#L111-L113) 与 [L143-L147](../Sources/AudioInput/Recognition/LocalModel.swift#L143-L147)（`download`）、[L302-L308](../Sources/AudioInput/Recognition/LocalModel.swift#L302-L308)（`ModelDownload.didWriteData`）
- **当前行为** · 每次 `didWriteData` 都创建一个 `Task { @MainActor in progress(...) }`。回调粒度由 `URLSession` 决定，界面已对字节数和进度取最大值。任务数量及主线程影响待实测。
- **建议** · 若存在明显开销，在下载代理内按时间节流，保证首个进度和成功完成仍可见。验证多个文件间的累计进度、校验状态切换及取消。

### 11. 录音计时重复更新浮层、菜单与设置（已完成）
- **状态**：已在第 4 批完成，`FeedbackPresenter` 新增 `onElapsedTick` 并将每秒录音计时与全量状态切换分离，复用意图屏幕避免重复窗口枚举；`StatusOverlay.updateElapsed` 单次布局并保留无障碍标签与多屏跟随，`StatusMenu.updateElapsed` 仅更新标题/提示/无障碍标签，不再重复重建图标或刷新设置窗口。
- **维度**：性能优化
- **位置**：
  - [FeedbackPresenter.swift](../Sources/AudioInput/UI/FeedbackPresenter.swift#L74-L83)（`present`）、[L101-L104](../Sources/AudioInput/UI/FeedbackPresenter.swift#L101-L104)（`flash`）、[L113-L131](../Sources/AudioInput/UI/FeedbackPresenter.swift#L113-L131)（`scheduleElapsedUpdates`）
  - [App.swift](../Sources/AudioInput/App.swift#L375-L376)、[L422-L423](../Sources/AudioInput/App.swift#L422-L423)（`stateChanged`）、[L697-L706](../Sources/AudioInput/App.swift#L697-L706)（`refreshMenu`）、[L784-L789](../Sources/AudioInput/App.swift#L784-L789)（`startRecording`）
  - [StatusMenu.swift](../Sources/AudioInput/UI/StatusMenu.swift#L80-L120)（`update`）
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L428-L464)（`update`）、[L607](../Sources/AudioInput/UI/RecognitionSettings.swift#L607)（`refreshEnhancementStatus`）
  - [StatusOverlay.swift](../Sources/AudioInput/UI/StatusOverlay.swift#L187-L212)（`show`、`updateElapsed`）
- **当前行为** · `FeedbackPresenter` 每秒调用 `overlay.updateElapsed`，再调用 `overlay.show`，继而经 `onChange` 触发 `App.refreshMenu()`。两次浮层更新会重复布局，菜单和已创建的设置窗口也会重复刷新。只有面对外部应用的多屏路径会枚举 WindowServer 窗口。
- **建议** · 每秒更新需要计时的文本和位置，减少相同图像、快捷键名称和设置状态的计算。保留菜单计时、浮层无障碍文本及多屏跟随。跨屏跟随仍需判断目标屏幕是否变化。
- **验证** · 分别测单屏、多屏和录音中途换屏。实际 IPC 次数和主线程收益待采样。

### 26. 本地 ONNX 和 Core ML 在 actor 内同步加载与推理（已评估保留）
- **状态**：已在第 4 批完成实测评估。Apple Silicon 上 Core ML 冷加载+短句 0.16s、热短句 15–18ms、120 秒音频 0.30–0.38s，且应用单次只执行一路听写/测试；在 macOS 13 部署目标下（不支持 `DispatchSerialQueue.asUnownedSerialExecutor`），若在 actor 内引入 `await` 挂起会带来 `model`/`lastModel` 重入风险，因此保持现有同步 actor 隔离。
- **维度**：性能优化 · 并发与类型安全
- **位置**：
  - [LocalRecognizer.swift](../Sources/AudioInput/Recognition/LocalRecognizer.swift#L154-L173)（`recognizeONNX`）
  - [SenseVoiceCoreML.swift](../Sources/AudioInput/Recognition/SenseVoiceCoreML.swift#L12-L55)（`prepare`、`load`、`recognize`）
- **当前行为** · `LocalRecognizer` 和 `SenseVoiceCoreML` 的 actor 方法同步执行模型加载与原生推理，占用协作执行器线程。当前没有测量证明线程池饥饿或 UI 可感知卡顿。
- **建议** · 先对冷加载、长音频以及并发预热采样。若问题确实来自执行器阻塞，再考虑把重型调用移到串行执行队列。保留模型缓存与串行访问，验证 `await` 带来的重入、取消和 `lastModel` 更新顺序。

### 27. 主线程上的同步磁盘/钥匙串 IPC 与测试 WAV 解码（已完成）
- **状态**：已在第 4 批完成，将 `RecognitionSettings.testRecognition()` 中的测试 WAV 解码移至 `Task.detached(priority: .userInitiated)` 并保留取消检查；`CloudProfile.load` 仅在切页读取 <16 KiB 本地文件（旧钥匙串仅首次迁移一次），保持同步以避免切页草稿竞态。
- **维度**：性能优化
- **位置**：
  - [Configuration.swift](../Sources/AudioInput/Configuration.swift#L166-L200)（`CloudProfile.load`、`legacyProfile`）
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L511)（`loadSource`）、[L658](../Sources/AudioInput/UI/RecognitionSettings.swift#L658)（`testRecognition`）
- **当前行为** · 设置在需要读取磁盘配置时同步调用 `CloudProfile.load`。千问旧配置还可能触发钥匙串查询和迁移。测试 WAV 同步解码，随包样本约 38 KB，实际延迟待测。
- **建议** · 先测设置初始化和服务切换，优先观测钥匙串迁移。若需要将读取移出主线程，需选择实际在主 actor 之外运行的入口。把解码移进当前继承主 actor 的 `testTask` 仍在主线程。异步返回时核对选中服务和用户草稿，避免过期结果回填。

### 29. 拆分超大文件：`App.swift`（918 行）与 `RecognitionSettings.swift`（875 行）（阶段性完成）
- **状态**：已在第 4 批将独立 CLI 编排与 `--self-check` 迁出至 [AppCLI.swift](../Sources/AudioInput/AppCLI.swift)（`App.swift` 降至 689 行）；`RecognitionSettings.swift` 保留当前内聚结构，后续随具体设置页需求再逐页拆分。
- **维度**：架构与可读性
- **位置**：
  - [App.swift](../Sources/AudioInput/App.swift#L1-L918)（`runCommand` L99–L306、`applicationDidFinishLaunching` L326–L465、`openSettings` L561–L653、`requestRefine` L793–L887）
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L3-L850)（44 个存储属性 L34–L116；15 参数 169 行 `init` L122–L290）
- **当前行为** · `App.swift` 同时承担 CLI、应用生命周期、设置协调和增强。`RecognitionSettings.swift` 混合了三个页面的视图、下载、测试与草稿状态，纠错、词典和 Memory 已各有独立子视图。
- **建议** · 若要减小文件，先迁移独立的 CLI 自检和转写编排。设置页随具体修改逐页拆，保留窗口关闭清理、键盘焦点、粘贴监听和 VoiceOver 行为。文件行数仅作为定位线索。

### 33. 拆分内嵌自检代码并清理重复断言工具（已完成）
- **状态**：已在第 4 批将大段内嵌自检分别拆分至 [SupplementRecognitionSelfCheck.swift](../Sources/AudioInput/Enhancement/SupplementRecognitionSelfCheck.swift) 与 [InsertionSafetySelfCheck.swift](../Sources/AudioInput/Insertion/InsertionSafetySelfCheck.swift)（原文件分别降至 112 行与 391 行），移除 `SupplementRecognition` 自检中未读取的 `var cancelled`，并修复 `CorrectionFixture` 响应构造失败时静默返回的问题。
- **维度**：架构与可读性 · 代码精简
- **位置**：
  - [InsertionSafety.swift](../Sources/AudioInput/Insertion/InsertionSafety.swift#L400-L972)（572 行自检占 59%）
  - [SupplementRecognition.swift](../Sources/AudioInput/Enhancement/SupplementRecognition.swift#L113-L474)（自检占 76%；L362/L377 含未读取的 `var cancelled`）
  - [CorrectionSelfCheck.swift](../Sources/AudioInput/Enhancement/CorrectionSelfCheck.swift#L4-L162)（L287 夹具构造响应失败时直接返回）
  - [QwenSelfCheck.swift](../Sources/AudioInput/Recognition/QwenSelfCheck.swift#L3-L83)（实际同时测试 Qwen/DeepSeek/Gemini）
- **当前行为** · `InsertionSafety` 与 `SupplementRecognition` 含大量内嵌自检，`CorrectionFixture` 有一处构造响应失败时直接返回的分支，`SupplementRecognition` 自检还留有未读取变量。
- **建议** · 优先局部清理死变量及夹具静默失败。需要移动大段自检时，可按文件逐步拆分并保留发布包的 `--self-check` 入口。短断言工具可留在各自的夹具里。

### 34. 消除 AppKit 样板重复、启用表格单元格复用与补齐边界清理（已完成）
- **状态**：已在第 4 批启用 `DictionarySettingsView` 表格单元格复用并改用列标识符判断；消除 `MemorySettingsView` 与 `CorrectionSettingsView` 的双重 `refreshControls()`；`RecognitionSettings.saveProfile()` 保存后清理旧 `cloudDrafts[source]`；`ShortcutEditor` 补充 `windowWillClose` 事件监听兜底清理。
- **维度**：代码精简 · 性能优化 · 健壮性与资源安全
- **位置**：
  - [DictionarySettingsView.swift](../Sources/AudioInput/UI/DictionarySettingsView.swift#L86-L101)、[L167-L184](../Sources/AudioInput/UI/DictionarySettingsView.swift#L167-L184)（无单元格复用、按列索引硬编码判断）、[L195-L202](../Sources/AudioInput/UI/DictionarySettingsView.swift#L195-L202)
  - [MemorySettingsView.swift](../Sources/AudioInput/UI/MemorySettingsView.swift#L25-L39)、[L66-L68](../Sources/AudioInput/UI/MemorySettingsView.swift#L66-L68)（双重 `refreshControls`）、[L86-L93](../Sources/AudioInput/UI/MemorySettingsView.swift#L86-L93)
  - [CorrectionSettingsView.swift](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L97-L99)（双重 `refreshControls`）、[L212](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L212)（`try? selected?.preset` 吞错）、[L242-L253](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L242-L253)
  - [RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L477-L478)、[L629-L642](../Sources/AudioInput/UI/RecognitionSettings.swift#L629-L642)（保存后未清旧 `cloudDrafts[source]`）、[L856-L875](../Sources/AudioInput/UI/RecognitionSettings.swift#L856-L875)
  - [ShortcutEditor.swift](../Sources/AudioInput/UI/ShortcutEditor.swift#L69-L70)、[L102-L106](../Sources/AudioInput/UI/ShortcutEditor.swift#L102-L106)（失焦时移除 `monitor`）
  - [StatusMenu.swift](../Sources/AudioInput/UI/StatusMenu.swift#L189-L190)
- **当前行为** · 词典表未复用单元格，纠错与 Memory 部分更新路径重复调用 `refreshControls()`。云端配置保存后旧草稿可能暂留，正常切源会写入已规范化的当前值，关窗则清空。快捷键编辑器在失去 key window 状态时移除监听，关闭路径的独立清理可作兜底。
- **建议** · 局部删除重复刷新，若大词典滚动有可见成本再启用单元格复用。保留现有草稿与焦点行为，随相关修改清理重复控件代码。

### 35. 魔数、类型往返与零散冗余（已完成）
- **状态**：已在第 4 批统一清理：`DeepSeekRecognizer` 改用 `AudioRecorder.maxSeconds` 与静态 `endpoint`、`GeminiRecognizer` 缓存静态 `endpoint`、`SenseVoiceCoreML` 改用 `vDSP_svesq` 与静态编译正则、`CorrectionClient`/`CorrectionProvider` 移除冗余 `Input.init` 与重复 `preset`/`endpoint()` 解析、`CorrectionMemory.hasContent` 免拷贝判空、`StatusMenu`/`RecognitionSettings`/`CorrectionSettingsView` 消除 `representedObject` 字符串往返、`StatusOverlay` 由 `edgeInsets` 计算约束常量、`ScreenGlow` 复用 `options`、`TextInserter` 移除未使用 `focus` 参数、`InsertionConfirmation` 与 `DictationController` 移除恒真判断、`App.localRecognition` 移除 `@MainActor` 内冗余 `MainActor.run`。
- **维度**：并发与类型安全 · 代码精简 · 性能优化
- **位置**：
  - [Package.swift](../Package.swift#L4)、[L26](../Package.swift#L26)（相对 `.build/vendor/...` 链接参数）
  - [Configuration.swift](../Sources/AudioInput/Configuration.swift#L68-L101)（`EnhancementSettings` 字符串键）
  - [DeepSeekRecognizer.swift](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift#L22)、[L33](../Sources/AudioInput/Recognition/DeepSeekRecognizer.swift#L33)（魔数 `120` 与硬编码 URL `!`）；[GeminiRecognizer.swift](../Sources/AudioInput/Recognition/GeminiRecognizer.swift#L51)（每次请求重解析 `URL(string:)!`）
  - [SenseVoiceCoreML.swift](../Sources/AudioInput/Recognition/SenseVoiceCoreML.swift#L66)（标量 RMS 可换 `vDSP_svesq`）、[L154](../Sources/AudioInput/Recognition/SenseVoiceCoreML.swift#L154)（每段重编译正则）
  - [CorrectionClient.swift](../Sources/AudioInput/Enhancement/CorrectionClient.swift#L21-L25)（冗余 `Input.init`）、[L69-L75](../Sources/AudioInput/Enhancement/CorrectionClient.swift#L69-L75)（重复解析 `preset`/`endpoint()`）；[CorrectionMemory.swift](../Sources/AudioInput/Enhancement/CorrectionMemory.swift#L32-L34)（仅判空却拷贝字符串）
  - [StatusMenu.swift](../Sources/AudioInput/UI/StatusMenu.swift#L66)、[RecognitionSettings.swift](../Sources/AudioInput/UI/RecognitionSettings.swift#L541-L542)、[CorrectionSettingsView.swift](../Sources/AudioInput/UI/CorrectionSettingsView.swift#L40)（`representedObject` 经 `rawValue` 字符串往返）
  - [StatusOverlay.swift](../Sources/AudioInput/UI/StatusOverlay.swift#L367)、[L385](../Sources/AudioInput/UI/StatusOverlay.swift#L385)（与 `edgeInsets` 隐式耦合的魔数 `-26`）；[ScreenGlow.swift](../Sources/AudioInput/UI/ScreenGlow.swift#L138)、[L148](../Sources/AudioInput/UI/ScreenGlow.swift#L138-L148)（重复读取 `currentSystemPresentationOptions`）
  - [TextInserter.swift](../Sources/AudioInput/Insertion/TextInserter.swift#L265-L271)（未使用的 `focus` 参数）；[InsertionConfirmation.swift](../Sources/AudioInput/Insertion/InsertionConfirmation.swift#L57-L59)（恒真 `!observations.contains(.diverged)`）；[DictationController.swift](../Sources/AudioInput/Dictation/DictationController.swift#L63)（恒真 `announce`）；[App.swift](../Sources/AudioInput/App.swift#L486-L496)（已在 `@MainActor` 闭包内冗余 `await MainActor.run`）
- **复核结果** · 在本机 Swift 6.4.2 下，从 `/private/tmp` 使用 `swift build --package-path` 并强制重新链接成功。日志显示链接步骤在仓库目录执行。`Context.packageDirectory` 可用于需要绝对路径的场景，当前构建路径无需因此改变。
- **建议** · 随相关改动处理已有重复常量、未使用参数和冗余判断。修改 UserDefaults 键、正则或 UI 对象表示时，保留兼容性和现有行为。
