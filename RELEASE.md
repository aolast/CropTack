# CropTack 发布与更新

## 版本与应用身份

首个发行版本为 **0.1.0**，构建号为 **38**，标签为 `v0.1.0`。版本和构建号均从 [Info.plist](Info.plist) 读取。后续更新同步修改版本记录，构建号持续递增。本机更新按构建号判断新旧。

公开版固定使用 `org.croptack.CropTack` 和 `Application Support/CropTack`。`DISTRIBUTION=1` 从 Info.plist 读取公开标识，不读取本机实例编号和 Git 修订信息。

开发版使用 `org.croptack.CropTack.Dev.<六位编号>`，主应用和 OCR 包使用同一实例标识。每个工作树分别保存 Apple Development 与临时签名的编号，详见[开发实例](DEVELOPMENT.md#开发实例)。旧的 `.local/bundle-id` 不再生效。首次使用新身份需要独立授权，偏好和已安装组件不从旧版本迁移。不要用开发版替换正式版。

先运行 `make source`，再解压到空目录执行 `make local test-localizations`，确认无私有配置也能构建。发布源码前检查文件列表和敏感内容，确认许可证及第三方声明齐全。源码包只包含允许的文件，Git 提交前还需要单独审查暂存区。公开源码和发布带签名的 DMG 可独立进行。

## 本机安装

`make dmg` 使用本机 Apple Development 身份，输出 `.build/packages/CropTack-<版本>-Local.dmg`。这是本机测试包。打开镜像后可把带编号的 CropTack Dev 拖到「应用程序」。切换位置前先关闭旧进程，避免运行两个实例争用快捷键。开发应用路径为 `.build/CropTack Dev <编号>.app`。

默认开发构建不包含 Sparkle，不主动请求网络更新。设置 → 通用 → 打开本机更新目录，将同一实例、同名、同一签名身份且构建号更高的完整 `CropTack Dev <编号>.app` 放在 `~/Library/Application Support/org.croptack.CropTack.Dev.<编号>/Updates/`，无需放 DMG。启动 8 秒后和之后每 24 小时检查一次，支持手动检查与关闭自动检查。只有在没有截图、贴图、延时任务或弹窗，且用户确认后才安装。应用复制到当前安装目录旁边的私有临时目录，复核代码签名要求、嵌套代码、包标识和版本，再交换目录并重启。若打开失败则尝试交换回旧版。原安装目录必须可写。

### 保持更新前后的签名身份一致

切换到开发者签名前，先按照 [Apple 证书请求步骤](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request/) 在本机创建 CSR，然后去 [开发者网站](https://developer.apple.com/account/resources/certificates/add) 申请 Apple Development 证书，安装到生成 CSR 的登录钥匙串。私钥留在本机。若已有其他机器创建的有效身份，可用 Xcode 在自己的设备间迁移签名身份。

- `security find-identity -v -p codesigning` 检查本机可用身份。默认 `make build` 使用唯一的 Apple Development 身份。多张证书时可用 `make build SIGN_IDENTITY=<证书指纹>`。保持同一团队和应用标识。更新前退出旧进程，`make run` 打开应用。
- `make local` 仅用于临时测试，输出在 .build/local，不覆盖正式版本。它采用临时签名，修改二进制后身份会改变。不要交替启动两个版本。
- 如果正式版升级后系统开关已开启但仍拒绝，请先退出 CropTack，移除系统设置里 CropTack 的旧屏幕录制条目，或运行 `tccutil reset ScreenCapture org.croptack.CropTack`。该命令只重置 CropTack 的屏幕录制记录，不会授予新权限。打开签名后的应用并按系统提示授权。无需每次更新都重置。参考 [Apple 的签名要求说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/) 和 [权限重置说明](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos)。

## 按需安装与更新 OCR

新装的 CropTack 直接使用系统 Vision。兼容组件可以在应用运行期间独立更新。主程序里的截图、贴图、选字布局和交互代码，或组件通信协议的变化，仍需整包更新并重启。请勿直接替换应用包内的资源，参见 [Apple 代码签名指南](https://developer.apple.com/library/archive/technotes/tn2206/_index.html)。

GitHub 发行版使用下述在线组件源。开发或离线安装时可使用本机目录。

1. 使用与主应用相同的签名证书运行 `make ocr-packs OCR_BUILD=1`。后续版本递增组件构建号。每个组件携带自己的模型、字典、辅助程序、依赖库和许可文件。默认构建的主应用不链接这些库。
2. 从 `.build/packages/` 将 `CropTack-MLX.snapocr` 或 `CropTack-ONNX.snapocr` 放入 `~/Library/Application Support/org.croptack.CropTack.Dev.<编号>/Updates/`。前者提供 MLX，后者提供 CPU。本机安装只需对应的一个压缩包，无需 JSON。
3. 在「文字识别引擎」中选择待安装的引擎。已安装且正在使用的引擎可以点「更新当前 OCR 组件…」。程序将组件解压到私有临时目录，校验签名与协议并用合成图试运行，等当前识别完成后切换。安装位置为 `~/Library/Application Support/org.croptack.CropTack.Dev.<编号>/OCR/v1/`。安装后可自行移走更新目录的压缩包。
4. 有效组件拒绝同版和降级。损坏的组件可用同一版本修复。更换签名证书后，需要用新证书重新签发配套组件。临时签名构建仅用于 Vision 测试。用 `make test-ocr-packs` 验证隔离安装、免重启升级、损坏包拒绝、修复和模拟下载。

### HTTPS 组件源

`DISTRIBUTION=1` 默认把当前版本的 GitHub Release 地址写入主程序，例如 `https://github.com/aolast/CropTack/releases/download/v1.2.3/`。每个版本都上传 MLX 和 ONNX 各自的 `.json` 和 `.snapocr`，组件构建号跟随 `CFBundleVersion`。用户确认后，应用优先使用本机包，缺包或没有新版时再获取清单，校验下载大小、SHA-256、协议及签名。切换前会试运行组件。v0.1.0 没有设置在线地址，须先更新应用才能使用自动下载。

只允许从本仓库的版本下载地址通过一次 302 跳转到 `release-assets.githubusercontent.com` 上对应仓库 ID 的附件。其他 HTTPS 源必须直接返回文件。可用 `OCR_BASE_URL=https://example.invalid/ocr/` 指定自建源，或传空值关闭网络安装。普通开发构建默认离线。OCR 下载与整包更新渠道独立。

## GitHub Releases 分发

仅提供 Apple Silicon 版，最低 macOS 15.2。打包脚本检查主程序只含 arm64。构建时检查主程序和 CropTackProof 的最低版本与 Info.plist 一致，只有 CropTackClaude 需要 macOS 27。默认主程序使用系统 Vision，可选组件单独验证。现阶段不准备 Mac App Store 版本。

参考 [Apple 公证流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。与本机签名分别构建。保持 Bundle ID 稳定，每次发布增加 Info.plist 中的 CFBundleVersion。

1. 在登录钥匙串中配置包含私钥的 Developer ID Application 身份。用 `security find-identity -v -p codesigning` 检查。有多张同类证书时传入 `SIGN_IDENTITY=<SHA1>`。
2. 使用 `xcrun notarytool store-credentials CropTack-notary`，按本机交互提示配置凭据。已有凭据可将其名称单独写入 `.local/notary-profile`。显式设置的 `NOTARY_PROFILE` 优先于本地文件，未指定时使用 `CropTack-notary`。运行 `bash Tools/notarize.sh --check-profile` 可向 Apple 验证凭据，不上传应用。密码、私钥或令牌只保存在钥匙串或专用密钥存储中。
3. 在可显示测试窗口的图形会话中运行 `make test-full` 和 `make experience`。用 `make distribution` 生成带时间戳和强化运行时的 Developer ID 构建，不提交公证。
4. 明确准备提交 Apple 后，运行 `make notarize`。它会重新构建公开版本，用相同的 Developer ID 签名两个组件并在隔离目录测试安装。脚本将同一批签名文件打成 ZIP 提交 Apple，确认通过后记录组件校验值，随后提交应用归档，等待结果、装订并验证凭证，再创建签名 DMG，提交并装订镜像。任一阶段失败都要保留日志并排查。公证后的产物位于 `.build/packages/CropTack-<版本>-DeveloperID.dmg`。装订后脚本还会签名最终的 arm64 分发镜像并生成 appcast.xml，详见下节。脚本不对外公开发布文件。
5. 首次切换至 Developer ID 可能改变代码签名要求。本机更新器会拒绝不匹配的身份。更换身份应通过手动安装公开版完成，随后核对系统权限、快捷键和登录项。

公证并装订成功后，脚本在同一目录生成 `CropTack-<版本>-arm64.dmg` 和对应的 `.dmg.sha256`。在干净的 Mac 上验证下载、首次启动、授权与升级后，再将这两个文件和 `.build/distribution/ocr/` 下的两个组件、两份清单一并发布。组件归档的固定格式不含装订票据，首次运行时需实测系统在线获取公证票据。用 `shasum -a 256 -c CropTack-<版本>-arm64.dmg.sha256` 校验。Local 包、未装订的中间产物和未经独立验证的 OCR 组件不进入发布附件。

### 发版预览

在主分支手动运行[提交检查和发版预览](.github/workflows/commits.yml)，可随时对照 GitHub 最新正式版检查进度。结果显示在 Actions 运行摘要中，包含是否到期、建议版本、构建号、更新说明草稿与官网提示。此工作流只有读取权限，不创建提交、标签或 Release。

本地用 `make release-plan` 对比第一父链上最近的版本标签和当前 HEAD。若有尚未发布的标签，用 `make release-plan BASE=v0.5.0` 指定上次正式版。本地只读已提交的历史，不推测线上发布时间。

按[提交规范](CONTRIBUTING.md#提交规范)解析整个区间，按最高级别升级一次，构建号从上次正式版加一。

| 变化 | 版本建议 |
| --- | --- |
| 不兼容变更 | 0.x 升次版本，1.x 起升主版本。人工核对迁移，首次 1.0.0 由维护者决定 |
| `feat` | 升次版本，补丁号归零 |
| `fix`、`perf` | 升补丁号 |
| 仅文档、测试、重构等维护 | 跳过 |
| 未识别的提交或 `revert` | 暂停推算，人工核对 |

当前由维护者确认版本和更新说明，核对授权、隐私、兼容性与官网演示，完成下文的实机回归后再发布。紧急修复可直接走原有发布流程。首次过渡时仅将已有的录屏提交 `6fd9b62` 归为 `feat`，无需改写历史。

### 在 Actions 审批发版

[Review CropTack release](.github/workflows/candidate.yml) 每 6 小时检查一次。也可在 `main` 上手动运行，仍需距上次正式版公开满 72 小时。有可发布的提交时，工作流只在临时检出中更新 `Info.plist` 和 `CHANGELOG.md`，检查源码，并在运行摘要中展示候选版本、构建号、更新说明和基准提交。

1. 核对摘要、实机回归和官网准备情况。需要更新中英文说明或演示时，在批准前准备下文的 `codex/pages-<版本>`。
2. 仓库所有者在 [Actions](https://github.com/aolast/CropTack/actions/workflows/candidate.yml) 选择 **Review deployments**，勾选 `release-tag`，点击 **Approve and deploy**。拒绝或取消不会写入主分支或标签。
3. 工作流复核审批人、最新正式版、主分支和候选文件。若主分支已更新，旧审批失效，等待下一轮或重新运行检查。核验通过后，工作流用一次原子推送同时更新 `main` 和创建轻量标签，继而触发 [Release CropTack](.github/workflows/release.yml)。请在发布结束前暂停更新 `main`。已有标签或发布中断时检查原运行，避免重复打标签。

一次性设置使用独立的 `release-tag` 环境，仅允许 `main` 分支，指定仓库所有者为必需审批人，允许所有者审批自己发起的运行。把专用写入部署密钥的公钥加入仓库，私钥仅存入该环境的 `RELEASE_DEPLOY_KEY`。只在创建版本标签的规则中放行部署密钥，保留禁止修改和删除标签的规则。[GitHub 规则](https://docs.github.com/en/rest/repos/rules)按类别放行部署密钥，新增任何写入部署密钥前都需重新评估。密钥有本仓库的写入权限，只有审批通过后的推送步骤使用它。无需开通 Actions 创建或审批 PR 的权限。

### 自动发布

[Release CropTack](.github/workflows/release.yml) 使用 Apple Silicon 的 `xcode-27` 运行器。正式发布仅由新建的 `v主版本.次版本.补丁版本` 标签触发。手动运行选择 `main`，默认只检查源码、官网、测试和临时签名构建。勾选 `sign` 后还会向 Apple 提交公证并验证 Sparkle 签名。手动运行永远不会创建 Release、公开安装包或更新官网。

#### 首次设置

1. 在 GitHub 创建 `release` 环境，仅允许 `main` 和版本标签 `v*.*.*`。限制能创建版本标签、修改工作流和写入主分支的人员，禁止移动或删除已发布的标签。工作流只接受官方仓库的数字 ID。
2. 在环境的 Secrets 中存入以下六项。请通过 GitHub 的环境设置或 `gh secret set --env release` 输入，不要在源码、工作流文本、构建缓存或日志中保存私钥。能修改获得此环境权限的工作流的人可以使用这些密钥。

| 名称 | 值 |
| --- | --- |
| `APPLE_CERTIFICATE_BASE64` | Developer ID Application 身份导出的带私钥、密码保护的 PKCS#12 文件，经 Base64 编码 |
| `APPLE_CERTIFICATE_PASSWORD` | 导出 PKCS#12 时设置的密码 |
| `APPLE_TEAM_ID` | 签名团队的十位 ID |
| `APPLE_ID` | 具有公证权限的 Apple 账户邮箱 |
| `APPLE_APP_SPECIFIC_PASSWORD` | 为公证单独生成的 App 专用密码 |
| `SPARKLE_PRIVATE_KEY` | 原有 Sparkle 帐户导出的密钥文本，保留导出格式，避免再次编码 |

签名作业仅有仓库读取权限。临时钥匙串只用于签名及公证，在作业中清理。Sparkle 密钥由独立步骤通过标准输入传给签名工具。应用和独立组件均须通过校验，最终签名还要与代码中固定的公钥匹配。

GitHub 只向有推送权限的调用方[列出发布草稿](https://docs.github.com/en/rest/releases/releases#list-releases)。推送标签后，独立的 `draft` 作业用具有 `contents: write` 权限的短期令牌查询并校验已有草稿。该作业不接触签名密钥，也不执行官网脚本。手动演练跳过草稿查询。发布和官网作业使用各自的短期 GitHub 令牌。

#### 手动发版与共用检查

使用 Actions 审批时，工作流完成版本文件更新和标签推送。以下步骤也可用于紧急手动发布。

1. 更新 `Info.plist` 的版本和构建号，在 `CHANGELOG.md` 顶部写入对应版本。先按上文在有图形会话的 Mac 执行实窗与性能回归。云端执行 `make test` 和正式 OCR 组件隔离安装测试。若 GitHub 托管机直接调用系统 Vision 时遇到已知的文字识别服务错误，测试会明确警告并改用 PP-OCR 验证图像和长图，跳过仅依赖 Vision 文字识别的断言。仍须在实体 Mac 上验证 Vision。其他错误照常中断发布。
2. 如有功能变化，从最新 `codex/pages` 创建 `codex/pages-<版本>`，同步中英文文案及交互演示，运行 `python3 build.py`，提交并推送该预备分支。预备分支须能从当前官网快进。没有预备分支时，工作流从现有官网更新默认 DMG 链接，重新生成两种语言的页面并做浏览器回归。
3. 将发行提交推到 `main`，先手动运行签名演练。确认通过后在该提交创建与版本一致的轻量标签并推送。签名时和上传前均会检查主分支提交及版本递增。不要在此期间移动主分支。
4. 发布作业先建立草稿，再上传 DMG、SHA-256、appcast.xml 和两套 OCR 清单与组件。重新下载七个附件核对版本、大小、哈希及更新签名后才公开。随后更新 `codex/pages`、请求 Pages 构建，核对最新更新清单并实测两种语言的下载、哈希和页面地址。
5. 失败时检查 Actions 日志。上传中断可在原运行中重试失败作业，保留已上传的相同附件。官网失败可单独重跑该作业。不同的附件、竞争提交和已发布的版本不会被覆盖。若要修改已打标签的源码，递增版本并创建新标签。

#### 本机签名备用路径

也可以在干净的发行提交上按上文执行 `make notarize`，推送到 `main`，再运行 [暂存脚本](Tools/stage-release.sh)。脚本会检查官方仓库、远端提交、签名、公证和附件并创建草稿。核对草稿后按脚本提示推送标签。工作流识别并验证同一提交的完整草稿后复用该草稿。维护独立发行版时，还要同步更新官方仓库 ID、下载源和公钥。

## HTTPS 更新渠道

从 0.3.1 起，正式包内置 [Sparkle](https://sparkle-project.org/documentation/)，默认检查 [GitHub 最新正式版清单](https://github.com/aolast/CropTack/releases/latest/download/appcast.xml)。0.3.0 及更早版本须先手动升级一次。后台检查只提示版本，用户确认后才下载更新。关闭自动检查仍可手动查询。

- [Tools/sparkle.sh](Tools/sparkle.sh) 固定框架版本与校验值。发布机需有 Node.js 18+ 以验证 Ed25519 签名，登录钥匙串中需保留以公开 Bundle ID 为账户名的 Sparkle 私钥。使用 `generate_keys --account org.croptack.CropTack -p` 核对公钥与 [Tools/appcast.py](Tools/appcast.py) 一致。妥善备份私钥，勿提交或上传。换机时迁移原密钥。更换密钥前请遵循 Sparkle 的密钥轮换流程。
- `make notarize` 最后使用 `sign_update` 签署装订后的镜像和只含该版本的清单。用 `python3 Tools/appcast.py check` 复查。不得在签名后修改文件。每个正式版都须上传同名的 `appcast.xml`，其中的 DMG 链接固定指向该标签。发布后核对 latest 跳转、签名和版本比较结果。
- 测试其他渠道时可用 `make https-preview FEED_URL=... ED_PUBLIC_KEY=...` 临时构建。不要覆盖已安装的正式应用。
