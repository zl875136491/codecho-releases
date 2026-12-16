#!/usr/bin/env bash
# ==============================================================================
# Codecho Releases Unified Publisher (Scheme C)
#
# 职责:
#   1. 为 pocket / desktop / worker 构建与打包不可变发布产物
#   2. 生成 checksums.txt 与 latest-<target>.json（并校验 Schema）
#   3. 通过 gh release create 创建按端独立的 GitHub Release 并上传附件
#   4. Release 成功后提交并推送 latest-<target>.json 到 main 分支
#
# 用法:
#   ./scripts/release.sh <pocket|desktop|worker|all> [options]
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELEASE_REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DEFAULT_WORKSPACE_ROOT="$(cd "$RELEASE_REPO_DIR/../.." && pwd)"

WORKSPACE_ROOT="${CODECHO_WORKSPACE_ROOT:-$DEFAULT_WORKSPACE_ROOT}"
if [[ -d "$WORKSPACE_ROOT/repos" ]]; then
  DEFAULT_SOURCE_ROOT="$WORKSPACE_ROOT/repos"
else
  DEFAULT_SOURCE_ROOT="$WORKSPACE_ROOT/source_code"
fi
POCKET_DIR="${CODECHO_POCKET_DIR:-$DEFAULT_SOURCE_ROOT/codecho-pocket}"
DESKTOP_DIR="${CODECHO_DESKTOP_DIR:-$DEFAULT_SOURCE_ROOT/codecho-desktop}"
WORKER_DIR="${CODECHO_WORKER_DIR:-$DEFAULT_SOURCE_ROOT/codecho-worker}"
ARTIFACTS_DIR="${CODECHO_ARTIFACTS_DIR:-$WORKSPACE_ROOT/artifacts}"

REPO="${CODECHO_RELEASES_REPO:-zl875136491/codecho-releases}"
MAIN_BRANCH="${CODECHO_RELEASES_BRANCH:-main}"
DESKTOP_ARCH="${CODECHO_DESKTOP_ARCH:-arm64}"
WORKER_PLATFORMS="${CODECHO_WORKER_PLATFORMS:-darwin/arm64,linux/arm64,linux/amd64}"

TARGET=""
VERSION_ARG=""
BUILD_ARG=""
NOTES_ARG=""
NOTES_FILE_ARG=""
SKIP_BUILD=0
SYNC_ARTIFACTS=1
PRERELEASE=0
DRAFT=0
UPDATE_LATEST=0
ALLOW_DEV_VERSION=0
LOCAL_ONLY=0
DRY_RUN=0

GO_BIN=""

