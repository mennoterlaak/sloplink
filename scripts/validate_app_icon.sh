#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
developer_dir="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
xcode_app="${developer_dir%/Contents/Developer}"
icon_tool="${ICON_COMPOSER_TOOL:-${xcode_app}/Contents/Applications/Icon Composer.app/Contents/Executables/ictool}"
icon_document="${repo_root}/SlopLink/Resources/SlopLink.icon"
output_dir="${1:-${repo_root}/artifacts/icon-validation}"

if [[ ! -x "${icon_tool}" ]]; then
  printf 'error: Icon Composer command-line tool not found: %s\n' "${icon_tool}" >&2
  exit 1
fi

mkdir -p -- "${output_dir}"
for size in 1024 64; do
  for rendition in Default Dark ClearLight ClearDark TintedLight TintedDark; do
    if [[ "${rendition}" == Tinted* ]]; then
      tint_arguments=(--tint-color 0.58 --tint-strength 0.7)
      "${icon_tool}" "${icon_document}" \
        --export-image \
        --output-file "${output_dir}/${rendition}-${size}.png" \
        --platform iOS \
        --rendition "${rendition}" \
        --width "${size}" \
        --height "${size}" \
        --scale 1 \
        --design-generation 27 \
        "${tint_arguments[@]}" >/dev/null
    else
      "${icon_tool}" "${icon_document}" \
        --export-image \
        --output-file "${output_dir}/${rendition}-${size}.png" \
        --platform iOS \
        --rendition "${rendition}" \
        --width "${size}" \
        --height "${size}" \
        --scale 1 \
        --design-generation 27 >/dev/null
    fi
    dimensions="$(sips -g pixelWidth -g pixelHeight "${output_dir}/${rendition}-${size}.png" 2>/dev/null)"
    if [[ "${dimensions}" != *"pixelWidth: ${size}"* || "${dimensions}" != *"pixelHeight: ${size}"* ]]; then
      printf 'error: Icon Composer produced the wrong size for %s %s\n' "${rendition}" "${size}" >&2
      exit 1
    fi
  done
done

printf 'SlopLink icon renditions exported for visual validation: %s\n' "${output_dir}"
