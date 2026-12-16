# codecho-releases

Codecho 三端（**Pocket**、**Desktop**、**Worker**）统一发布仓库。采用「**Release 放不可变安装包 + `main` 分支放独立 `latest-*.json` 静态直链**」机制：三端完全独立发版、互不覆盖，客户端检查更新不走 GitHub API 限额。

## 1. 仓库结构

```text
codecho-releases/
├── README.md
├── .gitignore
├── latest-pocket.json           # Pocket (iOS) 最新正式版清单（首次发版后生成）
├── latest-desktop.json          # Desktop (macOS) 最新正式版清单（首次发版后生成）
├── latest-worker.json           # Worker (CLI/Daemon) 最新正式版清单（首次发版后生成）
├── schemas/
│   └── latest.schema.json       # 三端统一清单 JSON Schema
└── scripts/
    ├── release.sh               # 三端一键构建、打包、建 Release 与推送清单脚本
    └── generate_manifest.py     # 清单生成与 Schema 校验工具
```

## 2. 静态直链约定（零 API 限额）

各端客户端直接请求对应 Raw 直链读取最新正式版元数据（与二进制同仓、彼此完全隔离）：

- **Pocket (iOS)**：`https://raw.githubusercontent.com/zl875136491/codecho-releases/main/latest-pocket.json`
- **Desktop (macOS)**：`https://raw.githubusercontent.com/zl875136491/codecho-releases/main/latest-desktop.json`
- **Worker (CLI / Daemon)**：`https://raw.githubusercontent.com/zl875136491/codecho-releases/main/latest-worker.json`

对应 GitHub Release Tag 与产物命名：

| 端 | Tag 格式 | Release 附件 |
| --- | --- | --- |
| `pocket` | `pocket-v<version>` | `Codecho-Pocket-v<version>-iOS-unsigned.ipa` + `checksums.txt` |
| `desktop` | `desktop-v<version>` | `Codecho-Desktop-v<version>-macOS-arm64.zip` + `checksums.txt`（仅 Apple Silicon） |
| `worker` | `worker-v<version>` | `codecho_v<version>_{darwin_arm64,linux_arm64,linux_amd64}.tar.gz` + `checksums.txt` |

## 3. `latest-<target>.json` 结构

完整校验约束见 [latest.schema.json](schemas/latest.schema.json)，示例结构：

```json
{
  "schema_version": 1,
  "target": "worker",
  "channel": "stable",
  "version": "0.1.0",
  "tag": "worker-v0.1.0",
  "source_commit": "b9b1582",
  "published_at": "2026-11-27T18:10:00+08:00",
  "release_url": "https://github.com/zl875136491/codecho-releases/releases/tag/worker-v0.1.0",
  "changelog": "本次更新说明",
  "notes": [
    "本次更新说明"
  ],
  "checksums_url": "https://github.com/zl875136491/codecho-releases/releases/download/worker-v0.1.0/checksums.txt",
  "assets": [
    {
      "name": "codecho_v0.1.0_darwin_arm64.tar.gz",
      "platform": "darwin/arm64",
      "os": "darwin",
      "arch": "arm64",
      "kind": "tar.gz",
      "size": 12345678,
      "sha256": "0123456789abcdef...",
      "url": "https://github.com/zl875136491/codecho-releases/releases/download/worker-v0.1.0/codecho_v0.1.0_darwin_arm64.tar.gz"
    }
  ]
}
```

## 4. 一键发布用法

确保本机 `gh` 已登录（当前已认证 `zl875136491`）。在仓库根目录执行：

```bash
# 仅发布变更的一端（例如 Worker 0.1.0）
./scripts/release.sh worker --version 0.1.0 --notes "修复热接力与 MCP 同步"

# 仅发布 Desktop（可选指定版本与 build 号，默认读取 Xcode 工程版本）
./scripts/release.sh desktop --version 0.1.0 --build 1

# 仅发布 Pocket（自动从 CHANGELOG 文件读取更新说明）
./scripts/release.sh pocket --version 0.1.0 --notes-file ./CHANGELOG.md

# 三端齐发
./scripts/release.sh all --version 0.2.0 --notes "v0.2.0 三端同步发布"

# 发布测试版（打 Pre-release，默认不覆盖正式版的 latest-*.json）
./scripts/release.sh pocket --version 0.2.0-rc.1 --prerelease

# 仅本地构建、打包并生成 dist/ 产物与清单（不创建 Release、不 push）
./scripts/release.sh worker --version 0.1.0 --local-only

# 仅做前置检查与参数预览（不编译、不上传）
./scripts/release.sh all --version 0.1.0 --dry-run
```

> 发布顺序保护：脚本会**先**通过 `gh release create` 上传安装包与 `checksums.txt`，确认 Release 创建成功后，**再**提交并推送 `latest-<target>.json` 到 `main`，避免出现清单已更新但下载链接 404 的窗口。