log_info()    { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
log_success() { printf '\033[1;32m[OK]\033[0m %s\n' "$*"; }
log_warn()    { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
log_error()   { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; }

show_help() {
  cat <<EOF
用法: $0 <pocket|desktop|worker|all> [选项]

目标 (必填):
  pocket                  构建并发布 iOS Pocket (.ipa) 与 latest-pocket.json
  desktop                 构建并发布 macOS Codecho.app (.zip) 与 latest-desktop.json
  worker                  交叉编译并发布 codecho CLI/Daemon (.tar.gz) 与 latest-worker.json
  all                     依次发布 pocket、desktop、worker

选项:
  -v, --version <ver>     指定发布版本号（如 0.2.0 或 v0.2.0）；省略时尝试从源码读取
  -b, --build <num>       指定 iOS/macOS Build 号（CURRENT_PROJECT_VERSION）
  -n, --notes <text>      直接传入更新日志文本
  -F, --notes-file <path> 从文件读取更新日志
      --platforms <csv>   指定 worker 目标平台（默认: ${WORKER_PLATFORMS}）
      --repo <owner/repo> 指定 GitHub 仓库（默认: ${REPO}）
      --branch <name>     指定提交 latest-*.json 的分支（默认: ${MAIN_BRANCH}）
      --skip-build        跳过编译，直接打包复用已有构建产物
      --no-sync-artifacts 不回写产物到工作区 artifacts/ 目录
      --prerelease        标记为 GitHub Pre-release（默认不更新 main 的 latest-*.json）
      --draft             创建 GitHub Draft Release（不更新 main 的 latest-*.json）
      --update-latest     配合 --prerelease 使用，强制同时更新 latest-*.json
      --allow-dev-version 允许 worker 使用带 -dev 后缀的版本号发布正式版
      --local-only        仅在本地构建、打包并生成 checksums.txt 与 latest-*.json（不发 Release、不 push）
      --dry-run           仅执行前置校验并打印执行计划与参数，不做实际构建与发布
  -h, --help              显示此帮助信息

环境变量覆盖:
  CODECHO_WORKSPACE_ROOT / CODECHO_{POCKET,DESKTOP,WORKER}_DIR / CODECHO_ARTIFACTS_DIR
  CODECHO_RELEASES_REPO / CODECHO_RELEASES_BRANCH / CODECHO_WORKER_PLATFORMS
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      pocket|desktop|worker|all)
        if [[ -n "$TARGET" ]]; then
          log_error "只能指定一个发布目标，已存在: $TARGET"
          exit 1
        fi
        TARGET="$1"
        shift
        ;;
      -v|--version)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        VERSION_ARG="${2#v}"
        shift 2
        ;;
      -b|--build)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        BUILD_ARG="$2"
        shift 2
        ;;
      -n|--notes)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        NOTES_ARG="$2"
        shift 2
        ;;
      -F|--notes-file)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        NOTES_FILE_ARG="$2"
        shift 2
        ;;
      --platforms)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        WORKER_PLATFORMS="$2"
        shift 2
        ;;
      --repo)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        REPO="$2"
        shift 2
        ;;
      --branch)
        [[ $# -ge 2 ]] || { log_error "$1 需要参数"; exit 1; }
        MAIN_BRANCH="$2"
        shift 2
        ;;
      --skip-build)
        SKIP_BUILD=1
        shift
        ;;
      --no-sync-artifacts)
        SYNC_ARTIFACTS=0
        shift
        ;;
      --prerelease)
        PRERELEASE=1
        shift
        ;;
      --draft)
        DRAFT=1
        shift
        ;;
      --update-latest)
        UPDATE_LATEST=1
        shift
        ;;
      --allow-dev-version)
        ALLOW_DEV_VERSION=1
        shift
        ;;
      --local-only)
        LOCAL_ONLY=1
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
        show_help
        exit 0
        ;;
      *)
        log_error "未知参数: $1"
        show_help >&2
        exit 1
        ;;
    esac
  done

  if [[ -z "$TARGET" ]]; then
    log_error "请指定发布目标: pocket | desktop | worker | all"
    show_help >&2
    exit 1
  fi

  if [[ -n "$NOTES_ARG" && -n "$NOTES_FILE_ARG" ]]; then
    log_error "--notes 与 --notes-file 不能同时指定"
    exit 1
  fi

  if [[ -n "$NOTES_FILE_ARG" && ! -f "$NOTES_FILE_ARG" ]]; then
    log_error "指定的更新日志文件不存在: $NOTES_FILE_ARG"
    exit 1
  fi
}

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log_error "缺少必要命令: $cmd"
    exit 1
  fi
}

resolve_go_bin() {
  if [[ -n "$GO_BIN" ]]; then
    return 0
  fi
  if command -v go >/dev/null 2>&1; then
    GO_BIN="$(command -v go)"
  elif [[ -x "/opt/homebrew/bin/go" ]]; then
    GO_BIN="/opt/homebrew/bin/go"
  elif [[ -x "/usr/local/bin/go" ]]; then
    GO_BIN="/usr/local/bin/go"
  else
    log_error "未找到 go 命令，请安装 Go 并加入 PATH"
    exit 1
  fi
}

resolve_developer_dir() {
  if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    return 0
  fi
  if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  elif command -v xcode-select >/dev/null 2>&1; then
    local active_dev
    active_dev="$(xcode-select -p 2>/dev/null || true)"
    if [[ -n "$active_dev" && -d "$active_dev" ]]; then
      export DEVELOPER_DIR="$active_dev"
    fi
  fi
}

read_pbxproj_setting() {
  local pbxproj="$1"
  local key="$2"
  awk -v k="$key" '
    $0 ~ ("^[[:space:]]*" k "[[:space:]]*=") {
      val = $0
      sub(/^[^=]*=[[:space:]]*/, "", val)
      sub(/;[[:space:]]*$/, "", val)
      gsub(/^"|"/, "", val)
      print val
      exit
    }
  ' "$pbxproj"
}

