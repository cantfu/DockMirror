# Dock Mirror

Dock Mirror 是一个原生 macOS SwiftUI 原型，用独立的悬浮窗口在每个屏幕底部显示同一组应用 Dock。它适合验证“所有屏幕同时拥有 Dock”的交互方向。

## 当前能力

- 按显示屏选择是否创建 Dock
- 多屏首次运行默认只选择非主屏幕，避免与系统 Dock 重叠
- 跨 Space 和全屏窗口显示
- 点击图标打开应用
- 拖拽 Dock 图标排序
- 右键移除应用
- 从设置窗口添加任意 `.app` 应用
- 恢复默认 Dock 项目
- 菜单栏控制器
- 设置窗口
- 图标大小、悬停缩放、运行指示点
- 屏幕热插拔后自动重建窗口

## 构建与运行

```bash
cd /Users/cantfu/Documents/local/DockMirror
./build-app.sh
open DockMirror.app
```

项目使用 Swift Package Manager，不依赖完整 Xcode。当前环境可以用 Command Line Tools 构建。

## 开源信息

项目采用 MIT License。贡献前请阅读 `CONTRIBUTING.md`，版本变更记录位于 `CHANGELOG.md`。

## 赞赏支持

如果 Dock Mirror 对你有帮助，欢迎通过 GitHub 页面支持项目维护。

[打开赞赏页面](DONATE.md)

![赞赏二维码](docs/assets/donation-qr-placeholder.svg)

二维码文件位于 `docs/assets/donation-qr-placeholder.svg`。发布者可以替换为真实收款二维码，README 和软件内入口会继续指向同一个 GitHub 页面。

## 产品边界

macOS 系统 Dock 本身由系统控制，无法通过公开 API 让同一个系统 Dock 在所有屏幕同时常驻。因此原型使用 AppKit 多窗口实现“镜像 Dock”。屏幕选择保存在用户偏好中，默认排除主屏幕，用户可以在设置里手动调整。

登录启动暂不包含在当前版本中。
