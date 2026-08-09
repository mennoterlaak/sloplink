DEVELOPER_DIR ?= /Applications/Xcode-beta.app/Contents/Developer
PROJECT := SlopLink.xcodeproj
SCHEME := SlopLink
DESTINATION ?= platform=iOS Simulator,name=iPad Pro 13-inch (M5),OS=27.0
TEST_WORKERS ?= 4
SWIFT_FORMAT ?= xcrun swift-format
SWIFT_SOURCE_DIRS := SlopLink SlopLinkTests SlopLinkUITests

.PHONY: project format lint build test test-fast test-unit test-ui test-extended test-live test-all check dev-sim dev-sim-console dev-device dev-device-console clean

project:
	xcodegen generate --spec project.yml

format:
	$(SWIFT_FORMAT) format --configuration .swift-format --in-place --recursive $(SWIFT_SOURCE_DIRS)

lint:
	$(SWIFT_FORMAT) lint --configuration .swift-format --strict --recursive $(SWIFT_SOURCE_DIRS)

build: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" xcodebuild \
		-project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination "$(DESTINATION)" \
		-derivedDataPath .derivedData \
		CODE_SIGNING_ALLOWED=NO \
		build

test: test-extended

test-fast: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" \
	DESTINATION="$(DESTINATION)" \
	TEST_WORKERS="$(TEST_WORKERS)" \
	./scripts/verify_ipados.sh --skip-project-generation --test-scope fast

test-unit: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" \
	DESTINATION="$(DESTINATION)" \
	TEST_WORKERS="$(TEST_WORKERS)" \
	./scripts/verify_ipados.sh --skip-project-generation --test-scope unit

test-ui: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" \
	DESTINATION="$(DESTINATION)" \
	TEST_WORKERS="$(TEST_WORKERS)" \
	./scripts/verify_ipados.sh --skip-project-generation --test-scope ui

test-extended: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" \
	DESTINATION="$(DESTINATION)" \
	TEST_WORKERS="$(TEST_WORKERS)" \
	./scripts/verify_ipados.sh --skip-project-generation --test-scope deterministic

test-live: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" \
	DESTINATION="$(DESTINATION)" \
	./scripts/verify_ipados.sh --skip-project-generation --test-scope live

test-all: project
	DEVELOPER_DIR="$(DEVELOPER_DIR)" \
	DESTINATION="$(DESTINATION)" \
	TEST_WORKERS="$(TEST_WORKERS)" \
	./scripts/verify_ipados.sh --skip-project-generation --test-scope all

check: lint
	python3 scripts/check_apple_project.py
	TEST_WORKERS="$(TEST_WORKERS)" ./scripts/verify_ipados.sh --check-project-drift

dev-sim:
	./scripts/dev-ipad.sh sim

dev-sim-console:
	./scripts/dev-ipad.sh sim-console

dev-device:
	./scripts/dev-ipad.sh device

dev-device-console:
	./scripts/dev-ipad.sh device-console

clean:
	rm -rf .derivedData