read_worker_version() {
  local vfile="$WORKER_DIR/internal/version/version.go"
  if [[ ! -f "$vfile" ]]; then
    return 1
  fi
  awk -F'"' '/^[[:space:]]*Version[[:space:]]*=/{print $2; exit}' "$vfile"
}

target_source_dir() {
  case "$1" in
    pocket)  printf '%s\n' "$POCKET_DIR" ;;
    desktop) printf '%s\n' "$DESKTOP_DIR" ;;
    worker)  printf '%s\n' "$WORKER_DIR" ;;
    *)       log_error "未知目标: $1"; exit 1 ;;
  esac
}

resolve_target_version() {
  local target="$1"
  local version="$VERSION_ARG"

  if [[ -z "$version" ]]; then
    case "$target" in
      pocket)
        if [[ "$SKIP_BUILD" -eq 1 ]]; then
          local existing_ipa=""
          if [[ -f "$POCKET_DIR/build/Pocket.ipa" ]]; then
            existing_ipa="$POCKET_DIR/build/Pocket.ipa"
          elif [[ -f "$ARTIFACTS_DIR/Pocket.ipa" ]]; then
            existing_ipa="$ARTIFACTS_DIR/Pocket.ipa"
          fi
          if [[ -n "$existing_ipa" ]]; then
            version="$(unzip -p "$existing_ipa" 'Payload/Pocket.app/Info.plist' 2>/dev/null | plutil -extract CFBundleShortVersionString raw -o - - 2>/dev/null || true)"
          fi
        fi
        if [[ -z "$version" ]]; then
          version="$(read_pbxproj_setting "$POCKET_DIR/Pocket.xcodeproj/project.pbxproj" "MARKETING_VERSION")"
        fi
        ;;
      desktop)
        if [[ "$SKIP_BUILD" -eq 1 ]]; then
          local existing_app=""
          if [[ -d "$DESKTOP_DIR/build/Codecho.app" ]]; then
            existing_app="$DESKTOP_DIR/build/Codecho.app"
          elif [[ -d "$ARTIFACTS_DIR/Codecho.app" ]]; then
            existing_app="$ARTIFACTS_DIR/Codecho.app"
          fi
          if [[ -n "$existing_app" ]]; then
            version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$existing_app/Contents/Info.plist" 2>/dev/null || true)"
          fi
        fi
        if [[ -z "$version" ]]; then
          version="$(read_pbxproj_setting "$DESKTOP_DIR/CodechoDesktop.xcodeproj/project.pbxproj" "MARKETING_VERSION")"
        fi
        ;;
      worker)
        version="$(read_worker_version || true)"
        ;;
    esac
  fi

  version="${version#v}"
  if [[ -z "$version" ]]; then
    log_error "无法确定 $target 的版本号，请通过 --version <ver> 显式指定"
    exit 1
  fi

  if [[ "$target" = "worker" && "$version" == *-dev && "$PRERELEASE" -eq 0 && "$ALLOW_DEV_VERSION" -eq 0 ]]; then
    log_error "worker 当前默认版本为 '$version'（带 -dev 后缀），发布正式版请显式传入 --version <x.y.z>（或加 --prerelease / --allow-dev-version）"
    exit 1
  fi

  printf '%s\n' "$version"
}

resolve_target_build() {
  local target="$1"
  local build_num="$BUILD_ARG"

  if [[ -n "$build_num" ]]; then
    printf '%s\n' "$build_num"
    return 0
  fi

  case "$target" in
    pocket)
      read_pbxproj_setting "$POCKET_DIR/Pocket.xcodeproj/project.pbxproj" "CURRENT_PROJECT_VERSION"
      ;;
    desktop)
      read_pbxproj_setting "$DESKTOP_DIR/CodechoDesktop.xcodeproj/project.pbxproj" "CURRENT_PROJECT_VERSION"
      ;;
    worker)
      printf ''
      ;;
  esac
}

