#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -- "${script_dir}/.." && pwd)"
xcode_app="${XCODE_APP:-/Applications/Xcode-beta.app}"
developer_dir="${DEVELOPER_DIR:-${xcode_app}/Contents/Developer}"
destination="${DESTINATION:-}"
derived_data="${DERIVED_DATA_PATH:-${repo_root}/.derivedData}"
build_only=false
regenerate=true
dry_run=false
check_project_drift=false
code_coverage="NO"
test_scope="${TEST_SCOPE:-deterministic}"
test_workers="${TEST_WORKERS:-4}"
test_diagnostics="${TEST_DIAGNOSTICS:-never}"

live_ui_tests=(
  "SlopLinkUITests/SlopLinkLiveHostUITests/testLiveAddsEnvironmentWithoutReplacingExistingHost"
  "SlopLinkUITests/SlopLinkLiveLifecycleUITests/testLiveExistingHostSendsPromptWithoutReconnect"
  "SlopLinkUITests/SlopLinkLiveLifecycleUITests/testLiveNewThreadSelectionSurvivesPhysicalBackgroundAndForeground"
  "SlopLinkUITests/SlopLinkLiveHostUITests/testLivePairingPersistsOnPasscodeFreeDevelopmentDevice"
  "SlopLinkUITests/SlopLinkLiveHostUITests/testLiveCodexVerticalSlice"
  "SlopLinkUITests/SlopLinkLiveHostUITests/testLiveTerminalUsesDirectKeyboardInput"
  "SlopLinkUITests/SlopLinkLiveHostUITests/testLiveWorkspaceToolsSurface"
)

smoke_ui_tests=(
  "SlopLinkUITests/SlopLinkOnboardingUITests/testAddHostExplainsDirectT3Pairing"
  "SlopLinkUITests/SlopLinkOnboardingUITests/testAddHostFormSupportsAccessibilityTextSize"
  "SlopLinkUITests/SlopLinkOnboardingUITests/testFirstLaunchShowsEmptyHostsBeforeDirectAddHostForm"
)

usage() {
  cat <<'USAGE'
Usage: verify_ipados.sh [options]

Builds and tests SlopLink on an installed iPadOS 27 simulator using Xcode-beta.
This is intended for local development on a Mac with the required SDK.

Options:
  --build-only              Build without running unit/UI tests
  --code-coverage           Collect test coverage (off by default for Xcode 27 stability)
  --dry-run                 Validate Xcode/SDK/simulator selection without building
  --destination VALUE      Override the xcodebuild destination
  --derived-data PATH      Override the DerivedData directory
  --test-scope SCOPE       Select deterministic (default), fast, unit, ui, live, or all
  --test-workers COUNT     Maximum parallel simulator workers (default: 4)
  --test-diagnostics MODE  Collect verbose diagnostics: never (default) or on-failure
  --check-project-drift    Fail if XcodeGen changes committed project/plist files
  --skip-project-generation
                            Use the existing SlopLink.xcodeproj
  -h, --help                Show this help

Environment overrides: XCODE_APP, DEVELOPER_DIR, DESTINATION, DERIVED_DATA_PATH,
TEST_SCOPE, TEST_WORKERS, and TEST_DIAGNOSTICS.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-only)
      build_only=true
      shift
      ;;
    --code-coverage)
      code_coverage="YES"
      shift
      ;;
    --dry-run)
      dry_run=true
      shift
      ;;
    --destination)
      destination="${2:?--destination requires a value}"
      shift 2
      ;;
    --derived-data)
      derived_data="${2:?--derived-data requires a path}"
      shift 2
      ;;
    --test-scope)
      test_scope="${2:?--test-scope requires a value}"
      shift 2
      ;;
    --test-workers)
      test_workers="${2:?--test-workers requires a value}"
      shift 2
      ;;
    --test-diagnostics)
      test_diagnostics="${2:?--test-diagnostics requires a value}"
      shift 2
      ;;
    --check-project-drift)
      check_project_drift=true
      shift
      ;;
    --skip-project-generation)
      regenerate=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'error: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${test_scope}" in
  deterministic|fast|unit|ui|live|all) ;;
  *)
    printf 'error: unsupported test scope: %s\n' "${test_scope}" >&2
    usage >&2
    exit 2
    ;;
