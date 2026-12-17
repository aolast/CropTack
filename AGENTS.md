# CropTack 项目约定

- 本文件随仓库和源码包公开发布，只记录项目通用约定。不要写入个人信息、本机绝对路径、私有配置、凭据或签名材料。提交前检查暂存内容并运行 `python3 Tools/source.py --check`。

- 优先保障用户能感知到的流畅度和实用性。涉及截图、贴图或 OCR 性能的改动，用相同样本对照延迟、CPU 和内存，区分首次与连续操作。优先减少重复计算、无效重绘和空闲占用。不要为了用户感知不到的微小性能收益删减实用功能。
- 所有新增界面文案通过 macOS 原生本地化资源提供，覆盖菜单、按钮、提示、错误、辅助功能描述及系统权限用途。系统错误可使用系统提供的本地化描述。不要根据语言写条件分支或拼接句子。
- 在 Resources 下每个 .lproj 的 Localizable.strings 同步添加同名键，Swift 用构建生成的 L10n 访问。系统权限用途写入 InfoPlist.strings 并同步 Info.plist 的英文回退。不要手改 .build/L10n.swift。
- 界面改动运行 make check-localizations 和 make test，检查中英文显示和格式参数。界面语言与 OCR 的识别语言分别配置。
- 测试优先静默运行，日常使用 `make test`。涉及真实窗口、焦点、全局快捷键或窗口采集等无法静默验证的行为时，照常运行对应的窗口测试，完整回归用 `make test-full`。
- 每次发版都必须同步更新并发布 [CropTack 项目主页](https://aolast.github.io/CropTack/)（`codex/pages` 分支）。将 `template.html` 中的默认下载链接更新为本次发布的 DMG，同步更新中英文说明和受影响的交互演示，运行 `python3 build.py` 重新生成两种语言的页面。部署完成后，验证中英文主页均可直接下载本次发布的 DMG，且下载时页面不跳转。
