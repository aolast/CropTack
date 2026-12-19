# CropTack 第三方声明

项目自己的源代码使用 [Apache License 2.0](LICENSE)。第三方代码与模型沿用各自的授权。基础 DMG 使用 macOS 自带的 Vision 和 ScreenCaptureKit，默认不内置以下可选下载。

| 组件 | 来源和版本 | 随附许可与修改 |
| --- | --- | --- |
| PP-OCRv6 small | PaddlePaddle [检测](https://huggingface.co/PaddlePaddle/PP-OCRv6_small_det_onnx) 和 [识别](https://huggingface.co/PaddlePaddle/PP-OCRv6_small_rec_onnx) | [Apache-2.0](Tools/PaddleOCR-LICENSE.txt)。从识别配置中提取字典并追加空格。MLX 版本将 ONNX 权重转换为打包的 Float16 数据。组件中的 PaddleOCR-LICENSE.txt 附修改说明 |
| ONNX Runtime | [Microsoft 1.22.0](https://github.com/microsoft/onnxruntime/releases/tag/v1.22.0) | MIT。ONNX 组件附上游 LICENSE 和 ThirdPartyNotices.txt |
| MLX Metal | [Apple MLX 0.32.5](https://pypi.org/project/mlx-metal/0.32.5/) | MIT。MLX 组件附上游 LICENSE |
| Sparkle | [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) | GitHub 发行版和 HTTPS 更新构建附 Sparkle-LICENSE，包含框架及其依赖的许可和声明 |

模型修订号和 SHA-256 见 [models.sh](Tools/models.sh) 与 [models.sha256](Tools/models.sha256)。MLX 与 Sparkle 的下载地址和校验值分别见 [mlx.sh](Tools/mlx.sh) 与 [sparkle.sh](Tools/sparkle.sh)。构建工具和基准测试使用的 Python 环境不随主程序分发。

## AI 校对依赖

独立的 [CropTackLLM](LLM/Package.swift) Swift 包使用 Anthropic 的 [ClaudeForFoundationModels](https://github.com/anthropics/ClaudeForFoundationModels)、Amazon 的 [AWS SDK for Swift](https://github.com/awslabs/aws-sdk-swift) 和对应的 [Smithy Swift](https://github.com/smithy-lang/smithy-swift) 运行库，均采用 Apache-2.0 许可。直接依赖及传递依赖的版本和来源见 [Package.resolved](LLM/Package.resolved)。应用内的 CropTackProof 助手使用 AWS 和 Smithy，CropTackClaude 助手使用 ClaudeForFoundationModels。构建时将依赖的许可和声明汇总到应用内的 `Contents/Resources/LLM-NOTICES.txt`。
