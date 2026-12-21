#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS_DIR="${ROOT_DIR}/.build/lint-tools"
BIN_DIR="${TOOLS_DIR}/bin"

SWIFTFORMAT_VERSION="0.63.1"
SWIFTLINT_VERSION="0.65.1"
OXLINT_VERSION="1.98.0"
OXFMT_VERSION="0.83.0"
TYPESCRIPT_VERSION="7.1.2"

SWIFTFORMAT_SHA256_DARWIN="385ef1a263ba28685157b98c5536b9c9105e124518f28b7ef8a2bee4b167eaeb"
SWIFTLINT_SHA256_DARWIN="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"
SWIFTFORMAT_SHA256_LINUX_X86_64="9e10090e0213378c68cedb42adc2c6461916a9c8e457cf452b5585b84096c333"
SWIFTLINT_SHA256_LINUX_X86_64="caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d"
SWIFTFORMAT_SHA256_LINUX_ARM64="5ef87b1732964b0efc08eb66fc6c2a6ad01e3de26aa7bcccbf2cfbf983fb3ead"
SWIFTLINT_SHA256_LINUX_ARM64="9ffa52f478e6d8eb485d37d14715ffac90abc81c58f3370d598bf75be05605f8"
OXLINT_SHA256_DARWIN_X86_64="43033b146465082790cefc6cd865242f4409e1b3bcd73fb72223fea3e91a7d4e"
OXLINT_SHA256_DARWIN_ARM64="4502b0981bdcb2baf3742da4a360dd27698e203b71efc40356967bbb5e9297e4"
OXLINT_SHA256_LINUX_X86_64="d2164b6549c2caf308ea755ca5aeab486fe7a0132e1bdc7f29d5f9423d1c559f"
OXLINT_SHA256_LINUX_ARM64="4698e95af76f890d10b1f0df689eec041071329cfc71520e9d4fb358ff9f88fc"
OXFMT_SHA256_DARWIN_X86_64="182849768980b02e9e544eb5dd263f465ea3cd87579345906eb3db2c7b83bb55"
OXFMT_SHA256_DARWIN_ARM64="7586663017faa8b9183e867aeaf9641294131ecca81441b9fce422df06d9d03d"
OXFMT_SHA256_LINUX_X86_64="a5c76f580e4f57e4a853af57b6d4d8a217b1be25ad1736f5887fd64b62cd7df9"
OXFMT_SHA256_LINUX_ARM64="d5b0030d10f176c8cef7ebdab6a8c872f56e2290814cf19b05fa73a2b353ffb3"
TYPESCRIPT_SHA256="872601793d27fede54afa4842ee90c697f2c7406e08481a67b78ed0e8474a79a"
TYPESCRIPT_SHA256_DARWIN_ARM64="2b7fe05be9042551561fe37c9e5e9056d2dd44682593e236246a99c45698e673"
TYPESCRIPT_SHA256_DARWIN_X64="d1765962e9176fda231636bcf6e7b42ac0db538dcf52f01c93786a6cd27a1c60"
TYPESCRIPT_SHA256_LINUX_ARM64="4a04ab4ee5df406b2de7fa09e8c32bdb6992d759cb7d646e176e19bbd8f2d7ea"
TYPESCRIPT_SHA256_LINUX_X64="aebf2043dea481bfe914e5c5243c3cd988ab3b390a412340de0f96583938e866"