resolve_release_notes() {
  local target="$1"
  local version="$2"
  local src_dir="$3"
  local out_file="$4"

  if [[ -n "$NOTES_FILE_ARG" ]]; then
    cp -f "$NOTES_FILE_ARG" "$out_file"
    return 0
  fi

  if [[ -n "$NOTES_ARG" ]]; then
    printf '%s\n' "$NOTES_ARG" > "$out_file"
    return 0
  fi

  local commit_short
  commit_short="$(git -C "$src_dir" rev-parse --short HEAD 2>/dev/null || echo 'unknown')"
  {
    printf 'Codecho %s v%s (source `%s`)\n\n' "$target" "$version" "$commit_short"
    if git -C "$src_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      printf 'Recent commits:\n'
      git -C "$src_dir" log -n 8 --pretty=format:'- %s (%h)'
      printf '\n'
    fi
  } > "$out_file"
}

should_update_latest_manifest() {
  if [[ "$DRAFT" -eq 1 ]]; then
    return 1
  fi
  if [[ "$PRERELEASE" -eq 1 && "$UPDATE_LATEST" -eq 0 ]]; then
    return 1
  fi
  return 0
}

check_tag_available() {
  local tag="$1"
  if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
    log_error "GitHub Release tag '$tag' 在 $REPO 中已存在！请提升版本号或先处理旧 Release。"
    exit 1
  fi
  if git -C "$RELEASE_REPO_DIR" ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null 2>&1; then
    log_error "远端 Git tag '$tag' 在 origin 中已存在！"
    exit 1
  fi
}

preflight_checks() {
  local targets=("$@")
  require_cmd python3
  require_cmd git
  require_cmd shasum

  for t in "${targets[@]}"; do
    local src_dir
    src_dir="$(target_source_dir "$t")"
    if [[ ! -d "$src_dir" ]]; then
      log_error "源码目录不存在: $src_dir"
      exit 1
    fi
    case "$t" in
      pocket|desktop)
        if [[ "$SKIP_BUILD" -eq 0 ]]; then
          require_cmd xcodebuild
          resolve_developer_dir
        fi
        require_cmd ditto
        if [[ "$t" = "pocket" ]]; then
          require_cmd zip
          require_cmd unzip
          require_cmd plutil
        else
          require_cmd codesign
          require_cmd xattr
        fi
        ;;
      worker)
        if [[ "$SKIP_BUILD" -eq 0 ]]; then
          resolve_go_bin
        fi
        require_cmd tar
        ;;
    esac
  done

  if [[ "$DRY_RUN" -eq 0 && "$LOCAL_ONLY" -eq 0 ]]; then
    require_cmd gh
    if ! gh auth status >/dev/null 2>&1; then
      log_error "gh 未登录或认证失效，请先执行 gh auth login"
      exit 1
    fi

    local current_branch
    current_branch="$(git -C "$RELEASE_REPO_DIR" rev-parse --abbrev-ref HEAD)"
    if [[ "$current_branch" != "$MAIN_BRANCH" ]]; then
      log_error "当前分支为 '$current_branch'，请先切换到 '$MAIN_BRANCH' 再发布"
      exit 1
    fi

    # 检查是否存在未提交变更（dist/ 已被 .gitignore 忽略）
    local dirty_other
    dirty_other="$(git -C "$RELEASE_REPO_DIR" status --porcelain)"
    if [[ -n "$dirty_other" ]]; then
      log_error "codecho-releases 工作区存在未提交变更，请先提交或清理后再执行发布:"
      printf '%s\n' "$dirty_other" >&2
      exit 1
    fi

    log_info "正在同步远端 $MAIN_BRANCH 状态..."
    git -C "$RELEASE_REPO_DIR" fetch origin "$MAIN_BRANCH" --tags >/dev/null 2>&1 || true
    if git -C "$RELEASE_REPO_DIR" show-ref --verify --quiet "refs/remotes/origin/$MAIN_BRANCH"; then
      local ahead behind
      read -r behind ahead < <(git -C "$RELEASE_REPO_DIR" rev-list --left-right --count "origin/$MAIN_BRANCH...HEAD")
      if [[ "$behind" -gt 0 && "$ahead" -gt 0 ]]; then
        log_error "本地 $MAIN_BRANCH 与 origin/$MAIN_BRANCH 已分叉（behind=${behind}, ahead=${ahead}），请先手动合并后再发布"
        exit 1
      elif [[ "$behind" -gt 0 ]]; then
        log_info "本地 $MAIN_BRANCH 落后远端 $behind 个提交，正在 fast-forward..."
        git -C "$RELEASE_REPO_DIR" merge --ff-only "origin/$MAIN_BRANCH"
      fi
    fi

    for t in "${targets[@]}"; do
      local ver tag
      ver="$(resolve_target_version "$t")"
      tag="${t}-v${ver}"
      check_tag_available "$tag"
    done
  fi
}

