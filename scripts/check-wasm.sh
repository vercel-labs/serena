#!/usr/bin/env bash
# Build Serena and Macros for wasm32-unknown-wasip1 and run portable Swift Testing suites in WasmKit.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$root"

detect_wasm_sdk() {
  if [[ -n "${SWIFT_WASM_SDK:-}" ]]; then
    printf '%s\n' "$SWIFT_WASM_SDK"
    return
  fi
  local tag
  tag=$(swiftc -print-target-info | sed -n 's/.*"swiftCompilerTag"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
  if [[ -z "$tag" ]]; then
    echo "error: failed to detect swiftCompilerTag from swiftc -print-target-info" >&2
    exit 1
  fi
  printf '%s_wasm\n' "$tag"
}

sdk="$(detect_wasm_sdk)"
if ! swift sdk list | grep -Fxq "$sdk"; then
  echo "error: Swift Wasm SDK '$sdk' is not installed." >&2
  echo "Install the matching SDK bundle from https://www.swift.org/documentation/articles/wasm-getting-started.html" >&2
  exit 1
fi

if ! command -v wasmkit >/dev/null 2>&1; then
  echo "error: wasmkit not found on PATH (install an open-source Swift 6.4.4 toolchain via swiftly)." >&2
  exit 1
fi

scratch="${SERENA_WASM_SCRATCH:-/tmp/serena-wasm-check}"
macros_scratch="${SERENA_WASM_MACROS_SCRATCH:-${scratch}-macros}"

build_flags=(
  --disable-default-traits
  --swift-sdk "$sdk"
  --scratch-path "$scratch"
  -Xlinker --stack-first
  -Xlinker --global-base=4194304
  -Xlinker -z -Xlinker stack-size=4194304
)
macros_flags=(
  --package-path Macros
  --swift-sdk "$sdk"
  --scratch-path "$macros_scratch"
)
if [[ "${SERENA_WASM_NO_DEBUG_INFO:-0}" == "1" ]]; then
  build_flags+=(-debug-info-format none)
  macros_flags+=(-debug-info-format none)
fi

echo "==> Building Serena package and test runners for $sdk"
SERENA_DISABLE_BUNDLED_DEPS=1 swift build "${build_flags[@]}" --build-tests

if [[ "${SERENA_WASM_SKIP_MACROS:-0}" != "1" ]]; then
  echo "==> Building isolated Macros package for $sdk"
  SERENA_DISABLE_BUNDLED_DEPS=1 swift build "${macros_flags[@]}"
fi

bin_dir="$scratch/out/Products/Debug-webassembly-wasm32"
if [[ ! -d "$bin_dir" ]]; then
  bin_dir="$(dirname "$(find "$scratch" -name 'SerenaLayoutTests-test-runner.wasm' | head -n 1)")"
fi

default_suites=(
  SerenaCoreTests
  SerenaLayoutTests
  SerenaMotionTests
  SerenaRenderTests
  SerenaRefTests
  SerenaGPUTests
  SerenaTextTests
  SerenaImageTests
  SerenaEditTests
  SerenaA11yTests
  SerenaAccessKitTests
  SerenaMainLoopTests
  SerenaRuntimeTests
  SerenaI18nTests
  SerenaChartsTests
  SerenaMermaidTests
  SerenaCodeTests
  SerenaMarkdownTests
  SerenaMetalTests
  SerenaInspectorTests
  SerenaWebViewTests
  SerenaUITests:environmentCoWSizeIsolationAndDeepLoweringSafety
  SerenaCLIKitTests:SerenaDevAndMCPRegressionTests/devRunnerWithoutSubprocess
  SerenaTestingTests:VideoRecorderTests
)

if [[ "$#" -gt 0 ]]; then
  suites=("$@")
else
  suites=("${default_suites[@]}")
fi

check_shader_export() (
  local fixture
  fixture=$(mktemp -d /tmp/serena-wasi.XXXXXX)
  trap 'rm -rf "$fixture"' EXIT
  printf original > "$fixture/serena_unified.metal"
  if wasmkit run --stack-size 8388608 --dir "$fixture" "$bin_dir/serena-metallib.wasm" \
    --emit-msl-only --out-dir "$fixture" > "$fixture/log" 2>&1; then
    echo "error: shader export unexpectedly succeeded on WASI" >&2
    exit 1
  fi
  grep -Fq 'SHA-256 subprocess calculation is unavailable' "$fixture/log"
  [[ "$(cat "$fixture/serena_unified.metal")" == original ]]
  [[ ! -e "$fixture/serena_unified.metal.sha" ]]
)

# Accept either a full test target or Target:filter for a focused Swift Testing run.
run_suite() (
  local suite="${1%%:*}"
  local runner="$bin_dir/${suite}-test-runner.wasm"
  if [[ ! -f "$runner" ]]; then
    echo "error: missing Wasm test runner: $runner" >&2
    exit 1
  fi
  echo "--- $1 ---"
  local command=(wasmkit run --stack-size 8388608 --dir /tmp --dir "$root")
  if [[ "$suite" == SerenaCoreTests ]]; then
    # WasmKit cannot create these fixtures. Bound the run on the host in case open blocks.
    local fixture
    fixture=$(mktemp -d /tmp/serena-wasi.XXXXXX)
    trap 'rm -rf "$fixture"' EXIT
    mkfifo "$fixture/fifo"
    printf original > "$fixture/serena-hardlink-original"
    ln "$fixture/serena-hardlink-original" "$fixture/serena-hardlink-destination"
    command=(timeout 600 "${command[@]}" --env "SERENA_WASI_TEST_FIFO=$fixture/fifo"
      --env "SERENA_WASI_TEST_DIR=$fixture")
  fi
  command+=("$runner" -- --testing-library swift-testing)
  if [[ "$1" == *:* ]]; then
    command+=(--filter "${1#*:}")
  fi
  "${command[@]}"
)

if [[ "$#" -eq 0 ]]; then
  echo "==> Checking unsupported shader export leaves source and sidecar untouched"
  check_shader_export
fi

echo "==> Running ${#suites[@]} Swift Testing suites under wasmkit ($sdk)"
for suite in "${suites[@]}"; do
  run_suite "$suite"
done

echo "==> All ${#suites[@]} Wasm test suites passed on $sdk"
