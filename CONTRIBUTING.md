# Contributing

感谢你参与 Dock Mirror。

## 开发环境

- macOS 13 或更高版本
- Swift 6 工具链
- Xcode 或 Command Line Tools

## 本地构建

```bash
./build-app.sh
open DockMirror.app
```

提交前请手动检查以下功能

- 显示屏选择不会在系统 Dock 屏幕产生重复 Dock
- 添加和删除应用可以持久化
- Dock 图标可以拖拽排序
- 鼠标悬停不会造成图标持续闪烁
- 屏幕连接变化后 Dock 可以刷新

请不要提交 `.build`、`DockMirror.app`、压缩包或系统元数据。提交信息建议使用清晰的动词开头，例如 `fix: stabilize hover rendering`。