run_xcodebuild_release() {
  local project_dir="$1"
  local project_file="$2"
  local scheme="$3"
  local destination="$4"
  local derived="$5"
  local version="$6"
  local build_num="$7"
  local label="$8"

  local log_file
  log_file="$(mktemp "${TMPDIR:-/tmp}/release_${label}_XXXXXX.log")"
  rm -rf "$derived"

  local xc_args=(
    -project "$project_file"
    -scheme "$scheme"
    -configuration Release
    -destination "$destination"
    -derivedDataPath "$derived"
    CODE_SIGNING_ALLOWED=NO
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGN_IDENTITY=""
  )
  if [[ "$label" = "codecho-desktop" ]]; then
    xc_args+=("ARCHS=$DESKTOP_ARCH")
  fi
  if [[ -n "$VERSION_ARG" ]]; then
    xc_args+=("MARKETING_VERSION=$version")
  fi
  if [[ -n "$build_num" ]]; then
    xc_args+=("CURRENT_PROJECT_VERSION=$build_num")
  fi

  log_info "正在编译 $label (Release, $destination)..."
  if ! (cd "$project_dir" && xcodebuild "${xc_args[@]}" build >"$log_file" 2>&1); then
    log_error "$label 编译失败！日志: $log_file"
    grep -E "(: error:|fatal error:)" "$log_file" | head -n 25 >&2 || true
    tail -n 15 "$log_file" >&2
    exit 1
  fi
  rm -f "$log_file"
}

build_pocket_package() {
  local version="$1"
  local build_num="$2"
  local stage_dir="$3"
  local out_ipa="$stage_dir/Codecho-Pocket-v${version}-iOS-unsigned.ipa"
  local generated_ipa=""

  if [[ "$SKIP_BUILD" -eq 0 ]]; then
    local derived="${TMPDIR:-/tmp}/codecho-releases-pocket-ipa"
    run_xcodebuild_release "$POCKET_DIR" "$POCKET_DIR/Pocket.xcodeproj" "Pocket" "generic/platform=iOS" "$derived" "$version" "$build_num" "codecho-pocket"

    local built_app
    built_app="$(find "$derived/Build/Products" -maxdepth 3 -name 'Pocket.app' -type d | head -n 1)"
    if [[ -z "$built_app" || ! -d "$built_app" ]]; then
      log_error "未找到编译产物 Pocket.app"
      exit 1
    fi

    local payload_stage
    payload_stage="$(mktemp -d "${TMPDIR:-/tmp}/pocket_payload_XXXXXX")"
    mkdir -p "$payload_stage/Payload"
    cp -R "$built_app" "$payload_stage/Payload/"
    (cd "$payload_stage" && zip -qry "$out_ipa" Payload)
    rm -rf "$payload_stage"
    generated_ipa="$out_ipa"
  else
    if [[ -f "$POCKET_DIR/build/Pocket.ipa" ]]; then
      generated_ipa="$POCKET_DIR/build/Pocket.ipa"
    elif [[ -f "$ARTIFACTS_DIR/Pocket.ipa" ]]; then
      generated_ipa="$ARTIFACTS_DIR/Pocket.ipa"
    else
      log_error "--skip-build 模式下未找到 Pocket.ipa（已检查 ${POCKET_DIR}/build 与 ${ARTIFACTS_DIR}）"
      exit 1
    fi
    log_info "复用已有 Pocket.ipa: $generated_ipa"
    cp -f "$generated_ipa" "$out_ipa"
  fi

  if [[ "$SYNC_ARTIFACTS" -eq 1 && ( -d "$WORKSPACE_ROOT/repos" || -d "$WORKSPACE_ROOT/source_code" ) ]]; then
    mkdir -p "$ARTIFACTS_DIR"
    cp -f "$out_ipa" "$ARTIFACTS_DIR/Pocket.ipa"
  fi

  RESOLVED_VERSION="$(unzip -p "$out_ipa" 'Payload/Pocket.app/Info.plist' | plutil -extract CFBundleShortVersionString raw -o - - 2>/dev/null || printf '%s' "$version")"
  RESOLVED_BUILD="$(unzip -p "$out_ipa" 'Payload/Pocket.app/Info.plist' | plutil -extract CFBundleVersion raw -o - - 2>/dev/null || printf '%s' "$build_num")"
  ASSET_SPECS=("$out_ipa|ios|ios|arm64|ipa")
  ASSET_FILES=("$out_ipa")
}