esac
if [[ ! "${test_workers}" =~ ^[1-9][0-9]*$ ]]; then
  printf 'error: --test-workers must be a positive integer; received %s\n' "${test_workers}" >&2
  exit 2
fi
case "${test_diagnostics}" in
  never|on-failure) ;;
  *)
    printf 'error: --test-diagnostics must be never or on-failure; received %s\n' "${test_diagnostics}" >&2
    exit 2
    ;;
esac

if [[ "${check_project_drift}" == true && "${regenerate}" != true ]]; then
  printf '%s\n' 'error: --check-project-drift requires project generation' >&2
  exit 2
fi
if [[ "${check_project_drift}" == true && "${dry_run}" == true ]]; then
  printf '%s\n' 'error: --check-project-drift cannot be used with --dry-run' >&2
  exit 2
fi

if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' 'error: iPadOS verification requires macOS' >&2
  exit 1
fi
if [[ ! -x "${developer_dir}/usr/bin/xcodebuild" ]]; then
  printf 'error: xcodebuild is unavailable under DEVELOPER_DIR=%s\n' "${developer_dir}" >&2
  exit 1
fi

export DEVELOPER_DIR="${developer_dir}"
sdk_version="$(xcrun --sdk iphonesimulator --show-sdk-version)"
sdk_major="${sdk_version%%.*}"
if [[ ! "${sdk_major}" =~ ^[0-9]+$ ]] || (( sdk_major < 27 )); then
  printf 'error: iPadOS 27 or newer simulator SDK required; selected SDK is %s\n' "${sdk_version}" >&2
  exit 1
fi

if [[ "${regenerate}" == true ]]; then
  if ! command -v xcodegen >/dev/null 2>&1; then
    printf '%s\n' 'error: xcodegen is required to generate SlopLink.xcodeproj' >&2
    exit 1
  fi
  if [[ "${dry_run}" != true ]]; then
    project_fingerprints=""
    if [[ "${check_project_drift}" == true ]]; then
      project_fingerprints="$(mktemp)"
      trap 'rm -f -- "${project_fingerprints}"' EXIT
      (
        cd -- "${repo_root}"
        find SlopLink.xcodeproj SlopLink/Resources/Info.plist -type f -print0 \
          | sort -z \
          | xargs -0 shasum -a 256
      ) > "${project_fingerprints}"
    fi
    (cd -- "${repo_root}" && xcodegen generate --spec project.yml)
    if [[ "${check_project_drift}" == true ]]; then
      generated_fingerprints="$(mktemp)"
      trap 'rm -f -- "${project_fingerprints}" "${generated_fingerprints}"' EXIT
      (
        cd -- "${repo_root}"
        find SlopLink.xcodeproj SlopLink/Resources/Info.plist -type f -print0 \
          | sort -z \
          | xargs -0 shasum -a 256
      ) > "${generated_fingerprints}"
      if ! cmp -s "${project_fingerprints}" "${generated_fingerprints}"; then
        printf '%s\n' 'error: XcodeGen changed the checked-in project/plist output' >&2
        diff -u "${project_fingerprints}" "${generated_fingerprints}" >&2 || true
        exit 1
      fi
    fi
  fi
elif [[ ! -d "${repo_root}/SlopLink.xcodeproj" ]]; then
  printf '%s\n' 'error: SlopLink.xcodeproj is missing; remove --skip-project-generation' >&2
  exit 1
fi

if [[ -z "${destination}" ]]; then
  destination_id="$(xcrun simctl list devices available --json | python3 -c '
import json
import re
import sys

