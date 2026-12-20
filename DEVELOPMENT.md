# CropTack 开发指南

[设计导则](DESIGN.md) · [交互式组件手册](Design/guide.html) · [设计参数](Sources/DesignTokens.swift)

[使用说明](GUIDE.md) · [窗口与弹窗清单](WINDOWS.md) · [签名与发布](RELEASE.md) · [验证范围](ROADMAP.md) · [性能记录](PERFORMANCE.md)

## 构建

项目使用 Swift 和 AppKit，直接通过 Makefile 构建。有 Apple Development 证书时，日常开发用 `make run`。没有证书时运行 `make local`，再执行 `open ".build/local/CropTack Dev $(cat .local/adhoc-instance-id).app"`。两种方式都不需要创建 Xcode 工程。

在 Apple Silicon Mac 上安装包含 Swift 6.4 或更高版本、Clang、Python 3 及 macOS 27 或更高版本 SDK 的 Command Line Tools。`make build` 和 `make dmg` 构建主应用和 AI 校对助手，无需下载 PP-OCR 模型或 OCR 运行库。

`make ocr-packs OCR_BUILD=1` 单独生成签名组件。`make test` 覆盖全部引擎，`make test-ocr-packs` 在隔离目录验证组件安装与热更新。这些目标首次运行需要 uv 或预先在 .build/mlx-env 准备好带 numpy、onnx 的 Python 3.12 环境，并下载模型、ONNX Runtime 1.22.0 和 MLX Metal 0.32.5 的 macOS 15 arm64 运行库。版本和校验和见 Tools 目录。

| 目标 | 用途 |
| --- | --- |
| `make check-source` | 检查源码清单、版本、文档链接和常见敏感内容 |
| `make source` | 在 `.build/packages/` 生成源码包与 SHA-256，不下载模型，不需要签名身份 |
| `make local` | 临时签名的开发版，输出到 `.build/local/CropTack Dev <编号>.app` |
| `make build` | Apple Development 签名的本机版，默认输出到 `.build/CropTack Dev <编号>.app` |
| `make build APP_DIR=.build/stage` | 单独构建待验证副本，保留当前应用路径 |
| `make dmg` | 在 `.build/packages/` 生成本机安装镜像 |
| `make ocr-packs OCR_BUILD=1` | 生成 MLX、ONNX 两个独立组件以及下载清单 |

### 开发实例

**用固定的随机编号区分开发实例，用 Git 提交号追溯代码版本。** 正式版保留 `org.croptack.CropTack`。开发版使用 `org.croptack.CropTack.Dev.<六位编号>`，应用名为 `CropTack Dev <六位编号>.app`。不要用开发包覆盖「应用程序」中的正式版。

| 构建方式 | 签名 | 编号保存位置 |
| --- | --- | --- |
| `make build`、`make run`、`make dmg` | Apple Development | `.local/instance-id` |
| `make local`、`make https-preview` | 临时签名 | `.local/adhoc-instance-id` |
| `make distribution` | Developer ID Application | 仅使用 Info.plist 中的正式版标识 |

- **保留编号。** 每个 Git 工作树首次使用一种签名方式时生成一次编号。切换分支、提交和清理 `.build` 后继续复用。两个编号文件均由 Git 忽略，勿提交或复制到其他工作树。旧的 `.local/bundle-id` 不再生效。
- **分开授权。** 每个实例独立申请屏幕录制权限。按菜单栏提示中的实例名核对系统设置里的应用。临时签名的二进制改变后，macOS 可能要求再次授权。偏好、更新目录和 OCR 组件按实例隔离，在对应工作树运行 `make ocr-packs` 为开发签名版构建组件。
- **并行调试。** 需要同时比较两个提交时，分别在两个工作树构建。悬停菜单栏图标查看编号与快捷键。开发版依次尝试 ⌃⇧A / ⌃⇧S 和 ⌃⌥⇧A / ⌃⌥⇧S，避开正式版默认组合。两组都被占用时，仍可从菜单截图或在「全局快捷键」里另选组合。手动指定的组合优先。
- **核对版本。** 设置页显示构建时的版本与 Git 短提交号，例如 `0.4.3-dev+135bc9f-dirty`。`-dirty` 表示构建时工作树有未提交的改动，源码包没有 Git 信息时显示 `-dev+source`。显示版本写入 `CropTackDevelopmentVersion`，系统版本号和构建号保持原值。