build_desktop_package() {
  local version="$1"
  local build_num="$2"
  local stage_dir="$3"
  local out_zip="$stage_dir/Codecho-Desktop-v${version}-macOS-${DESKTOP_ARCH}.zip"
  local src_app=""

  if [[ "$SKIP_BUILD" -eq 0 ]]; then
    local derived="${TMPDIR:-/tmp}/codecho-releases-desktop-app"
    run_xcodebuild_release "$DESKTOP_DIR" "$DESKTOP_DIR/CodechoDesktop.xcodeproj" "CodechoDesktop" "platform=macOS" "$derived" "$version" "$build_num" "codecho-desktop"

    src_app="$(find "$derived/Build/Products/Release" -maxdepth 2 -name 'Codecho.app' -type d | head -n 1)"
    if [[ -z "$src_app" || ! -d "$src_app" ]]; then
      log_error "未找到编译产物 Codecho.app"
      exit 1
    fi
  else
    if [[ -d "$DESKTOP_DIR/build/Codecho.app" ]]; then
      src_app="$DESKTOP_DIR/build/Codecho.app"
    elif [[ -d "$ARTIFACTS_DIR/Codecho.app" ]]; then
      src_app="$ARTIFACTS_DIR/Codecho.app"
    else
      log_error "--skip-build 模式下未找到 Codecho.app（已检查 ${DESKTOP_DIR}/build 与 ${ARTIFACTS_DIR}）"
      exit 1
    fi
    log_info "复用已有 Codecho.app: $src_app"
  fi

  local app_stage
  app_stage="$(mktemp -d "${TMPDIR:-/tmp}/desktop_app_stage_XXXXXX")"
  local staged_app="$app_stage/Codecho.app"
  ditto "$src_app" "$staged_app"
  xattr -cr "$staged_app" >/dev/null 2>&1 || true
  codesign --force --deep --sign - "$staged_app" >/dev/null 2>&1 || log_warn "ad-hoc 重签名未成功，保留原签名"

  if [[ "$SYNC_ARTIFACTS" -eq 1 && ( -d "$WORKSPACE_ROOT/repos" || -d "$WORKSPACE_ROOT/source_code" ) ]]; then
    mkdir -p "$ARTIFACTS_DIR"
    rm -rf "$ARTIFACTS_DIR/Codecho.app"
    ditto "$staged_app" "$ARTIFACTS_DIR/Codecho.app"
  fi

  ditto -c -k --keepParent "$staged_app" "$out_zip"
  RESOLVED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$staged_app/Contents/Info.plist" 2>/dev/null || printf '%s' "$version")"
  RESOLVED_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$staged_app/Contents/Info.plist" 2>/dev/null || printf '%s' "$build_num")"
  rm -rf "$app_stage"

  ASSET_SPECS=("$out_zip|macos/${DESKTOP_ARCH}|darwin|${DESKTOP_ARCH}|app.zip")
  ASSET_FILES=("$out_zip")
}

