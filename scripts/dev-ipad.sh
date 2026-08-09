#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -- "${script_dir}/.." && pwd)"
action="${1:-sim}"
xcode_app="${XCODE_APP:-/Applications/Xcode-beta.app}"
developer_dir="${DEVELOPER_DIR:-${xcode_app}/Contents/Developer}"
derived_data="${DERIVED_DATA_PATH:-${repo_root}/.derivedData}"
project="${repo_root}/SlopLink.xcodeproj"
scheme="SlopLink"
bundle_id="${SLOPLINK_BUNDLE_ID:-app.sloplink}"
device="${SLOPLINK_DEVICE:-iPad}"

usage() {
  cat <<'USAGE'
Usage: dev-ipad.sh sim|sim-console|device|device-console

Fast Apple client loop. It reuses DerivedData, does not run tests or XcodeGen,
and installs over the existing app so paired-host data remains intact.

Environment overrides:
  SLOPLINK_SIMULATOR         Simulator name or UUID
  SLOPLINK_DEVICE            Physical device name or identifier (default: iPad)
  SLOPLINK_DEVELOPMENT_TEAM  Optional signing team override
  SLOPLINK_BUNDLE_ID         Optional bundle identifier override
  SLOPLINK_KEYCHAIN_GROUP    Optional shared Keychain group override
  SLOPLINK_STORAGE_NAMESPACE Optional local storage namespace override
  SLOPLINK_OPEN_DEVICE_HUB   Set to 1 to open Device Hub after launch
  DEVELOPER_DIR, XCODE_APP, DERIVED_DATA_PATH
USAGE
}

if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' 'error: iPad development requires macOS' >&2
  exit 1
fi
if [[ ! -x "${developer_dir}/usr/bin/xcodebuild" ]]; then
  printf 'error: xcodebuild is unavailable under %s\n' "${developer_dir}" >&2
  exit 1
fi
if [[ ! -d "${project}" ]]; then
  printf '%s\n' 'error: SlopLink.xcodeproj is missing; run make project once' >&2
  exit 1
fi

export DEVELOPER_DIR="${developer_dir}"

open_device_hub_if_requested() {
  if [[ "${SLOPLINK_OPEN_DEVICE_HUB:-0}" == 1 ]]; then
    open "${developer_dir}/Applications/DeviceHub.app"
  fi
}

build_app() {
  local destination="$1"
  shift
  local started_at="${SECONDS}"
  local arguments=(
    -quiet
    -project "${project}"
    -scheme "${scheme}"
    -configuration Debug
    -destination "${destination}"
    -derivedDataPath "${derived_data}"
  )
  arguments+=("$@")
  arguments+=(COMPILER_INDEX_STORE_ENABLE=NO)
  if [[ -n "${SLOPLINK_DEVELOPMENT_TEAM:-}" ]]; then
    arguments+=("DEVELOPMENT_TEAM=${SLOPLINK_DEVELOPMENT_TEAM}")
  fi
  if [[ -n "${SLOPLINK_BUNDLE_ID:-}" ]]; then
    arguments+=("SLOPLINK_BUNDLE_ID=${SLOPLINK_BUNDLE_ID}")
  fi
  if [[ -n "${SLOPLINK_KEYCHAIN_GROUP:-}" ]]; then
    arguments+=("SLOPLINK_KEYCHAIN_GROUP=${SLOPLINK_KEYCHAIN_GROUP}")
  fi
  if [[ -n "${SLOPLINK_STORAGE_NAMESPACE:-}" ]]; then
    arguments+=("SLOPLINK_STORAGE_NAMESPACE=${SLOPLINK_STORAGE_NAMESPACE}")
  fi
  arguments+=(build)

  printf 'incremental iPad build: %s\n' "${destination}"
  xcodebuild "${arguments[@]}"
  printf 'build completed in %ss\n' "$((SECONDS - started_at))"
}

resolved_bundle_id() {
  local app="$1"
  local info_plist="${app}/Info.plist"
  if [[ -f "${info_plist}" ]]; then
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${info_plist}" 2>/dev/null \
      || printf '%s\n' "${bundle_id}"
    return
  fi
  printf '%s\n' "${bundle_id}"
}