log() { printf '%s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

INSTALL_SWIFTFORMAT=false
INSTALL_SWIFTLINT=false
INSTALL_OXLINT=false
INSTALL_OXFMT=false
INSTALL_TYPESCRIPT=false

if [[ "$#" -eq 0 ]]; then
  INSTALL_SWIFTFORMAT=true
  INSTALL_SWIFTLINT=true
  INSTALL_OXLINT=true
  INSTALL_OXFMT=true
  INSTALL_TYPESCRIPT=true
else
  for tool in "$@"; do
    case "$tool" in
      all)
        INSTALL_SWIFTFORMAT=true
        INSTALL_SWIFTLINT=true
        INSTALL_OXLINT=true
        INSTALL_OXFMT=true
        INSTALL_TYPESCRIPT=true
        ;;
      swiftformat)
        INSTALL_SWIFTFORMAT=true
        ;;
      swiftlint)
        INSTALL_SWIFTLINT=true
        ;;
      oxlint)
        INSTALL_OXLINT=true
        ;;
      oxfmt)
        INSTALL_OXFMT=true
        ;;
      typescript)
        INSTALL_TYPESCRIPT=true
        ;;
      *)
        fail "Unknown lint tool '${tool}'. Usage: $(basename "$0") [all|swiftformat|swiftlint|oxlint|oxfmt|typescript]..."
        ;;
    esac
  done
fi

sha256_value() {
  local path="$1"
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$path" | awk '{print $1}'
    return 0
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$path" | awk '{print $1}'
    return 0
  fi
  fail "Missing shasum/sha256sum."
}

download_file() {
  local url="$1"
  local out="$2"
  curl -fL --retry 5 --retry-connrefused --retry-delay 15 -o "$out" "$url"
}

install_zip_binary() {
  local label="$1"
  local url="$2"
  local expected_sha="$3"
  local binary_name="$4"
  local installed_name="${5:-$binary_name}"

  local tmp_zip
  tmp_zip="$(mktemp -t "${label}.XXXX")"
  local tmp_dir
  tmp_dir="$(mktemp -d -t "${label}.XXXX")"

  log "==> Downloading ${label}"
  download_file "$url" "$tmp_zip"

  local actual_sha
  actual_sha="$(sha256_value "$tmp_zip")"
  if [[ -n "$expected_sha" && "$actual_sha" != "$expected_sha" ]]; then
    rm -f "$tmp_zip"
    rm -rf "$tmp_dir"
    fail "${label} SHA256 mismatch (expected ${expected_sha}, got ${actual_sha})"
  fi

  unzip -q "$tmp_zip" -d "$tmp_dir"

  local extracted_path=""
  if [[ -f "${tmp_dir}/${binary_name}" ]]; then
    extracted_path="${tmp_dir}/${binary_name}"
  else
    extracted_path="$(find "$tmp_dir" -type f -name "$binary_name" | head -n 1 || true)"
  fi

  if [[ -z "$extracted_path" || ! -f "$extracted_path" ]]; then
    rm -f "$tmp_zip"
    rm -rf "$tmp_dir"
    fail "${label} binary '${binary_name}' not found in archive"
  fi

  install -m 0755 "$extracted_path" "${BIN_DIR}/${installed_name}"

  rm -f "$tmp_zip"
  rm -rf "$tmp_dir"
}

install_tar_binary() {
  local label="$1"
  local url="$2"
  local expected_sha="$3"
  local binary_name="$4"
  local installed_name="$5"

  local tmp_tar
  tmp_tar="$(mktemp -t "${label}.XXXX")"
  local tmp_dir
  tmp_dir="$(mktemp -d -t "${label}.XXXX")"

  log "==> Downloading ${label}"
  download_file "$url" "$tmp_tar"

  local actual_sha
  actual_sha="$(sha256_value "$tmp_tar")"
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    rm -f "$tmp_tar"
    rm -rf "$tmp_dir"
    fail "${label} SHA256 mismatch (expected ${expected_sha}, got ${actual_sha})"
  fi

  tar -xzf "$tmp_tar" -C "$tmp_dir"
  if [[ ! -f "${tmp_dir}/${binary_name}" ]]; then
    rm -f "$tmp_tar"
    rm -rf "$tmp_dir"
    fail "${label} binary '${binary_name}' not found in archive"
  fi
  install -m 0755 "${tmp_dir}/${binary_name}" "${BIN_DIR}/${installed_name}"

  rm -f "$tmp_tar"
  rm -rf "$tmp_dir"
}