build_worker_packages() {
  local version="$1"
  local commit="$2"
  local stage_dir="$3"

  local host_os host_arch
  host_os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  host_arch="$(uname -m)"
  case "$host_arch" in
    x86_64) host_arch="amd64" ;;
    arm64|aarch64) host_arch="arm64" ;;
  esac

  ASSET_SPECS=()
  ASSET_FILES=()

  IFS=',' read -ra platforms <<< "$WORKER_PLATFORMS"
  if [[ "${#platforms[@]}" -eq 0 ]]; then
    log_error "WORKER_PLATFORMS 不能为空"
    exit 1
  fi

  for platform in "${platforms[@]}"; do
    platform="$(printf '%s' "$platform" | tr -d '[:space:]')"
    local goos="${platform%/*}"
    local goarch="${platform#*/}"
    if [[ -z "$goos" || -z "$goarch" || "$goos" = "$platform" ]]; then
      log_error "非法的平台格式: ${platform}（应为 os/arch，如 darwin/arm64）"
      exit 1
    fi

    local pkg_name="codecho_v${version}_${goos}_${goarch}"
    local out_tgz="$stage_dir/${pkg_name}.tar.gz"

    if [[ "$SKIP_BUILD" -eq 0 ]]; then
      local tmp_pkg_root
      tmp_pkg_root="$(mktemp -d "${TMPDIR:-/tmp}/worker_pkg_XXXXXX")"
      local pkg_dir="$tmp_pkg_root/$pkg_name"
      mkdir -p "$pkg_dir"

      log_info "正在编译 codecho-worker ($goos/$goarch)..."
      (
        cd "$WORKER_DIR"
        CGO_ENABLED=0 GOOS="$goos" GOARCH="$goarch" "$GO_BIN" build -trimpath \
          -ldflags="-s -w -X github.com/zl875136491/codecho-worker/internal/version.Version=$version -X github.com/zl875136491/codecho-worker/internal/version.Commit=$commit" \
          -o "$pkg_dir/codecho" ./cmd/codecho
      )
      if [[ -f "$WORKER_DIR/LICENSE" ]]; then
        cp -f "$WORKER_DIR/LICENSE" "$pkg_dir/LICENSE"
      fi

      if [[ "$SYNC_ARTIFACTS" -eq 1 && "$goos" = "$host_os" && "$goarch" = "$host_arch" && ( -d "$WORKSPACE_ROOT/repos" || -d "$WORKSPACE_ROOT/source_code" ) ]]; then
        mkdir -p "$ARTIFACTS_DIR"
        cp -f "$pkg_dir/codecho" "$ARTIFACTS_DIR/codecho"
      fi

      COPYFILE_DISABLE=1 tar -czf "$out_tgz" -C "$tmp_pkg_root" "$pkg_name"
      rm -rf "$tmp_pkg_root"
    else
      local existing_tgz="$WORKER_DIR/dist/${pkg_name}.tar.gz"
      if [[ ! -f "$existing_tgz" ]]; then
        log_error "--skip-build 模式下未找到 $existing_tgz"
        exit 1
      fi
      log_info "复用已有 worker 压缩包: $existing_tgz"
      cp -f "$existing_tgz" "$out_tgz"
    fi

    ASSET_SPECS+=("$out_tgz|${goos}/${goarch}|${goos}|${goarch}|tar.gz")
    ASSET_FILES+=("$out_tgz")
  done

  RESOLVED_VERSION="$version"
  RESOLVED_BUILD=""
}

