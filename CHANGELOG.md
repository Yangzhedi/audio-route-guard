# Changelog

## 1.1.0

- 支持从菜单自主选择麦克风和输出设备。
- 使用 CoreAudio 统一读取、验证和纠正音频路由。
- 修复已经纠正成功但仍显示“未发现 DJI Mic”的旧提示问题。
- 操作提示在 5 秒后自动清除。
- 后台辅助程序随 App 一起分发，并按当前用户动态安装。
- Release 改为 Universal 2 构建，兼容 Apple Silicon 与 Intel Mac。
