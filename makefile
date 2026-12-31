.DEFAULT_GOAL := build

CONFIGURATION ?= Debug
DERIVED_DATA_PATH ?= .build/Xcode
DERIVED_DATA_PATH_MACOS ?= .build/Xcode-macOS

XCODE_FLAGS = -project AIMetaCleaner.xcodeproj -scheme AIMetaCleaner \
	-configuration "$(CONFIGURATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" \
	CODE_SIGNING_ALLOWED=NO
XCODE_FLAGS_MACOS = -project AIMetaCleaner.xcodeproj -scheme AIMetaCleaner-macOS \
	-configuration "$(CONFIGURATION)" -derivedDataPath "$(DERIVED_DATA_PATH_MACOS)" \
	CODE_SIGNING_ALLOWED=NO
SWIFT_PATHS = AIMetaCleaner

.PHONY: build build-macos lint complex format fmt apm_ci apm_audit

build:
	xcodebuild $(XCODE_FLAGS) -destination 'generic/platform=iOS' build

build-macos:
	xcodebuild $(XCODE_FLAGS_MACOS) -destination 'generic/platform=macOS' build

lint:
	xcrun swift-format lint --strict --recursive $(SWIFT_PATHS)

complex:
	swiftlint lint --config .swiftlint.yml $(SWIFT_PATHS)

fmt format:
	xcrun swift-format format --in-place --recursive $(SWIFT_PATHS)

apm_ci:
	apm install --policy ./apm-policy.yml --frozen

apm_audit:
	apm audit --ci --policy ./apm-policy.yml
