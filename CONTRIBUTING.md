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

## Pull requests

说明改动动机、用户可见的变化、已运行的测试与已知限制。界面截图只使用合成内容。引入第三方组件时请注明版本、来源、用途和许可证，并更新[第三方声明](THIRD_PARTY_NOTICES.md)。

English reports and pull requests are welcome. Include reproducible steps, expected and actual behavior, and the tests you ran. Use synthetic screenshots and remove any private data. Keep English and Simplified Chinese UI resources in sync.
