<img src="Design/CropTack-dark.svg" width="80" alt="CropTack">

# CropTack

[English](README.en.md) · [使用手册](GUIDE.md) · [版本记录](CHANGELOG.md) · [参与开发](CONTRIBUTING.md) · [安全报告](SECURITY.md)

把截图钉在屏幕上，像选普通文字一样拖选图中文字，按 **⌘C** 复制。

CropTack 是一款原生 macOS 菜单栏工具，支持运行 macOS 15.2 或更高版本的 Apple Silicon Mac。界面支持简体中文和英语。

[**下载 Mac 版**](https://github.com/aolast/CropTack/releases/latest) · [从源码运行](#从源码运行)

打开 arm64 版 DMG，将 CropTack 拖到「应用程序」。首次截图时按提示授予屏幕录制权限。默认使用系统自带的 Apple Vision，无需下载模型。

从 0.3.0 或更早版本升级，请先手动安装一次兼容的正式版。之后可从菜单栏「检查更新」获取 GitHub 正式版，也可在「设置 → 通用」关闭自动检查。

## 功能演示

点击预览可查看 1440 × 900 的 MP4。演示用脚本操作 CropTack 原生界面，只录制合成样本。表格示例按实际复制出的制表符数据填入演示网格。

[![框选、贴图与拖选文字](Media/01-capture.gif)](Media/01-capture.mp4)

[框选、贴图与拖选文字 · MP4](Media/01-capture.mp4)

| [标注、复制并移动图层 · MP4](Media/02-edit.mp4) | [滚轮缩放与调整透明度 · MP4](Media/03-zoom.mp4) |
| --- | --- |
| [![标注、复制并移动图层](Media/02-edit.gif)](Media/02-edit.mp4) | [![滚轮缩放与调整透明度](Media/03-zoom.gif)](Media/03-zoom.mp4) |
| [复制表格并按单元格粘贴 · MP4](Media/04-table.mp4) | [识别二维码与条码 · MP4](Media/05-scan.mp4) |
| [![复制表格并按单元格粘贴](Media/04-table.gif)](Media/04-table.mp4) | [![识别二维码与条码](Media/05-scan.gif)](Media/05-scan.mp4) |

[![上下回滚拼接长截图](Media/06-scroll.gif)](Media/06-scroll.mp4)

[上下回滚拼接长截图 · MP4](Media/06-scroll.mp4)

## 试用

| 想做什么 | 默认操作 |
| --- | --- |
| 截图并贴在屏幕上 | 按 ⌥A（Alt+A）后框选，按回车或点图钉 |
| [实时观看](GUIDE.md#实时观看) | 在单个窗口内框选或截取整窗，右键贴图开启实时观看 |
| 只复制截图 | ⌃⌥S 框选，按回车 |
| 选字和复制表格 | 拖选文字或按住 ⌘ 框选一列（可在贴图设置改用 ⌃），按 ⌘C 复制。复制表格用 ⇧⌘C |
| 校对文字或表格 | ⇧⌘E 校对选字，⇧⌘T 在原图上检查行列和单元格 |
| 打开贴图中的网址 | ⌘ + 单击直接打开。单击可编辑网址，点 ↗ 打开。拖动仍可选字 |
| 移动贴图 | 拖动边缘或行间，按住 ⌥ 可以从任何位置拖动 |
| 缩放和透明度 | 滚轮缩放，⌃ 加滚轮调整透明度 |
| 修改标注 | 在贴图上按 ⌘E，选中标注可移动、改样式或创建副本 |
| 识别二维码和条码 | 框选后或在贴图上按 ⌘B |
| 关闭贴图 | 双击或按 Esc |

也可以[手动框选滚动区域](GUIDE.md#滚动长截图)，上下滚动拼接长图。截图时的操作条支持箭头、文字、编号、高亮、马赛克、模糊和裁剪等工具。

需要演示几步操作时，在「设置 → 通用」打开[实验性录屏](GUIDE.md#实验性录屏)。框选后按 ⌘R，可分别开启麦克风和系统声音。录好后可剪掉等待过程，后台导出 MP4。原片自动保存到「下载」或自选目录。通过[录屏历史与本地视频](GUIDE.md#录屏历史与本地视频)可重新剪辑已保存的视频，也可以用「录屏与导出 → 打开视频…」选择本地 MP4 或 MOV。

## 从源码运行

安装包含 Swift 6.4 和 macOS 27 SDK 或更高版本的开发工具。在项目根目录执行以下命令。

```sh
make local
open ".build/local/CropTack Dev $(cat .local/adhoc-instance-id).app"
```

首次构建会通过 SwiftPM 下载 AI 校对所需的依赖，请预留数 GB 磁盘空间。本地开发版使用独立的六位实例编号、临时签名和系统自带的 Apple Vision，无需开发者证书或额外模型。首次截图时，请按提示授予屏幕录制权限。重新构建后，macOS 可能要求再次授权。有 Apple Development 证书时，可直接执行 `make run`。开发版默认使用 ⌃⇧A 和 ⌃⇧S，实际组合见菜单栏。

## 本地识别与隐私

截图、选字、表格和扫码在本机处理。在文字或表格校对中按 ⌘回车可以预览并选择发送给 OpenAI、Amazon Bedrock 或 Anthropic Claude 的内容。只有 Anthropic Claude 需要 macOS 27 或更高版本。AI 校对需要自备密钥，默认只发送文字，可另选附上裁剪图。确认建议后再复制。

在支持在线安装的发行版中，从「文字识别引擎」选择 PP-OCRv6 small，确认后由 CropTack 自动下载并安装。在「设置 → 文字识别」点击「测试并推荐识别引擎」，可用内置样图比较已安装的引擎。推荐不会改变当前选择。详见[识别引擎](GUIDE.md#识别引擎)和[隐私说明](PRIVACY.md)。

## 项目文档

[开发指南](DEVELOPMENT.md) · [性能记录](PERFORMANCE.md) · [功能与验证范围](ROADMAP.md) · [发布与更新](RELEASE.md)

源码采用 [Apache-2.0](LICENSE)。可选模型、运行库和更新框架沿用各自的许可，详见[第三方声明](THIRD_PARTY_NOTICES.md)。
