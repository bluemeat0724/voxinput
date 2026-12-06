# VoxInput macOS 签名、打包与发布

普通 SwiftPM 构建和自检见 [构建与验证](development.md)。本页适用于签名 `.app`、检查系统授权与生成发行产物。

## 本机签名与开发版

| 版本 | 固定安装路径 | Bundle ID |
| --- | --- | --- |
| VoxInput 开发版 | `~/Applications/VoxInput 开发版.app` | `local.audio-input.phase1-check` |
| VoxInput 正式版 | `/Applications/VoxInput.app` | `local.audio-input` |

常规升级复用同一路径、Bundle ID 和签名身份，替换前先退出对应的应用。并排验证时使用上表中的开发版。两版使用各自的偏好设置，共用 `~/Library/Application Support/audio_input/` 下的模型和服务配置。测试全局快捷键时只运行待测版本。macOS 会用签名中的指定要求识别新版是否仍是已授权的应用。 [Apple 代码签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)

默认签名身份为 `AudioInput Local Signing`。首次配置时，先按下节确认钥匙串里有没有可复用的身份。确实缺失时再运行 `sh scripts/create-signing-identity.sh`。脚本创建自签名证书并导入对应私钥。存在多个同名身份时，设置 `AUDIO_INPUT_SIGNING_IDENTITY` 为原证书的 40 位 SHA-1 指纹。

退出正在运行的开发版后，从仓库根目录构建并验证。

```sh
app="$HOME/Applications/VoxInput 开发版.app"
sh scripts/build-app.sh &&
/usr/bin/codesign --verify --strict "$app" &&
/usr/bin/codesign -d -r- "$app" &&
"$app/Contents/MacOS/VoxInput" --self-check &&
open "$app"
```

所有包内修改完成后再签名。开发版的指定要求应包含 `local.audio-input.phase1-check` 和原签名证书条件。首次运行时在「隐私与安全」按需授权麦克风、辅助功能，以及单独 Command 快捷键所需的输入监控。权限异常时，先核对实际运行的路径、Bundle ID 和指定要求，再到系统设置处理对应 App 的权限。更换签名身份后，重新验证受影响的权限。

## 签名诊断

在构建所在的用户登录会话中列出签名身份。

```sh
/usr/bin/security find-identity -p codesigning
```

1. 受限执行环境显示 `0 identities found` 时，先在能访问该用户登录钥匙串的环境复查同一命令。签名身份由证书和对应的私钥组成。单看证书列表无法判断是否能签名。
2. 自签名身份可能出现在匹配列表中，带 `CSSMERR_TP_NOT_TRUSTED`，同时有效身份列表为空。先用现有身份在独立暂存目录试签。避免为了这条提示新建同名证书或调整系统信任。
3. 分开记录身份是否可见、是否实际签名成功、`codesign --verify --strict` 和指定要求检查是否通过，以及目标 App 的权限是否实测。Gatekeeper 和公证属于分发验收。

只验证正式版封包时，可在空暂存目录完成签名和自检，保留已安装应用供日常使用。

```sh
(
    set -e
    staging="$(mktemp -d)"
    trap 'rm -rf "$staging"' EXIT
    sh scripts/build-app.sh --release "$staging"
    app="$staging/VoxInput.app"
    /usr/bin/codesign --verify --strict -R='identifier "local.audio-input"' "$app"
    /usr/bin/codesign -d -r- "$app"
    "$app/Contents/MacOS/VoxInput" --self-check
)
```

## 制作本地签名 DMG

从仓库根目录执行。脚本独立构建正式版，核验 `local.audio-input`，运行包内自检，再生成 DMG 和对应的 SHA-256 文件。

```sh
sh scripts/package-dmg.sh &&
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' scripts/resources/Info.plist)" &&
(cd .build/dist && shasum -a 256 -c "VoxInput-${version}-macOS-arm64.dmg.sha256")
```

产物位于 `.build/dist/`。安装或升级时，先退出已安装的正式版，再从磁盘映像把 `VoxInput.app` 拖到「应用程序」并替换原文件。从旧版 `AudioInput.app` 迁移时避免同时安装两个应用，它们共用同一 Bundle ID。安装后按需要重新确认权限。

## 对外分发

当前打包脚本用于本地签名预发行包，签名命令使用 `--timestamp=none`。要发布可通过常规 Gatekeeper 检查的 DMG，使用 Apple 的 `Developer ID Application` 身份签名，启用 Hardened Runtime 与安全时间戳，用 `notarytool` 提交公证并用 `stapler` 附上票据。对最终分发的磁盘映像重新生成 SHA-256，验证下载、安装和启动流程。 [Apple 公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) · [公证签名要求](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)