select_simulator() {
  local selector="${SLOPLINK_SIMULATOR:-}"
  local devices_json
  local result
  devices_json="$(mktemp "${TMPDIR:-/tmp}/sloplink-simulators.XXXXXX")"
  xcrun simctl list devices available --json > "${devices_json}"
  if ! result="$(python3 - "${selector}" "${devices_json}" <<'PY'
import json
import re
import sys

selector = sys.argv[1]
with open(sys.argv[2], encoding="utf-8") as source:
    payload = json.load(source)
candidates = []
for runtime, devices in payload.get("devices", {}).items():
    match = re.search(r"\.iOS-(\d+)-", runtime)
    if not match or int(match.group(1)) < 27:
        continue
    for device in devices:
        if not device.get("isAvailable") or "iPad" not in str(device.get("name", "")):
            continue
        name = str(device["name"])
        udid = str(device["udid"])
        state = str(device.get("state", ""))
        if selector and selector not in {name, udid}:
            continue
        priority = (
            0 if state == "Booted" and name.startswith("SlopLink -") else
            1 if state == "Booted" else
            2 if name == "iPad Pro 13-inch (M5)" else
            3
        )
        candidates.append((priority, name, udid))
if not candidates:
    target = selector or "an available iPadOS 27 simulator"
    raise SystemExit(f"error: could not find {target}")
priority, name, udid = sorted(candidates)[0]
print(f"{udid}\t{name}")
PY
)"; then
    rm -f -- "${devices_json}"
    return 1
  fi
  rm -f -- "${devices_json}"
  printf '%s\n' "${result}"
}

run_simulator() {
  local selection
  local simulator_id
  local simulator_name
  selection="$(select_simulator)"
  IFS=$'\t' read -r simulator_id simulator_name <<<"${selection}"
  printf 'simulator: %s (%s)\n' "${simulator_name}" "${simulator_id}"

  xcrun simctl boot "${simulator_id}" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "${simulator_id}" -b
  # Keep simulator code signing enabled. SlopLink's live profile and device
  # identity stores use Keychain, which rejects an unsigned simulator binary
  # with errSecMissingEntitlement even when no explicit access group is used.
  build_app "platform=iOS Simulator,id=${simulator_id}"

  app="${derived_data}/Build/Products/Debug-iphonesimulator/SlopLink.app"
  [[ -d "${app}" ]] || {
    printf 'error: simulator app was not produced: %s\n' "${app}" >&2
    exit 1
  }
  xcrun simctl install "${simulator_id}" "${app}"
  installed_bundle_id="$(resolved_bundle_id "${app}")"
  xcrun simctl launch --terminate-running-process "${simulator_id}" "${installed_bundle_id}"
  open_device_hub_if_requested
  printf '%s\n' 'SlopLink launched without clearing simulator data'
}

run_device() {
  build_app 'generic/platform=iOS' -allowProvisioningUpdates
  app="${derived_data}/Build/Products/Debug-iphoneos/SlopLink.app"
  [[ -d "${app}" ]] || {
    printf 'error: physical-device app was not produced: %s\n' "${app}" >&2
    exit 1
  }
  xcrun devicectl device install app --device "${device}" "${app}"
  installed_bundle_id="$(resolved_bundle_id "${app}")"
  xcrun devicectl device process launch \
    --device "${device}" \
    --terminate-existing \
    "${installed_bundle_id}"
  open_device_hub_if_requested
  printf 'SlopLink launched on %s without clearing paired-host data\n' "${device}"
}

case "${action}" in
  sim)
    run_simulator
    ;;
  sim-console)
    selection="$(select_simulator)"
    IFS=$'\t' read -r simulator_id simulator_name <<<"${selection}"
    printf 'attaching console to %s; press Ctrl-C to detach\n' "${simulator_name}"
    app="${derived_data}/Build/Products/Debug-iphonesimulator/SlopLink.app"
    installed_bundle_id="$(resolved_bundle_id "${app}")"
    xcrun simctl launch --terminate-running-process --console-pty "${simulator_id}" "${installed_bundle_id}"
    ;;
  device)
    run_device
    ;;
  device-console)
    printf 'attaching console to %s; press Ctrl-C to detach\n' "${device}"
    app="${derived_data}/Build/Products/Debug-iphoneos/SlopLink.app"
    installed_bundle_id="$(resolved_bundle_id "${app}")"
    xcrun devicectl device process launch \
      --device "${device}" \
      --terminate-existing \
      --console \
      "${installed_bundle_id}"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    printf 'error: unknown action: %s\n' "${action}" >&2
    usage >&2
    exit 2
    ;;
esac