install_typescript() (
  # Match the Node wrapper's package selection, including Node running under Rosetta.
  local target native_sha
  target="$(node -p 'process.platform + "-" + process.arch')"
  case "$target" in
    darwin-arm64) native_sha="$TYPESCRIPT_SHA256_DARWIN_ARM64" ;;
    darwin-x64) native_sha="$TYPESCRIPT_SHA256_DARWIN_X64" ;;
    linux-arm64) native_sha="$TYPESCRIPT_SHA256_LINUX_ARM64" ;;
    linux-x64) native_sha="$TYPESCRIPT_SHA256_LINUX_X64" ;;
    *) fail "Unsupported TypeScript platform: ${target}" ;;
  esac

  local tmp_dir
  tmp_dir="$(mktemp -d -t "typescript.XXXX")"
  trap 'rm -rf "$tmp_dir"' EXIT
  local tmp_tar="${tmp_dir}/typescript.tgz"
  local url="https://registry.npmjs.org/typescript/-/typescript-${TYPESCRIPT_VERSION}.tgz"

  log "==> Downloading TypeScript ${TYPESCRIPT_VERSION}"
  download_file "$url" "$tmp_tar"
  local actual_sha
  actual_sha="$(sha256_value "$tmp_tar")"
  if [[ "$actual_sha" != "$TYPESCRIPT_SHA256" ]]; then
    fail "TypeScript ${TYPESCRIPT_VERSION} SHA256 mismatch (expected ${TYPESCRIPT_SHA256}, got ${actual_sha})"
  fi

  tar -xzf "$tmp_tar" -C "$tmp_dir"
  local native_dir="${tmp_dir}/package/node_modules/@typescript/typescript-${target}"
  local native_url="https://registry.npmjs.org/@typescript/typescript-${target}/-/typescript-${target}-${TYPESCRIPT_VERSION}.tgz"
  download_file "$native_url" "$tmp_tar"
  actual_sha="$(sha256_value "$tmp_tar")"
  if [[ "$actual_sha" != "$native_sha" ]]; then
    fail "TypeScript ${target} SHA256 mismatch (expected ${native_sha}, got ${actual_sha})"
  fi
  mkdir -p "$native_dir"
  tar -xzf "$tmp_tar" --strip-components=1 -C "$native_dir"
  node "${tmp_dir}/package/bin/tsc" --version
  rm -rf "${TOOLS_DIR}/typescript"
  mv "${tmp_dir}/package" "${TOOLS_DIR}/typescript"
)

mkdir -p "$BIN_DIR"

swiftformat_installed() {
  [[ -x "${BIN_DIR}/swiftformat" ]] \
    && [[ "$("${BIN_DIR}/swiftformat" --version 2>/dev/null || true)" == "${SWIFTFORMAT_VERSION}" ]]
}

swiftlint_installed() {
  [[ -x "${BIN_DIR}/swiftlint" ]] \
    && [[ "$("${BIN_DIR}/swiftlint" version 2>/dev/null || true)" == "${SWIFTLINT_VERSION}" ]]
}

oxlint_installed() {
  [[ -x "${BIN_DIR}/oxlint" ]] \
    && [[ "$("${BIN_DIR}/oxlint" --version 2>/dev/null || true)" == "Version: ${OXLINT_VERSION}" ]]
}

oxfmt_installed() {
  [[ -x "${BIN_DIR}/oxfmt" ]] \
    && [[ "$("${BIN_DIR}/oxfmt" --version 2>/dev/null || true)" == "Version: ${OXFMT_VERSION}" ]]
}

typescript_installed() {
  [[ -f "${TOOLS_DIR}/typescript/bin/tsc" ]] \
    && [[ "$(node "${TOOLS_DIR}/typescript/bin/tsc" --version 2>/dev/null || true)" == "Version ${TYPESCRIPT_VERSION}" ]]
}

