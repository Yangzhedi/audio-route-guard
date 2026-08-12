<p align="center">
  <img src="assets/AppIcon.png" width="160" alt="Audio Route Guard icon">
</p>

# Audio Route Guard

一个轻量的 macOS 菜单栏工具：让指定麦克风只负责声音输入，阻止它连接后抢走耳机或扬声器的声音输出。

## 功能

- 自动把输入切换到所选麦克风。
- 麦克风抢占输出时，优先恢复到麦克风接入前正在使用的耳机或扬声器。
- 菜单栏实时显示当前输入、输出与守护状态。
- 可自主选择首选麦克风和首选输出，不绑定具体设备品牌。
- 支持暂停、启用和立即纠正。
- 配置仅保存在本机，不录音、不上传数据、不访问网络。

## 安装

1. 从 [Releases](../../releases/latest) 下载 DMG 或 ZIP。
2. 将 `Audio Route Guard.app` 拖入 Applications。
3. 第一次打开时，应用会读取 macOS 当前的默认输入和输出；之后可以在菜单栏修改“首选麦克风”和“首选输出”。

当前公开构建使用本地签名，尚未经过 Apple Developer ID 公证。如果 macOS 阻止首次启动，可在 Finder 中右键 App，选择“打开”并确认。请只从本仓库的 Releases 下载。

## 使用

- **首选麦克风**：需要固定作为声音输入的 USB、无线或其他麦克风。
- **备用输出**：麦克风接入前的输出不可用时使用的耳机或扬声器。
- **立即纠正**：马上应用当前选择。
- **暂停自动纠正**：保留菜单栏，但停止后台修改音频路由。

工具会持续记住当前正在使用的非麦克风输出。先连接耳机、再连接麦克风时，即使 macOS 把输出切给麦克风，也会恢复到刚才的耳机；只有该耳机已经不可用时，才使用备用输出或其他可用设备。操作提示会在数秒后自动消失。

用户手动选择的设备会保存在本机配置中，后续启动会继续使用上次的选择，不会被系统当时的默认设备覆盖。

## 系统要求

- macOS 13 或更高版本。
- 同一个安装包同时兼容 Apple Silicon Mac 和 Intel Mac，用户无需安装额外组件。

## 从源码构建

需要安装 Xcode Command Line Tools：

```bash
./scripts/build.sh
```

生成文件位于 `dist/`：

- 同时兼容 Apple Silicon 与 Intel Mac 的 DMG
- 同时兼容 Apple Silicon 与 Intel Mac 的 ZIP
- SHA-256 校验文件

默认使用 ad-hoc 本地签名。拥有 Apple Developer ID 时，可以传入签名身份：

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build.sh
```

Developer ID 构建仍需另外提交 Apple 公证后再公开分发。

## 配置位置

```text
~/Library/Application Support/AudioRouteGuard/config.plist
```

应用会为当前用户安装并管理自己的 LaunchAgent，用于登录后持续守护音频路由。
