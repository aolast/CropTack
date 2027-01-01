SPARKLE = .build/sparkle-2.11.0
# Release builds never consult per-worktree files or Git metadata.
override PUBLIC_ID := $(shell plutil -extract CFBundleIdentifier raw Info.plist)
override APP_NAME := CropTack
ifeq ($(DISTRIBUTION),1)
override APP_BUNDLE_ID := $(PUBLIC_ID)
VERSION := $(shell plutil -extract CFBundleShortVersionString raw Info.plist)
OCR_BASE_URL ?= https://github.com/aolast/CropTack/releases/download/v$(VERSION)/
FEED_URL ?= https://github.com/aolast/CropTack/releases/latest/download/appcast.xml
ifndef ED_PUBLIC_KEY
ED_PUBLIC_KEY := $(shell python3 Tools/appcast.py public-key)
endif
export OCR_BASE_URL FEED_URL ED_PUBLIC_KEY
else ifneq ($(filter build run dmg ocr-packs test-ocr-packs,$(or $(MAKECMDGOALS),build)),)
override DEV_INFO := $(shell python3 Tools/dev-instance.py $(if $(filter -,$(SIGN_IDENTITY)),--adhoc))
ifneq ($(words $(DEV_INFO)),2)
$(error Cannot determine development identity)
endif
override APP_NAME := CropTack Dev $(firstword $(DEV_INFO))
override APP_BUNDLE_ID := $(PUBLIC_ID).Dev.$(firstword $(DEV_INFO))
endif
export APP_BUNDLE_ID
APP_DIR ?= .build
APP = $(APP_DIR)/$(APP_NAME).app
# Escape spaces in make targets only. Shell recipes quote the path.
empty :=
space := $(empty) $(empty)
APP_TARGET = $(subst $(space),\$(space),$(APP))
CONTENTS = "$(APP).partial/Contents"
BIN = $(APP_TARGET)/Contents/MacOS/CropTack
OCR = .build/ocr
ORT = $(OCR)/onnxruntime-osx-arm64-1.22.0
MACOS_MIN := $(shell plutil -extract LSMinimumSystemVersion raw Info.plist)
SWIFT = xcrun swiftc -swift-version 6 -target arm64-apple-macosx$(MACOS_MIN) -module-cache-path .build/cache -O -whole-module-optimization
CHANNEL = -import-objc-header Native/OCRChannel.h -lz
RUNTIME = -D OCR_DIRECT -import-objc-header Native/Runtime.h -lz .build/Runtime.o -L$(ORT)/lib -lonnxruntime -lc++
MLX = .build/mlx/mlx
MLX_NATIVE = $(MLX)/lib/SnapinOCR
ORT_NATIVE = $(OCR)/SnapinORT
MLX_ASSETS = $(MLX_NATIVE) $(OCR)/pp-mlx.bin
WORKERS = $(MLX_ASSETS) $(ORT_NATIVE)
# Localization.swift has its own @main and runs inside a language test bundle.
TEST_SOURCES = $(filter-out Tests/Localization.swift,$(wildcard Tests/*.swift))
APP_SOURCES = $(wildcard Sources/*.swift)
TABLES = $(wildcard Resources/*.lproj/*.strings)
SOURCES = $(APP_SOURCES) .build/L10n.swift LLM/Core/Sources/ProofCore/ProofMessage.swift
LIB_SOURCES = $(filter-out Sources/main.swift,$(SOURCES))

ifneq ($(strip $(FEED_URL)),)
WEB = $(SPARKLE)/.checked
WEB_FLAGS = -F $(SPARKLE) -framework Sparkle
endif

.PHONY: build test test-full test-barcodes test-ux run bench local profile check-localizations test-localizations
build: $(BIN)
# Keep provider SDKs outside the GUI process. Build both helpers with the pinned Swift package.
LLM_FLAGS = --package-path LLM --scratch-path "$(CURDIR)/.build/llm" -c release --force-resolved-versions
PROOF = .build/CropTackProof .build/CropTackClaude
$(PROOF): LLM/Package.swift LLM/Core/Package.swift LLM/Package.resolved $(wildcard LLM/Sources/*/*.swift LLM/Core/Sources/*/*.swift) Makefile
	xcrun swift build $(LLM_FLAGS) --product $(@F)
	cp .build/llm/release/$(@F) $@
.PHONY: llm test-llm
llm:
	xcrun swift build $(LLM_FLAGS) --product CropTackLLM
test-llm:
	xcrun swift run $(LLM_FLAGS) LLMChecks

.PHONY: design check-design
.build/design-guide: Sources/DesignTokens.swift Tools/DesignGuide.swift
	mkdir -p .build
	xcrun swiftc -swift-version 6 -module-cache-path .build/cache $^ -o $@
design: .build/design-guide
	.build/design-guide
check-design: .build/design-guide
	.build/design-guide --check

check-localizations:
	python3 Tools/localize.py
.build/L10n.swift: $(TABLES) Tools/localize.py Info.plist | check-localizations
test-localizations: .build/L10n.swift
	mkdir -p .build/LanguageTests.app/Contents/MacOS .build/LanguageTests.app/Contents/Resources
	cp -R Resources/*.lproj .build/LanguageTests.app/Contents/Resources/
	cp Info.plist .build/LanguageTests.app/Contents/
	plutil -replace CFBundleIdentifier -string org.croptack.LanguageTests .build/LanguageTests.app/Contents/Info.plist
	$(SWIFT) .build/L10n.swift Sources/AppLanguage.swift Tests/Localization.swift -o .build/LanguageTests.app/Contents/MacOS/CropTack
	.build/LanguageTests.app/Contents/MacOS/CropTack -AppleLanguages '(en)' en
	.build/LanguageTests.app/Contents/MacOS/CropTack -AppleLanguages '(zh-Hans)' zh-Hans
	.build/LanguageTests.app/Contents/MacOS/CropTack -AppleLanguages '(fr)' en
local:
	$(MAKE) build APP_DIR=.build/local SIGN_IDENTITY=- DISTRIBUTION=0
profile:
	bash Tools/profile.sh
	python3 Tools/summarize.py
$(OCR)/dict.txt: Tools/models.sh Tools/models.sha256
	bash Tools/models.sh
$(MLX)/lib/libmlx.dylib: Tools/mlx.sh
	bash Tools/mlx.sh
	touch $@
.build/PPMLX.inc: $(OCR)/dict.txt Tools/generate_mlx.py Tools/build-mlx.sh Tools/models.sha256
	bash Tools/build-mlx.sh
$(OCR)/pp-mlx.bin: .build/PPMLX.inc
	@test -s $@ && touch $@ || bash Tools/build-mlx.sh
$(MLX_NATIVE): Native/MLX.mm Info.plist Native/OCRChannel.h .build/PPMLX.inc $(MLX)/lib/libmlx.dylib Makefile
	xcrun clang++ -std=c++20 -O3 -mmacosx-version-min=$(MACOS_MIN) -fobjc-arc -I.build -I$(MLX)/include Native/MLX.mm -L$(MLX)/lib -lmlx -Wl,-rpath,@loader_path -Wl,-rpath,@executable_path/../Frameworks -framework Foundation -o $@
.build/Runtime.o: Native/Runtime.cpp Native/Runtime.h Native/OCRChannel.h $(OCR)/dict.txt Info.plist Makefile
	xcrun clang++ -std=c++17 -O3 -mmacosx-version-min=$(MACOS_MIN) -I$(ORT)/include -c $< -o $@
$(ORT_NATIVE): Native/ONNXWorker.cpp .build/Runtime.o Makefile
	xcrun clang++ -std=c++17 -O3 -mmacosx-version-min=$(MACOS_MIN) $< .build/Runtime.o -L$(ORT)/lib -lonnxruntime -framework Accelerate -Wl,-rpath,@executable_path/../Frameworks -Wl,-rpath,@executable_path/onnxruntime-osx-arm64-1.22.0/lib -o $@

.PHONY: ocr-packs test-ocr-packs
OCR_BUILD ?= 1
ocr-packs: $(WORKERS)
	python3 Tools/ocr-pack.py --build $(OCR_BUILD)

test-ocr-packs: .build/check
	$(MAKE) build APP_DIR=.build/pack-test
	python3 Tools/ocr-pack.py --build 1 --output .build/pack-test/current
	python3 Tools/ocr-pack.py --build 2 --output .build/pack-test/next
	.build/check pack-test ".build/pack-test/$(APP_NAME).app" .build/pack-test/current .build/pack-test/next

.build/CropTack.icns: Tools/Icon.swift Sources/AppIcon.swift
	mkdir -p .build/CropTack.iconset
	xcrun swiftc -swift-version 6 -module-cache-path .build/cache $^ -o .build/draw-icon
	.build/draw-icon .build/CropTack.iconset
	iconutil -c icns .build/CropTack.iconset -o $@
$(SPARKLE)/.checked: Tools/sparkle.sh
	bash Tools/sparkle.sh
# Rebuild on channel changes in either direction, including a switch back to offline.
.PHONY: force-configuration
$(APP_TARGET).config: force-configuration
	@mkdir -p "$$(dirname "$@")"
	@printf '%s\n' "$$FEED_URL" "$$ED_PUBLIC_KEY" "$$OCR_BASE_URL" "$$SIGN_IDENTITY" "$$DISTRIBUTION" "$$APP_BUNDLE_ID" "$(word 2,$(DEV_INFO))" | shasum -a 256 > "$@.new"
	@if ! cmp -s "$@.new" "$@"; then mv "$@.new" "$@"; else unlink "$@.new"; fi
$(BIN): $(APP_TARGET).config $(PROOF) Tools/llm-notices.py Tools/check_associations.py
$(BIN): .build/CropTack.icns Design/CropTack-menu.svg $(WEB) $(SOURCES) $(TABLES) Info.plist LICENSE Makefile Tools/localize.py Tools/sign.sh Tools/CropTack.entitlements Tools/check-macos.sh Native/OCRChannel.h
	@if test -e "$(APP).partial"; then mv "$(APP).partial" "$(APP).partial-$$(date +%s)"; fi
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources $(CONTENTS)/Frameworks $(CONTENTS)/Helpers
	cp $(PROOF) $(CONTENTS)/Helpers/
	python3 Tools/llm-notices.py $(CONTENTS)/Resources/LLM-NOTICES.txt
	cp -R .build/llm/release/*Runtime*.bundle $(CONTENTS)/Resources/
	cp Info.plist $(CONTENTS)/
	@printf '%s' "$$APP_BUNDLE_ID" | grep -Eq '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$$' || { echo "Invalid bundle identifier"; exit 1; }
	@plutil -replace CFBundleIdentifier -string "$$APP_BUNDLE_ID" $(CONTENTS)/Info.plist
ifneq ($(DISTRIBUTION),1)
	plutil -replace CFBundleName -string "$(APP_NAME)" $(CONTENTS)/Info.plist
	plutil -insert CFBundleDisplayName -string "$(APP_NAME)" $(CONTENTS)/Info.plist
	plutil -insert CropTackDevelopmentVersion -string "$(word 2,$(DEV_INFO))" $(CONTENTS)/Info.plist
endif
	cp .build/CropTack.icns $(CONTENTS)/Resources/
	cp LICENSE $(CONTENTS)/Resources/
	sed '/<circle /d' Design/CropTack-menu.svg > $(CONTENTS)/Resources/CropTack-frame.svg
ifneq ($(strip $(FEED_URL)),)
	@case "$$FEED_URL" in https://?*) ;; *) echo "HTTPS feed required"; exit 1;; esac
	@printf '%s' "$$ED_PUBLIC_KEY" | grep -Eq '^[A-Za-z0-9+/]{43}=$$' || { echo "Set ED_PUBLIC_KEY"; exit 1; }
	ditto $(SPARKLE)/Sparkle.framework $(CONTENTS)/Frameworks/Sparkle.framework
	cp $(SPARKLE)/LICENSE $(CONTENTS)/Resources/Sparkle-LICENSE
	plutil -insert SUFeedURL -string "$$FEED_URL" $(CONTENTS)/Info.plist
	plutil -insert SUPublicEDKey -string "$$ED_PUBLIC_KEY" $(CONTENTS)/Info.plist
	plutil -insert SUEnableAutomaticChecks -bool YES $(CONTENTS)/Info.plist
	plutil -insert SUAllowsAutomaticUpdates -bool NO $(CONTENTS)/Info.plist
	plutil -insert SUVerifyUpdateBeforeExtraction -bool YES $(CONTENTS)/Info.plist
	plutil -insert SURequireSignedFeed -bool YES $(CONTENTS)/Info.plist
	plutil -insert SURequireFeedBundleIdentifier -bool YES $(CONTENTS)/Info.plist
	plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 $(CONTENTS)/Info.plist
	plutil -insert SUAllowsPackageUpdates -bool NO $(CONTENTS)/Info.plist
endif
	cp -R Resources/*.lproj $(CONTENTS)/Resources/
ifneq ($(strip $(OCR_BASE_URL)),)
	@case "$$OCR_BASE_URL" in https://?*) ;; *) echo "HTTPS OCR source required"; exit 1;; esac
	plutil -insert CropTackOCRBaseURL -string "$$OCR_BASE_URL" $(CONTENTS)/Info.plist
endif
	python3 Tools/check_associations.py $(CONTENTS)/Info.plist
	$(SWIFT) $(WEB_FLAGS) $(SOURCES) $(CHANNEL) -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o $(CONTENTS)/MacOS/CropTack
	bash Tools/check-macos.sh $(CONTENTS)/MacOS/CropTack $(CONTENTS)/Helpers/CropTackProof $(CONTENTS)/Helpers/CropTackClaude
	bash Tools/sign.sh "$(APP).partial"
	@if test -e "$(APP)"; then mv "$(APP)" "$(APP).backup-$$(date +%Y%m%d%H%M%S)"; fi
	mv "$(APP).partial" "$(APP)"
run: build
	open "$(APP)"
.build/check: $(PROOF) $(LIB_SOURCES) $(TABLES) $(TEST_SOURCES) $(WORKERS) Makefile Info.plist Native/OCRChannel.h
	cp -R Resources/*.lproj .build/
	$(SWIFT) $(LIB_SOURCES) $(TEST_SOURCES) $(CHANNEL) -o .build/check
.PHONY: check-macos
check-macos: $(PROOF) $(WORKERS)
	bash Tools/check-macos.sh $(PROOF) $(MLX_NATIVE) $(ORT_NATIVE)
.PHONY: install-hooks test-commits release-plan
install-hooks:
	@test -x .githooks/commit-msg || { echo "Missing executable .githooks/commit-msg" >&2; exit 1; }
	@set -eu; \
	if current=$$(git config --get core.hooksPath); then \
		test "$$current" = .githooks || { echo "Existing core.hooksPath, keep it and chain .githooks/commit-msg" >&2; exit 1; }; \
	else \
		for hook in "$$(git rev-parse --git-path hooks)"/*; do \
			case "$$hook" in *.sample) continue ;; esac; \
			if test -f "$$hook" && test -x "$$hook"; then echo "Existing hook $$hook, install manually" >&2; exit 1; fi; \
		done; \
		git config --local core.hooksPath .githooks; \
	fi
test-commits:
	python3 Tools/test-commits.py
	python3 Tools/test-release-candidate.py
release-plan:
	python3 Tools/commits.py plan $(if $(BASE),--base "$(BASE)")

.PHONY: test-dev-instance
test-dev-instance:
	python3 Tools/test-dev-instance.py
test: test-dev-instance check-design test-localizations .build/check test-llm check-macos
	.build/check
test-full: test-dev-instance check-design test-localizations .build/check test-llm check-macos
	.build/check full
test-barcodes: .build/check
	.build/check barcodes
test-ux: .build/check
	.build/check ux
bench: .build/check
	.build/check vision
	.build/check paddle
	.build/check vision dense
	.build/check paddle dense
	.build/check mlx native
	.build/check mlx native dense
	.build/check mlx native vary

.build/profile: $(LIB_SOURCES) $(TEST_SOURCES) $(MLX_ASSETS) Makefile Info.plist Native/Runtime.cpp Native/Runtime.h Native/OCRChannel.h $(OCR)/dict.txt
	xcrun clang++ -std=c++17 -O3 -mmacosx-version-min=$(MACOS_MIN) -DOCR_PROFILE -I$(ORT)/include -c Native/Runtime.cpp -o .build/Profile.o
	$(SWIFT) -D OCR_PROFILE $(LIB_SOURCES) $(TEST_SOURCES) $(subst Runtime.o,Profile.o,$(RUNTIME)) -Xlinker -rpath -Xlinker @executable_path/ocr/onnxruntime-osx-arm64-1.22.0/lib -o $@


.PHONY: dmg distribution notarize experience https-preview
dmg: build
	bash Tools/package.sh "$(APP)" Local
distribution:
	$(MAKE) build APP=.build/distribution/CropTack.app DISTRIBUTION=1
	bash Tools/package.sh .build/distribution/CropTack.app DeveloperID
RELEASE_OCR = .build/distribution/ocr
.PHONY: release-ocr
release-ocr: .build/check
	@test "$(DISTRIBUTION)" = 1
	python3 Tools/ocr-pack.py --build $(shell plutil -extract CFBundleVersion raw Info.plist) --output $(RELEASE_OCR) --notary-zip $(RELEASE_OCR)/workers.zip
	.build/check pack-test .build/distribution/CropTack.app $(RELEASE_OCR)
notarize: distribution
	$(MAKE) release-ocr DISTRIBUTION=1
	bash Tools/notarize.sh --ocr
	bash Tools/notarize.sh .build/distribution/CropTack.app
	python3 Tools/appcast.py sign $(SPARKLE)/bin
experience: .build/check
	.build/check scenes
	.build/check many
	.build/check pin-perf
https-preview:
	@test -n "$$FEED_URL" && test -n "$$ED_PUBLIC_KEY"
	$(MAKE) build APP_DIR=.build/web SIGN_IDENTITY=- DISTRIBUTION=0

# Optional local benchmark. Python only participates in the legacy comparison, never in CropTack.app.
BENCH_SRC = $(LIB_SOURCES) Tools/BackendBench/Trial.swift
.build/bench-ort.dylib: $(BENCH_SRC) .build/Runtime.o Makefile
	$(SWIFT) -emit-library $(BENCH_SRC) $(RUNTIME) -Xlinker -rpath -Xlinker @loader_path/ocr/onnxruntime-osx-arm64-1.22.0/lib -o $@
.build/bench-mlx.dylib: $(BENCH_SRC) Tools/BackendBench/Bridge.cpp Native/Runtime.h Makefile
	xcrun clang++ -std=c++17 -O3 -mmacosx-version-min=$(MACOS_MIN) -INative -c Tools/BackendBench/Bridge.cpp -o .build/bench-bridge.o
	$(SWIFT) -emit-library $(BENCH_SRC) -D OCR_DIRECT -lz -import-objc-header Native/Runtime.h .build/bench-bridge.o -o $@
.PHONY: backend-bench
backend-bench: .build/check .build/bench-ort.dylib .build/bench-mlx.dylib
	.build/check export-bench
	.build/check export-bench dense
	.build/mlx-env/bin/python Tools/BackendBench/bench.py .build/ocr-bilingual.png .build/ocr-dense.png

.PHONY: source check-source
check-source: check-localizations check-design
	python3 Tools/source.py --check

source: check-localizations check-design
	python3 Tools/source.py