if { [[ "$INSTALL_SWIFTFORMAT" != true ]] || swiftformat_installed; } \
  && { [[ "$INSTALL_SWIFTLINT" != true ]] || swiftlint_installed; } \
  && { [[ "$INSTALL_OXLINT" != true ]] || oxlint_installed; } \
  && { [[ "$INSTALL_OXFMT" != true ]] || oxfmt_installed; } \
  && { [[ "$INSTALL_TYPESCRIPT" != true ]] || typescript_installed; }
then
  log "==> Requested lint tools already installed"
  exit 0
fi

OS="$(uname -s)"
ARCH="$(uname -m)"

if [[ "$INSTALL_TYPESCRIPT" == true ]] && ! typescript_installed; then
  command -v node >/dev/null 2>&1 || fail "Node.js is required to run TypeScript."
  install_typescript
fi

case "$OS" in
  Darwin)
    SWIFTFORMAT_URL="https://github.com/nicklockwood/SwiftFormat/releases/download/${SWIFTFORMAT_VERSION}/swiftformat.zip"
    SWIFTLINT_URL="https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/portable_swiftlint.zip"
    case "$ARCH" in
      x86_64)
        OXC_TARGET="x86_64-apple-darwin"
        OXLINT_SHA256="$OXLINT_SHA256_DARWIN_X86_64"
        OXFMT_SHA256="$OXFMT_SHA256_DARWIN_X86_64"
        ;;
      arm64)
        OXC_TARGET="aarch64-apple-darwin"
        OXLINT_SHA256="$OXLINT_SHA256_DARWIN_ARM64"
        OXFMT_SHA256="$OXFMT_SHA256_DARWIN_ARM64"
        ;;
      *)
        fail "Unsupported macOS arch: ${ARCH}"
        ;;
    esac

    if [[ "$INSTALL_SWIFTFORMAT" == true ]] && ! swiftformat_installed; then
      install_zip_binary "SwiftFormat ${SWIFTFORMAT_VERSION}" "$SWIFTFORMAT_URL" "$SWIFTFORMAT_SHA256_DARWIN" "swiftformat"
    fi
    if [[ "$INSTALL_SWIFTLINT" == true ]] && ! swiftlint_installed; then
      install_zip_binary "SwiftLint ${SWIFTLINT_VERSION}" "$SWIFTLINT_URL" "$SWIFTLINT_SHA256_DARWIN" "swiftlint"
    fi
    if [[ "$INSTALL_OXLINT" == true ]] && ! oxlint_installed; then
      OXLINT_URL="https://github.com/oxc-project/oxc/releases/download/oxlint_v${OXLINT_VERSION}/oxlint-${OXC_TARGET}.tar.gz"
      install_tar_binary "oxlint ${OXLINT_VERSION}" "$OXLINT_URL" "$OXLINT_SHA256" "oxlint-${OXC_TARGET}" "oxlint"
    fi
    if [[ "$INSTALL_OXFMT" == true ]] && ! oxfmt_installed; then
      OXFMT_URL="https://github.com/oxc-project/oxc/releases/download/oxfmt_v${OXFMT_VERSION}/oxfmt-${OXC_TARGET}.tar.gz"
      install_tar_binary "oxfmt ${OXFMT_VERSION}" "$OXFMT_URL" "$OXFMT_SHA256" "oxfmt-${OXC_TARGET}" "oxfmt"
    fi
    ;;
  Linux)
    case "$ARCH" in
      x86_64)
        SWIFTFORMAT_URL="https://github.com/nicklockwood/SwiftFormat/releases/download/${SWIFTFORMAT_VERSION}/swiftformat_linux.zip"
        SWIFTLINT_URL="https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/swiftlint_linux_amd64.zip"
        SWIFTFORMAT_BINARY="swiftformat_linux"
        SWIFTFORMAT_SHA256="$SWIFTFORMAT_SHA256_LINUX_X86_64"
        SWIFTLINT_SHA256="$SWIFTLINT_SHA256_LINUX_X86_64"
        OXC_TARGET="x86_64-unknown-linux-gnu"
        OXLINT_SHA256="$OXLINT_SHA256_LINUX_X86_64"
        OXFMT_SHA256="$OXFMT_SHA256_LINUX_X86_64"
        ;;
      aarch64|arm64)
        SWIFTFORMAT_URL="https://github.com/nicklockwood/SwiftFormat/releases/download/${SWIFTFORMAT_VERSION}/swiftformat_linux_aarch64.zip"
        SWIFTLINT_URL="https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/swiftlint_linux_arm64.zip"
        SWIFTFORMAT_BINARY="swiftformat_linux_aarch64"
        SWIFTFORMAT_SHA256="$SWIFTFORMAT_SHA256_LINUX_ARM64"
        SWIFTLINT_SHA256="$SWIFTLINT_SHA256_LINUX_ARM64"
        OXC_TARGET="aarch64-unknown-linux-gnu"
        OXLINT_SHA256="$OXLINT_SHA256_LINUX_ARM64"
        OXFMT_SHA256="$OXFMT_SHA256_LINUX_ARM64"
        ;;
      *)
        fail "Unsupported Linux arch: ${ARCH}"
        ;;
    esac

    if { [[ "$INSTALL_SWIFTFORMAT" == true ]] && [[ -z "$SWIFTFORMAT_SHA256" ]]; } \
      || { [[ "$INSTALL_SWIFTLINT" == true ]] && [[ -z "$SWIFTLINT_SHA256" ]]; }
    then
      log "WARN: Linux SHA256 verification not configured for ${ARCH}; installing anyway."
    fi
    if [[ "$INSTALL_SWIFTFORMAT" == true ]] && ! swiftformat_installed; then
      install_zip_binary "SwiftFormat ${SWIFTFORMAT_VERSION}" "$SWIFTFORMAT_URL" "$SWIFTFORMAT_SHA256" "$SWIFTFORMAT_BINARY" "swiftformat"
    fi
    if [[ "$INSTALL_SWIFTLINT" == true ]] && ! swiftlint_installed; then
      install_zip_binary "SwiftLint ${SWIFTLINT_VERSION}" "$SWIFTLINT_URL" "$SWIFTLINT_SHA256" "swiftlint"
    fi
    if [[ "$INSTALL_OXLINT" == true ]] && ! oxlint_installed; then
      OXLINT_URL="https://github.com/oxc-project/oxc/releases/download/oxlint_v${OXLINT_VERSION}/oxlint-${OXC_TARGET}.tar.gz"
      install_tar_binary "oxlint ${OXLINT_VERSION}" "$OXLINT_URL" "$OXLINT_SHA256" "oxlint-${OXC_TARGET}" "oxlint"
    fi
    if [[ "$INSTALL_OXFMT" == true ]] && ! oxfmt_installed; then
      OXFMT_URL="https://github.com/oxc-project/oxc/releases/download/oxfmt_v${OXFMT_VERSION}/oxfmt-${OXC_TARGET}.tar.gz"
      install_tar_binary "oxfmt ${OXFMT_VERSION}" "$OXFMT_URL" "$OXFMT_SHA256" "oxfmt-${OXC_TARGET}" "oxfmt"
    fi
    ;;
  *)
    fail "Unsupported OS: ${OS}"
    ;;
esac

log "==> Installed lint tools to ${BIN_DIR}"
if [[ "$INSTALL_SWIFTFORMAT" == true ]]; then
  "${BIN_DIR}/swiftformat" --version
fi
if [[ "$INSTALL_SWIFTLINT" == true ]]; then
  "${BIN_DIR}/swiftlint" version
fi
if [[ "$INSTALL_OXLINT" == true ]]; then
  "${BIN_DIR}/oxlint" --version
fi
if [[ "$INSTALL_OXFMT" == true ]]; then
  "${BIN_DIR}/oxfmt" --version
fi
if [[ "$INSTALL_TYPESCRIPT" == true ]]; then
  node "${TOOLS_DIR}/typescript/bin/tsc" --version
fi
