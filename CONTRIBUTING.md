# 参与 CropTack 开发

欢迎用中文或英语提交问题和改动。先查看[使用手册](GUIDE.md)和[已知限制](ROADMAP.md#需要继续验证)。

## 报告问题

安全或隐私漏洞请按[安全报告指南](SECURITY.md)私下提交。

说明 macOS 版本、芯片型号、CropTack 版本、界面语言和复现步骤。涉及识别时请注明引擎，涉及屏幕坐标时请注明显示器缩放比例。提供预期与实际结果，尽量使用能复现问题的最小合成样图。请先阅读[隐私说明](PRIVACY.md)。

## 本地开发

在 Apple Silicon Mac 上从项目根目录执行以下命令。基础构建使用 Apple Vision，无需开发者证书和额外 OCR 模型。

```sh
make check-source test-localizations
make local
open ".build/local/CropTack Dev $(cat .local/adhoc-instance-id).app"
```

- 让每个改动聚焦一个问题，并补充能覆盖原问题的回归测试。
- 用户可见的字符串在英文和简体中文资源表中同步维护。使用生成的 L10n 访问器，不按语言分支。
- 界面改动请运行 `make test` 并检查两种语言。日常测试不显示窗口，首次运行需要下载 OCR 依赖。需要验证窗口和键盘焦点时，在方便切换焦点的图形会话中运行 `make test-full`，详见[开发指南](DEVELOPMENT.md)。
- 性能改动使用相同样图对照首轮、连续操作、CPU 时间和内存。报告样本大小、测量范围和无法覆盖的场景。
- 提交前检查暂存区，排除私有配置、证书、模型和真实截图。新增源码目录或文件类型时同步更新 [Tools/source.py](Tools/source.py) 的打包清单。

## 提交规范

克隆仓库后运行一次 `make install-hooks`，在本仓库启用 [commit-msg](.githooks/commit-msg)。已有自定义 hooks 路径或可执行 hook 时，安装会停止。此时保留原配置，在原有的 `commit-msg` 中调用 `.githooks/commit-msg "$1" || exit $?`。

采用 [Conventional Commits](https://www.conventionalcommits.org/zh-hans/v1.0.0/) 的无 scope 格式。标题使用小写类型、英文冒号、一个空格和中英文摘要，例如 `fix: 修复跨屏截图偏移`。请把模块名写入摘要。`fix(capture): …` 会被拒绝。正文和标题之间空一行。

| 类型 | 用途 |
| --- | --- |
| `feat` | 新增用户可用的功能 |
| `fix`、`perf` | 修复问题、改善性能 |
| `refactor`、`style` | 不改变行为的重构、代码格式调整 |
| `docs`、`test` | 文档、测试 |
| `build`、`ci`、`chore` | 构建与依赖、持续集成、其他维护 |
| `revert` | 回滚提交，发版前人工核对实际保留的变化 |

任何类型都可以用 `!` 或末尾的 `BREAKING CHANGE: 迁移说明` 标记不兼容变更。用户可见的变化可以补充两个单行字段。`Release-Note` 写给用户看，缺省时预览使用标题摘要。`Homepage` 取 `update` 或 `none`，分别表示需要或无需改动官网介绍和演示。每次发布仍会更新下载链接。

```text
feat: 录屏支持系统声音和麦克风

Release-Note: 录屏时可以分别开启系统声音和麦克风，并查看音量。
Homepage: update
```

PR 和推送到 `main` 的新增提交都用[同一套规则](Tools/commits.py)复查。合并、压缩提交和回滚时也要检查最终标题，例如 `chore: 合并工具栏重构`。运行 `make test-commits` 测试规则，`python3 Tools/commits.py range origin/main HEAD` 检查本地新增提交。

## Pull requests

说明改动动机、用户可见的变化、已运行的测试与已知限制。界面截图只使用合成内容。引入第三方组件时请注明版本、来源、用途和许可证，并更新[第三方声明](THIRD_PARTY_NOTICES.md)。

English reports and pull requests are welcome. Include reproducible steps, expected and actual behavior, and the tests you ran. Use synthetic screenshots and remove any private data. Keep English and Simplified Chinese UI resources in sync.