run_target_release() {
  local target="$1"
  local src_dir version build_num tag commit channel
  src_dir="$(target_source_dir "$target")"
  version="$(resolve_target_version "$target")"
  build_num="$(resolve_target_build "$target")"
  tag="${target}-v${version}"
  commit="$(git -C "$src_dir" rev-parse --short HEAD 2>/dev/null || echo 'unknown')"
  channel="stable"
  if [[ "$PRERELEASE" -eq 1 ]]; then
    channel="prerelease"
  fi

  local stage_dir="$RELEASE_REPO_DIR/dist/$target/$tag"
  local notes_file="$stage_dir/release-notes.md"
  local staged_manifest="$stage_dir/latest-${target}.json"
  local checksums_file="$stage_dir/checksums.txt"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log_info "[DRY-RUN] 目标=$target | 版本=v$version${build_num:+ (build $build_num)} | Tag=$tag | Channel=$channel | Source=$src_dir ($commit)"
    if [[ "$target" = "worker" ]]; then
      log_info "[DRY-RUN] Worker 平台: $WORKER_PLATFORMS"
    fi
    if should_update_latest_manifest; then
      log_info "[DRY-RUN] 将更新 $MAIN_BRANCH 分支的 latest-${target}.json"
    else
      log_info "[DRY-RUN] 根据 --draft/--prerelease 设置，本次跳过更新 latest-${target}.json"
    fi
    return 0
  fi

  rm -rf "$stage_dir"
  mkdir -p "$stage_dir"
  resolve_release_notes "$target" "$version" "$src_dir" "$notes_file"

  ASSET_SPECS=()
  ASSET_FILES=()
  RESOLVED_VERSION="$version"
  RESOLVED_BUILD="$build_num"

  case "$target" in
    pocket)  build_pocket_package "$version" "$build_num" "$stage_dir" ;;
    desktop) build_desktop_package "$version" "$build_num" "$stage_dir" ;;
    worker)  build_worker_packages "$version" "$commit" "$stage_dir" ;;
  esac

  if [[ "$RESOLVED_VERSION" != "$version" ]]; then
    if [[ "$SKIP_BUILD" -eq 1 && -n "$VERSION_ARG" ]]; then
      log_error "--skip-build 复用产物实际版本为 '$RESOLVED_VERSION'，与指定的 --version '$version' 不一致；请去掉 --skip-build 重新编译或改用 --version $RESOLVED_VERSION"
      exit 1
    fi
    log_warn "实际产物的版本 ($RESOLVED_VERSION) 与读取版本 ($version) 不同，已按产物实际版本同步写入清单"
  fi

  local gen_args=(
    --target "$target"
    --repo "$REPO"
    --channel "$channel"
    --version "$RESOLVED_VERSION"
    --tag "$tag"
    --source-commit "$commit"
    --notes-file "$notes_file"
    --output "$staged_manifest"
    --checksums-out "$checksums_file"
  )
  if [[ -n "$RESOLVED_BUILD" ]]; then
    gen_args+=(--build "$RESOLVED_BUILD")
  fi
  for spec in "${ASSET_SPECS[@]}"; do
    gen_args+=(--asset "$spec")
  done

  python3 "$SCRIPT_DIR/generate_manifest.py" "${gen_args[@]}"
  python3 "$SCRIPT_DIR/generate_manifest.py" --validate "$staged_manifest"

  if [[ "$LOCAL_ONLY" -eq 1 ]]; then
    log_success "[$target] 本地构建与清单生成完成（--local-only 已跳过远端发布）"
    log_info "  产物目录: $stage_dir"
    log_info "  清单文件: $staged_manifest"
    return 0
  fi

  local gh_args=(
    release create "$tag"
    "${ASSET_FILES[@]}"
    "$checksums_file"
    --repo "$REPO"
    --target "$MAIN_BRANCH"
    --title "Codecho ${target} v${RESOLVED_VERSION}"
    --notes-file "$notes_file"
  )
  if [[ "$PRERELEASE" -eq 1 ]]; then
    gh_args+=(--prerelease)
  fi
  if [[ "$DRAFT" -eq 1 ]]; then
    gh_args+=(--draft)
  fi

  log_info "正在创建 GitHub Release ($tag) 并上传 ${#ASSET_FILES[@]} 个产物 + checksums.txt..."
  gh "${gh_args[@]}"
  log_success "GitHub Release 已创建: https://github.com/$REPO/releases/tag/$tag"

  if should_update_latest_manifest; then
    local root_manifest="$RELEASE_REPO_DIR/latest-${target}.json"
    cp -f "$staged_manifest" "$root_manifest"
    git -C "$RELEASE_REPO_DIR" add "latest-${target}.json"
    if ! git -C "$RELEASE_REPO_DIR" diff --cached --quiet -- "latest-${target}.json"; then
      git -C "$RELEASE_REPO_DIR" commit -m "chore(release): publish ${target} v${RESOLVED_VERSION} (${tag})" -- "latest-${target}.json"
      git -C "$RELEASE_REPO_DIR" push origin "$MAIN_BRANCH"
      log_success "已更新并推送 latest-${target}.json -> https://raw.githubusercontent.com/$REPO/$MAIN_BRANCH/latest-${target}.json"
    else
      log_info "latest-${target}.json 内容无变化，无需提交"
    fi
  else
    log_info "本次为 draft 或未指定 --update-latest 的 prerelease，已保留现有 latest-${target}.json 不变"
  fi
}

main() {
  parse_args "$@"

  local targets=()
  if [[ "$TARGET" = "all" ]]; then
    targets=(pocket desktop worker)
  else
    targets=("$TARGET")
  fi

  preflight_checks "${targets[@]}"

  for t in "${targets[@]}"; do
    run_target_release "$t"
  done

  log_success "全部发布流程执行完成！"
}

main "$@"