devices = json.load(sys.stdin).get("devices", {})
candidates = []
for runtime, runtime_devices in devices.items():
    match = re.search(r"\.iOS-(\d+)-", runtime)
    if not match or int(match.group(1)) < 27:
        continue
    for device in runtime_devices:
        if device.get("isAvailable") and str(device.get("name", "")).startswith("iPad"):
            name = str(device["name"])
            priority = 0 if name == "iPad Pro 13-inch (M5)" else 1
            candidates.append((priority, runtime, name, device["udid"]))
if not candidates:
    raise SystemExit("no available iPadOS 27 simulator found")
print(sorted(candidates)[0][3])
')" || {
    printf '%s\n' 'error: could not select an available iPadOS 27 simulator' >&2
    exit 1
  }
  destination="platform=iOS Simulator,id=${destination_id}"
fi

action="test"
if [[ "${build_only}" == true ]]; then
  action="build"
fi

printf 'Xcode: %s\n' "$(xcodebuild -version | tr '\n' ' ')"
printf 'Simulator SDK: %s\n' "${sdk_version}"
printf 'Destination: %s\n' "${destination}"
printf 'Action: %s\n' "${action}"
if [[ "${action}" == test ]]; then
  printf 'Code coverage: %s\n' "${code_coverage}"
  printf 'Test scope: %s\n' "${test_scope}"
  printf 'Verbose failure diagnostics: %s\n' "${test_diagnostics}"
  if [[ "${test_scope}" == fast || "${test_scope}" == unit || "${test_scope}" == live ]]; then
    printf '%s\n' 'Parallel workers: disabled for this scope'
  else
    printf 'Parallel workers: %s\n' "${test_workers}"
  fi
fi

if [[ "${dry_run}" == true ]]; then
  printf '%s\n' 'iPadOS verification dry run passed'
  exit 0
fi

xcodebuild_arguments=(
  -quiet
  -project "${repo_root}/SlopLink.xcodeproj"
  -scheme SlopLink
  -destination "${destination}"
  -derivedDataPath "${derived_data}"
)
if [[ "${action}" == test ]]; then
  case "${test_scope}" in
    fast) test_plan="SlopLinkVerify" ;;
    deterministic|unit|ui) test_plan="SlopLinkAlpha" ;;
    live) test_plan="SlopLinkLive" ;;
    all) test_plan="SlopLinkAll" ;;
  esac
  xcodebuild_arguments+=(
    -testPlan "${test_plan}"
    -enableCodeCoverage "${code_coverage}"
    -collect-test-diagnostics "${test_diagnostics}"
  )
  if [[ "${test_scope}" == fast || "${test_scope}" == unit || "${test_scope}" == live ]]; then
    xcodebuild_arguments+=(-parallel-testing-enabled NO)
  else
    xcodebuild_arguments+=(
      -parallel-testing-enabled YES
      -parallel-testing-worker-count "${test_workers}"
    )
  fi

  case "${test_scope}" in
    deterministic)
      for test_identifier in "${live_ui_tests[@]}"; do
        xcodebuild_arguments+=("-skip-testing:${test_identifier}")
      done
      ;;
    fast)
      xcodebuild_arguments+=("-only-testing:SlopLinkTests")
      for test_identifier in "${smoke_ui_tests[@]}"; do
        xcodebuild_arguments+=("-only-testing:${test_identifier}")
      done
      ;;
    unit)
      xcodebuild_arguments+=("-only-testing:SlopLinkTests")
      ;;
    ui)
      xcodebuild_arguments+=("-only-testing:SlopLinkUITests")
      for test_identifier in "${live_ui_tests[@]}"; do
        xcodebuild_arguments+=("-skip-testing:${test_identifier}")
      done
      ;;
    live)
      for test_identifier in "${live_ui_tests[@]}"; do
        xcodebuild_arguments+=("-only-testing:${test_identifier}")
      done
      ;;
    all) ;;
  esac
fi

xcodebuild_arguments+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO "${action}")
xcodebuild "${xcodebuild_arguments[@]}"
