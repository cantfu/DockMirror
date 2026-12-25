# Dock Mirror 基本设计

## 产品目标

Dock Mirror 让用户在连接的每一块显示器底部都看到一组一致的应用入口。它保留 macOS 原生窗口和应用启动能力，同时提供更明确的多屏体验。

## 第一版范围

1. 多屏显示
   - 用户选择需要显示镜像 Dock 的屏幕
   - 多屏首次运行默认排除主屏幕，避免与系统 Dock 重叠
   - 每个被选择的屏幕创建一个独立的无边框 AppKit 窗口
   - 窗口加入所有 Space，并支持全屏辅助显示
   - 监听屏幕连接变化并自动重建
2. 应用入口
   - 访达、Safari、终端、备忘录、音乐、系统设置作为默认项目
   - 通过 NSOpenPanel 添加任意 `.app` 应用
   - 右键删除应用
   - 拖拽图标排序并持久化
   - 读取系统应用图标，缺失时回退到 SF Symbols
   - 点击后通过 `NSWorkspace` 启动应用
3. 外观
   - 毛玻璃胶囊容器
   - 图标尺寸调节
   - 悬停放大
   - 运行状态指示点
4. 设置
   - 显示屏选择
   - Dock 项目管理
   - 图标缩放
   - 运行状态指示点
   - 菜单栏入口和设置窗口

## 技术结构

- `DockMirrorApp.swift` 负责 SwiftUI 场景、菜单栏入口和设置界面
- `DockModel` 是共享状态模型，保存偏好设置并管理所有屏幕窗口
- `DockWindowController` 是每个屏幕对应的 AppKit 控制器
- `DockPanel` 和 `DockItemButton` 负责 Dock 的视觉和交互
- `build-app.sh` 负责用 Swift Package Manager 编译并生成 `.app`

## 关键取舍

系统 Dock 由 macOS 私有行为管理，公开 API 不支持把同一个系统 Dock 同时固定到所有屏幕，也没有可靠的公开 API 查询 Dock 当前固定在哪块屏幕。因此本项目采用独立悬浮窗口模拟 Dock，并把显示屏选择交给用户。首次运行排除主屏幕作为减少重复 Dock 的安全默认值。窗口层级使用 `.floating`，集合行为使用 `.canJoinAllSpaces` 和 `.fullScreenAuxiliary`。

## 后续迭代

- 更精确的鼠标边缘自动隐藏与唤回
- 最近使用应用和正在运行应用分区
- 快捷键
- 记忆每块屏幕的位置与尺寸
- 使用辅助功能权限后提供更接近系统 Dock 的窗口避让策略

登录启动暂不纳入当前版本。