修改构建或签名规则后，运行 `make test-dev-instance`，检查跨工作树隔离、编号复用、版本标记和正式版标识。需要排查签名或授权时，参见[发布指南](RELEASE.md#保持更新前后的签名身份一致)。

若当前运行的是工作区内的应用，优先在独立路径构建验证，避免直接覆盖。`.build/` 中包括生成文件、运行库、缓存、旧版备份和测试产物，当前运行的应用也可能位于其中。

## 代码入口

| 模块 | 入口和职责 |
| --- | --- |
| 应用与权限 | `Sources/main.swift` 连接菜单、快捷键和贴图生命周期。`ScreenAccess.swift` 检查屏幕录制权限 |
| 截图 | `Capture.swift` 管理快照、会话和结果分发。`SelectionView.swift` 处理鼠标、键盘、选区和标注。`SizeEditor.swift` 处理尺寸标签和固定尺寸面板。`CaptureGeometry.swift` 负责像素换算和裁剪 |
| 智能选区 | `RegionMap.swift` 建立灰度图和分隔线索引。`CircleDetector.swift` 检查圆形外缘，`CurveTrace.swift` 追踪封闭轮廓，`Elements.swift` 合并候选并排序 |
| 贴图 | `Pin.swift` 管理窗口、缩放和识别任务。`PinView.swift` 负责显示、拖动和选字。`PinShadow.swift` 负责投影 |
| 扫码 | `Barcodes.swift` 集中自动检测条件、图案筛查和 Vision 调用。`ScanLens.swift` 映射原图坐标、复用标记和处理选择。`ScanStrip.swift` 展示操作条 |
| OCR | `Reader.swift` 串行调度 Vision 和可选进程。`Paddle.swift` 负责预处理和解码。`TextLayout.swift`、`TextTable.swift` 负责选字和表格 |
| 独立组件 | `OCRWorker.swift` 与 `Native/OCRChannel.h` 定义进程通信。`OCRPack.swift` 校验并切换版本。`OCRDownload.swift`、`OCRInstaller.swift` 负责可选下载和安装 |
| 长截图 | `WindowSource.swift` 采集指定窗口。`Scrolling.swift` 管理会话和预览。`Stitch.swift` 检测重叠并拼接 |
| 编辑与导出 | `Canvas.swift`、`Markup.swift` 维护可撤销标注，选区与贴图共用 `CaptureTools.swift`。`PinEditing.swift` 在原贴图的滚动视图中显示草稿。`Transfer.swift` 处理复制、PNG、文件拖出和限时恢复 |

坐标换算需区分 AppKit 左下角原点、图像左上角原点和显示器全局坐标。重复截图只保存范围及轮廓。导出和识别读取已应用的图像，操作条、光标、阴影和扫码标记留在显示层。

## LLM 接口

[CropTackLLM](LLM/Package.swift) 在 macOS 27 提供三种服务商的统一接口。主应用最低支持 macOS 15.2。SwiftPM 按包指定最低系统版本，因此 [Core](LLM/Core/Package.swift) 单独构建支持 macOS 15.2 的 CropTackProof，处理 OpenAI 和 Bedrock。只有 CropTackClaude 链接 Foundation Models，要求 macOS 27。两个助手共用[管道协议和校对指令](LLM/Core/Sources/ProofCore/Worker.swift)，分别签名，放入 `Contents/Helpers`。应用仅在用户确认发送时启动所选服务对应的助手。运行 `make llm` 构建静态库，运行 `make test-llm` 单独验证。首次构建或测试此包时，SwiftPM 需要下载 [Package.resolved](LLM/Package.resolved) 锁定的依赖，AWS 仓库及构建缓存需要数 GB 磁盘空间。

| Provider | 实现 | 调用方提供的凭据 |
| --- | --- | --- |
| `.openAI` | [原生 URLSession](LLM/Core/Sources/StandardProviders/OpenAIResponses.swift) 直连 [Responses](https://developers.openai.com/api/docs/guides/text)，设置 `store: false` | OpenAI API Key |
| `.anthropic` | [ClaudeForFoundationModels](https://github.com/anthropics/ClaudeForFoundationModels) 和 Apple 的 `LanguageModelSession`。通过 SDK 的自定义请求头将 [Messages 版本](https://platform.claude.com/docs/en/api/versioning) 固定为 `2026-10-21`，直连 Anthropic | Anthropic API Key |
| `.bedrock(region:)` | [AWS SDK for Swift](https://github.com/awslabs/aws-sdk-swift) 的 `AWSBedrockRuntime` 调用 [Converse](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_runtime_Converse.html)。区域和模型或推理配置 ID 由调用方指定 | [Bedrock API Key](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys-use.html)，仅启用 Bearer 鉴权 |

[LLMProvider.swift](LLM/Sources/CropTackLLM/LLMProvider.swift) 提供单轮文本生成。构造 `LLMRequest` 时传入模型 ID 和提示词，可附加系统指令及一张 PNG 或 JPEG 图片。默认输出上限为 2048 tokens。调用 `try await provider.generate(request, apiKey: key)` 才会发送内容，返回一次性文本结果。取消抛出 `CancellationError`，其他错误映射为 `LLMError`。Claude 的桥接层内部接收流式响应，未公开原始停止原因。返回的输出用量达到上限时，按可能截断处理。

[校对面板](Sources/ProofAssistant.swift) 预览文本和可选裁剪图。[校对逻辑](Sources/Proofreading.swift) 通过管道传递单次请求，按选区快照验证返回的行列位置、原文和替换内容。拒绝错位、重复或越界的建议。不要将密钥写入命令行、代码、资源或日志。用 `.build/check review-ocr` 验证发送范围、取消、选择性应用和撤销。

`make test` 和 `make test-full` 均包含 [ProviderTests.swift](LLM/Tests/CropTackLLMTests/ProviderTests.swift)。测试检查 OpenAI 请求和响应、Claude 模型和提示词、AWS SDK 在模拟 HTTP 客户端上执行的 Converse 请求，以及输入校验和取消。测试无需真实密钥，不向模型发送请求。

## OCR 运行方式

PP-OCRv6 使用官方 [检测模型](https://huggingface.co/PaddlePaddle/PP-OCRv6_small_det_onnx) 和 [识别模型](https://huggingface.co/PaddlePaddle/PP-OCRv6_small_rec_onnx)。CPU 通过 ONNX Runtime 推理，线程池限制为两线程并关闭空转。MLX 使用同一套权重的混合精度版本和动态尺寸输入。检测输入最长边限制在 960 像素，识别单行最长 960 像素。默认按需加载，CPU 空闲约 30 秒后卸载，MLX 约 12 秒。切换引擎时卸载旧模型。运行失败会尝试回退到 Vision。所有引擎共用串行后台任务。退出截图会话后释放屏幕快照。

[手动测速](Sources/OCRSpeedTest.swift)在设置页生成 960 × 280 的中英双行图。每个已安装引擎先释放工作进程，再在同一 Reader 串行执行四次，结束即卸载。首次包含组件校验和加载，系统缓存可复用。忽略空白后逐次核对文字，直接调用识别接口，避免 Vision 回退掩盖其他引擎失败。至少两项通过才比较首次耗时与三倍后续中位数之和。结果随系统版本、应用构建号和组件构建号变化失效。

## 界面设计

下载源码后可直接打开 `Design/guide.html`，无需启动服务器。改动共享样式先查 `Sources/DesignTokens.swift`，运行 `make design` 同步手册。修改示例时编辑 HTML 的布局、样式和交互部分，保留由工具生成的 `tokens` 数据块。运行 `make check-design` 验证数值与原生组件一致。

截图和贴图共用以下标注代码。

- [AnnotationParameters.swift](Sources/AnnotationParameters.swift) 定义范围、步长和原图像素换算。编号直径、马赛克色块和模糊半径都由 `MarkSize` 换算，菜单、拖拽、绘制和导出共用同一规则。
- [Canvas.swift](Sources/Canvas.swift) 的 `sizeField` 决定是否显示线宽、笔刷大小或字号。贴图工具栏结合 `sizeField` 和 `Tool.markSize` 判断能否接收键盘焦点。`applyStyle(to:)` 将当前样式写入新标注、草稿或已有标注。
- [PixelControls.swift](Sources/PixelControls.swift) 处理输入、步进、校验和焦点恢复。[ParameterWheel.swift](Sources/ParameterWheel.swift) 识别滚动方向、目标和撤销分组。[CaptureTools.swift](Sources/CaptureTools.swift) 负责排列控件并分发操作。
- [FloatingButtons.swift](Sources/FloatingButtons.swift) 统一悬浮按钮的主题和指针反馈。设置 `CaptureButton.highlightedTool` 时会同步读屏状态。字体和线条菜单复用 `ToolbarMenuButton`。

## 新增界面文案

使用原生 Bundle 资源。每个 `Resources/<语言>.lproj/Localizable.strings` 都用带引号的 lowerCamelCase 键，每行一项。同步新增翻译后运行 `make check-localizations`，构建会生成 Swift 访问器，例如 `L10n.copyImage` 和 `L10n.selectText(engine.name)`。单个字符串参数用 `%@`，多个或重复参数用 `%1$@`、`%2$@`，译文可调整顺序。不要拼接句子。涉及数量变化时应使用系统复数规则并扩展校验器。

权限用途放在各语言的 `InfoPlist.strings`，英文回退同时写入 Info.plist。新增语言时复制 en.lproj、翻译两个表，并在 AppLanguage 中注册选项、补充语言测试。切换后仍显示的窗口需刷新现有控件的文案，避免缓存翻译结果。构建检查键、空值、格式参数和常见硬编码。用 `make test-localizations` 单独测试资源加载、英语回退及格式替换，不修改系统偏好。

生成器会检查源码中引用的键。缺少翻译会中止构建，未使用的文案会提示清理。不要手改 `.build/L10n.swift`。

## 回归测试

日常开发和 Agent 协作默认运行 `make test`。无参数的 `.build/check` 也使用静默模式。测试使用合成图片、独立剪贴板和未显示的 AppKit 窗口，直接向控件发送合成事件，不激活应用、不注册全局快捷键。权限测试通过注入的检测函数模拟预检、验证成功、拒绝和其他错误。静默模式仍需 macOS 图形会话。

无法静默验证的行为照常运行对应的窗口测试。完整回归用 `make test-full`，会显示合成窗口，检查快捷键冲突、焦点、贴图拖动和缩放后选字，并用 ScreenCaptureKit 采集测试进程自己的窗口，验证长图预览和输出。下表中的 `make test-ux`、`make test-barcodes`、`make experience` 和窗口交互类的 `.build/check` 子命令也会显示窗口。

| 命令 | 覆盖范围 |
| --- | --- |
| `make check-localizations` | 校验中英文资源和格式参数，生成 Swift 访问器 |
| `make test-localizations` | 语言选择、系统语言回退和格式化 |
| `make test-barcodes` | 扫码筛查、二维码和条码、缩放、取消、切换与复制 |
| `.build/check pin-drag` | 合成密集文字贴图，检查四边、行间、跨行选字、锁定、缩放和识别期间的拖动 |
| `.build/check pin-perf` | 使用 Apple Vision 识别 21 张相同中英文贴图，记录首次和连续建窗、识别、CPU 时间与进程峰值内存 |
| `make test-ux` | 扫码、截图工具栏、阴影、选区微调和表格 |
| `.build/check size-ui inspect -interfaceLanguage zh-Hans` | 用合成图检查尺寸输入、焦点、键盘操作及靠边布局，英语使用 en |
| `.build/check panels inspect -interfaceLanguage zh-Hans` | 仅使用合成图复查原地文字、快捷键冲突、长图面板和分段文件，英语使用 en |
| `.build/check panels font-perf` | 检查截图和贴图文字框的字体、字号、焦点和撤销，记录字体菜单构建延迟和 CPU 时间 |
| `.build/check marks` | 验证各标注的选择、缩放、线段端点、专属设置、重叠选择、方向键微调、副本撤销与重做、图层顺序和贴图再编辑。附加 `inspect` 只记录合成测试窗口 |
| `.build/check wheel-ui` | 用合成事件验证工具栏参数、连续撤销、方向及惯性，附加 `inspect light` 或 `inspect dark` 指定测试窗口外观并保存合成图，加 `inspect-retina` 保留 2× 图 |
| `.build/check nudge-perf` | 在同一选区内模拟按住方向键，记录首步与后续 20 步的延迟、CPU 时间和进程峰值内存 |
| `.build/check wheel-perf` | 画一支箭头并连续滚动线宽 21 次，记录首次、连续操作及 CPU 和峰值内存 |
| `.build/check mark-perf` | 在与文字相同的合成图上记录创建箭头和连续拖动的延迟、CPU 时间及峰值内存 |
| `.build/check text-perf` | 同一张 2× 合成图上验证文字输入和拖动，记录延迟、CPU 时间和峰值内存 |
| `.build/check toolbar-perf` | 合成截图中创建并提交工具栏 21 次 |
| `.build/check scroll-perf` | 同一组 21 帧合成聊天内容的拼接耗时，加 `preview` 测试展开预览 |
| `.build/check size-perf` | 同一张 2× 合成图上打开尺寸输入 21 次，依次输出显示提交耗时、进程 CPU 时间和峰值常驻内存 |
| `make test` | 静默回归，含中英文资源、三种 OCR 引擎、扫码识别、选区、标注、长图拼接和 PNG 导出 |
| `make test-full` | 完整回归，含可见窗口、键盘焦点、快捷键和实际窗口采集 |
| `.build/check recording` | 只采集测试进程自己的合成色块窗口。验证录屏开关、启停、删除选段、撤销重做、关闭预览后后台导出，并逐帧检查剪辑结果 |
| `make test-ocr-packs` | 在隔离目录构建两版签名组件，验证安装、热更新、错误恢复和模拟 HTTPS 响应 |
| `make experience` | 合成聊天、网页和 PDF 场景，以及多张贴图的资源占用 |
| `make bench` | 常规及密集样图的 OCR 对照。统计口径见[性能记录](PERFORMANCE.md) |

`Tests/main.swift` 是常规测试入口，`Tests/Localization.swift` 使用独立的语言测试包。其余 `Tests/*.swift` 自动加入测试程序。仅添加文件不会自动执行新测试函数，需从测试入口调用。新增测试尽量使用未显示的窗口。将必须显示窗口、激活应用或注册全局快捷键的步骤放在 `if !quietTests` 内。

运行窗口测试需要有图形会话的 Mac。构建后可运行 `.build/check barcodes inspect -interfaceLanguage zh-Hans` 检查合成窗口，英文使用 `en`。对照整包更新时运行 `.build/check update-test 旧版路径/CropTack.app 新版路径/CropTack.app`，需具备相同签名身份且构建号递增。

性能对照使用相同样图和引擎，分别记录首次与连续操作、CPU 时间和内存。区分测试进程、辅助进程和窗口服务。快速贴图测试不会等到所有后台任务完成，自动扫码需要另测。
