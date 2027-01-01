import Foundation

@main
struct LocalizationTests {
    static func main() {
        AppLanguage.current = .system
        defer { AppLanguage.current = .system }
        let language = CommandLine.arguments.last!
        let chinese = language == "zh-Hans"
        let bundle = Bundle.main
        precondition(bundle.preferredLocalizations.first == language, "Wrong bundle language")
        precondition(L10n.capturePin == (chinese ? "截图并贴图" : "Capture and Pin"))
        precondition(L10n.captureTimeout == (chinese ? "截图超时，请重新截图。" : "Screen capture timed out. Try again."))
        precondition(L10n.shortcutLabel("Action", "Key") == "Action    Key")
        precondition(L10n.defaultShortcutPair("⌥A", "⌃⌥S") ==
                     (chinese ? "默认（贴图 ⌥A，复制 ⌃⌥S）" : "Default (Pin ⌥A, Copy ⌃⌥S)"))
        precondition(L10n.quit.contains("CropTack") && L10n.optionsTitle.contains("CropTack"))
        let instance = "CropTack Dev 123456"
        let tooltip = L10n.keyTooltip(instance, "Ctrl+A", "Ctrl+S")
        precondition(tooltip.contains(instance) && L10n.shortcutTipMissing(instance).contains(instance))
        precondition(L10n.folderDetail(instance + ".app").contains(instance + ".app"))
        precondition(tooltip.contains("Ctrl+A") && tooltip.contains("Ctrl+S"))
        let code = L10n.codeChoice("1", "3", L10n.qrCode, "100%")
        precondition(["1", "3", L10n.qrCode, "100%"].allSatisfy { code.contains($0) })
        precondition(L10n.recoverDetail.components(separatedBy: "\n").count == 2)
        precondition(L10n.recoverApp == (chinese ? "当前应用" : "Current app"))
        let selection = L10n.selectText("Vision", "⌃")
        precondition(["Vision", "⌃", "⌘C"].allSatisfy { selection.contains($0) })
        precondition(!L10n.selectText("Vision", "⌘").contains("⌃"))
        precondition(L10n.aiClaudeRequires27 == (chinese ? "Claude（需要 macOS 27）" : "Claude (requires macOS 27)"))
        precondition(L10n.linkAddress == (chinese ? "网址" : "Web address"))
        precondition(L10n.invalidLink == (chinese ? "请输入有效的 HTTP 或 HTTPS 网址。" : "Enter a valid HTTP or HTTPS web address."))
        precondition(L10n.vision == "Apple Vision" && L10n.paddle == "PP-OCRv6 small · CPU")
        precondition(L10n.mlx == (chinese ? "PP-OCRv6 small · MLX（GPU）" : "PP-OCRv6 small · MLX (GPU)"))
        precondition(L10n.ocrTimes("110", "23").contains("110 ms") && L10n.ocrTimes("110", "23").contains("23 ms"))
        precondition(L10n.ocrWinner(L10n.mlx).contains(L10n.mlx))
        precondition(L10n.ocrRecommended == (chinese ? "本机测速推荐" : "Recommended on This Mac"))
        let progress = L10n.ocrDownloading("42%", "58 MB")
        precondition(progress.contains("42%") && progress.contains("58 MB"))
        precondition(L10n.ocrRemoteDetail("github.com").contains("github.com"))
        precondition(L10n.ocrDownloadInstall == (chinese ? "下载并安装" : "Download and Install"))
        precondition(L10n.updateWeb.contains("GitHub"))
        precondition(L10n.availableUpdate("0.3.1").contains("0.3.1"))
        let purpose = bundle.object(forInfoDictionaryKey: "NSScreenCaptureUsageDescription") as? String
        precondition(purpose?.contains(chinese ? "读取屏幕" : "captures the area") == true)
        precondition(purpose?.contains(chinese ? "系统声音" : "system audio") == true)
        precondition(L10n.movieExperiment.contains(chinese ? "实验性" : "Experimental"))
        precondition(L10n.movieSaveLocation(L10n.movieDownloads) ==
                     (chinese ? "保存位置 · 下载" : "Save Location · Downloads"))
        precondition(L10n.movieSaveLocation("100% Clips").contains("100% Clips"))
        precondition(L10n.movieNameExample("100% Demo.mp4").contains("100% Demo.mp4"))
        precondition(L10n.movieEditedName("Test") == (chinese ? "Test 剪辑.mp4" : "Test Edited.mp4"))
        precondition(L10n.movieCopyName("Test") == (chinese ? "Test 副本.mp4" : "Test Copy.mp4"))
        precondition(L10n.movieRange("a", "b").contains("a") && L10n.movieSound == (chinese ? "录制系统声音" : "Record System Audio"))
        precondition(L10n.movieCover == (chinese ? "临时黑屏" : "Black Out Video"))
        precondition(L10n.watchWindow("App 100%") == (chinese ? "实时观看「App 100%」" : "Watch Live from App 100%"))
        precondition(L10n.freezeLive == (chinese ? "定格当前画面" : "Freeze Current Frame"))
        let original = L10n.capturePin
        for option in [AppLanguage.chinese, .english, .chinese] {
            AppLanguage.current = option
            precondition(AppLanguage.current == option)
            let zh = option == .chinese
            precondition(L10n.capturePin == (zh ? "截图并贴图" : "Capture and Pin"))
            precondition(L10n.textUnderline == (zh ? "下划线 · ⌘U" : "Underline · ⌘U"))
            precondition(L10n.textBold == (zh ? "粗体 · ⌘B" : "Bold · ⌘B"))
            precondition(L10n.textItalic == (zh ? "斜体 · ⌘I" : "Italic · ⌘I"))
            precondition(L10n.penHelp.contains(zh ? "直线" : "straight"))
            precondition(L10n.pointerHint.contains("⌥") && L10n.selectHelp.contains("V"))
            precondition(L10n.polyline == (zh ? "多段线" : "Polyline"))
            precondition(L10n.curve == (zh ? "曲线" : "Curve"))
            precondition(L10n.lineAndArrow == (zh ? "线段与箭头" : "Line and Arrow"))
            precondition(L10n.shapeTool == (zh ? "形状" : "Shape"))
            precondition(L10n.polygonTool == (zh ? "多边形" : "Polygon"))
            precondition(L10n.freeformTool == (zh ? "自由曲线" : "Freeform Curve"))
            precondition(L10n.effectTool == (zh ? "马赛克与模糊" : "Pixelate and Blur"))
            precondition(L10n.pen == (zh ? "画笔" : "Pen"))
            precondition(L10n.squareBrush == (zh ? "方头" : "Square"))
            precondition(L10n.roundBrush == (zh ? "圆头" : "Round"))
            precondition(L10n.markOpacity("45") == (zh ? "不透明度 · 45%" : "Opacity · 45%"))
            precondition(L10n.shapeOutline == (zh ? "边框" : "Outline"))
            precondition(L10n.shapeFill == (zh ? "填充" : "Fill"))
            precondition(L10n.sampleColor == (zh ? "从屏幕取色用于标注" : "Sample screen color for annotation"))
            precondition(L10n.pixels("5") == (zh ? "5 像素" : "5 px"))
            precondition(L10n.appearancePage == (zh ? "外观" : "Appearance"))
            precondition(L10n.themeColor == (zh ? "主题色" : "Accent color"))
            precondition(L10n.followTheme == (zh ? "跟随主题色" : "Match Accent"))
            precondition(AppLanguage.system.title == (zh ? "跟随系统" : "Follow System"))
            precondition(AppLanguage.chinese.title == "简体中文" && AppLanguage.english.title == "English")
        }
        AppLanguage.current = .system
        precondition(L10n.capturePin == original)
        print("Language", language, "PASS", L10n.capturePin)
    }
}
