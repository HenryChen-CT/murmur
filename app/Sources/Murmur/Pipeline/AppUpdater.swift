import AppKit
import CryptoKit
import Foundation
import Observation

/// 语义化版本号（兼容两位如 "0.1" 和带前缀 "v0.2.0"）。
struct SemVer: Equatable, Comparable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let noPrefix = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
        let parts = noPrefix.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let nums = parts[0].split(separator: ".").map(String.init)
        guard nums.count >= 2, nums.count <= 3,
              let maj = Int(nums[0]), let min = Int(nums[1]), maj >= 0, min >= 0 else { return nil }
        let pat: Int
        if nums.count == 3 {
            guard let p = Int(nums[2]), p >= 0 else { return nil }
            pat = p
        } else {
            pat = 0
        }
        self.major = maj
        self.minor = min
        self.patch = pat
        self.prerelease = parts.count == 2 && !parts[1].isEmpty ? String(parts[1]) : nil
    }

    var description: String {
        let base = "\(major).\(minor).\(patch)"
        return prerelease.map { "\(base)-\($0)" } ?? base
    }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (_?, nil): return true    // 预发布版低于正式版
        case (nil, _?): return false
        case (let l?, let r?): return l.localizedStandardCompare(r) == .orderedAscending
        }
    }
}

/// 打包时写入 Murmur.app/Contents/Resources/update-manifest.json 的产物清单。
struct UpdateManifest: Codable, Equatable, Sendable {
    var version: String
    var bundleId: String
    var runtimeVersion: Int
    var pipeline: [String: String]

    enum CodingKeys: String, CodingKey {
        case version
        case bundleId = "bundle_id"
        case runtimeVersion = "runtime_version"
        case pipeline
    }
}

/// GitHub Release 附带的 update-meta.json。
struct UpdateMeta: Codable, Equatable, Sendable {
    var version: String
    var minMacos: String
    var runtimeVersion: Int
    var assetName: String
    var sha256: String
    var releaseNotesUrl: String

    enum CodingKeys: String, CodingKey {
        case version
        case minMacos = "min_macos"
        case runtimeVersion = "runtime_version"
        case assetName = "asset_name"
        case sha256
        case releaseNotesUrl = "release_notes_url"
    }
}

/// GitHub Releases API `/releases/latest` 响应子集。
struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        var name: String
        var browserDownloadUrl: URL

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadUrl = "browser_download_url"
        }
    }

    var tagName: String
    var name: String?
    var body: String?
    var htmlUrl: URL
    var assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlUrl = "html_url"
        case assets
    }
}

/// 可用的新版本信息。
struct AvailableUpdate: Equatable, Sendable {
    var version: String
    var releaseNotes: String
    var releaseUrl: URL
    var downloadUrl: URL
    var expectedSha256: String
    var minMacos: String
    var runtimeVersion: Int
}

/// 一次更新完成后的状态记录，由 helper 在替换并启动成功后写入 <MURMUR_HOME>/last-update.json。
struct PostUpdateNotice: Codable, Equatable, Sendable {
    var previousVersion: String
    var newVersion: String
    var backupPath: String
    var requiredRuntimeVersion: Int
    var sourceCheckoutDetected: Bool
}

/// 更新失败并触发回滚后的错误记录，由 helper 写入 <MURMUR_HOME>/last-update-error.json。
struct PostUpdateError: Codable, Equatable, Sendable {
    var outcome: String
    var targetVersion: String
    var previousVersion: String
    var stage: String
    var reason: String
    var timestamp: String

    enum CodingKeys: String, CodingKey {
        case outcome
        case targetVersion = "target_version"
        case previousVersion = "previous_version"
        case stage
        case reason
        case timestamp
    }
}

/// 更新前体检发现的本地改动或阻断原因。
enum LocalModification: Equatable, Sendable, Identifiable {
    case missingManifest
    case pipelineModified(String)
    case pipelineAdded(String)
    case pipelineDeleted(String)
    case customBundleId(actual: String, expected: String)
    case customSignature(detail: String)

    var id: String { summary }

    var summary: String {
        switch self {
        case .missingManifest:
            return "当前版本缺少 update-manifest.json（旧版或手工组装包），无法确认 pipeline/ 是否被改动。若当前为 0.1 早期版本，首次升级出现此提示属正常。"
        case .pipelineModified(let rel):
            return "pipeline 文件已修改：\(rel)"
        case .pipelineAdded(let rel):
            return "pipeline 新增了本地文件：\(rel)"
        case .pipelineDeleted(let rel):
            return "pipeline 缺少文件：\(rel)"
        case .customBundleId(let actual, let expected):
            return "Bundle ID 已被改为 \(actual)（官方默认为 \(expected)）。若强行更新，新版将以官方 Bundle ID 签名，更新后可能需要重新授权麦克风与屏幕录制权限。"
        case .customSignature(let detail):
            return "签名身份与默认 ad-hoc 不一致：\(detail)"
        }
    }
}

enum PreflightHardBlock: Equatable, Sendable {
    case recordingActive
    case pipelineBusy
    case notAppBundle(String)
    case directoryNotWritable(String)
    case unsupportedMacOS(required: String, current: String)

    var message: String {
        switch self {
        case .recordingActive:
            return "正在录音或封装音频，请先停止录音后再更新。"
        case .pipelineBusy:
            return "有转写、整理或声纹任务正在运行，请等待完成后再更新。"
        case .notAppBundle(let path):
            return "当前不是从 .app 包运行（\(path)），无法原地一键更新。"
        case .directoryNotWritable(let dir):
            return "没有目录写入权限（\(dir)），请手动从 GitHub Release 下载替换。"
        case .unsupportedMacOS(let required, let current):
            return "新版要求 macOS \(required) 或更高版本（当前系统为 macOS \(current)），无法更新。"
        }
    }
}

struct PreflightReport: Equatable, Sendable {
    var hardBlocks: [PreflightHardBlock]
    var modifications: [LocalModification]
    var targetAppURL: URL
    var backupURL: URL
    var currentBundleId: String

    var isHardBlocked: Bool { !hardBlocks.isEmpty }
    var hasLocalModifications: Bool { !modifications.isEmpty }
    var canUpdateDirectly: Bool { hardBlocks.isEmpty && modifications.isEmpty }
}

/// 签名检查结果（测试里可注入）。
struct SignatureInfo: Equatable, Sendable {
    var isAdHoc: Bool
    var summary: String
}

/// 纯逻辑：manifest 哈希校验、SHA256SUMS 解析、预检、版本比较。
enum UpdateChecker {
    static let expectedBundleId = "org.murmurapp.desktop"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/HenryChen-CT/murmur/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/HenryChen-CT/murmur/releases")!
    static let ignoredDirNames: Set<String> = ["__pycache__"]
    static let ignoredFileNames: Set<String> = [".DS_Store"]

    /// 分块流式计算文件 SHA-256（避免把大安装包一次性读进内存）。
    static func fileSHA256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func formatOSVersion(_ v: OperatingSystemVersion) -> String {
        v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }

    /// 检查当前 macOS 版本是否满足最低版本要求（如 "14.0"）。
    static func meetsMinMacOS(
        _ minMacos: String,
        current: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        guard let required = SemVer(minMacos) else { return true }
        let cur = SemVer("\(current.majorVersion).\(current.minorVersion).\(current.patchVersion)")!
        return cur >= required
    }

    static func collectPipelineHashes(in pipelineDir: URL) throws -> [String: String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: pipelineDir.path) else { return [:] }
        var result: [String: String] = [:]
        let root = pipelineDir.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard let enumerator = fm.enumerator(
            at: pipelineDir.standardizedFileURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: []
        ) else { return [:] }

        for case let fileURL as URL in enumerator {
            let std = fileURL.standardizedFileURL
            guard std.path.hasPrefix(prefix) else { continue }
            let rel = String(std.path.dropFirst(prefix.count))
            let components = rel.split(separator: "/").map(String.init)
            if components.contains(where: { ignoredDirNames.contains($0) }) {
                enumerator.skipDescendants()
                continue
            }
            if let name = components.last, ignoredFileNames.contains(name) {
                continue
            }
            let values = try std.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true {
                result[rel] = try fileSHA256(std)
            }
        }
        return result
    }

    /// 对比当前 .app 里的 pipeline/ 文件与 update-manifest.json。
    static func diffPipeline(manifest: UpdateManifest, pipelineDir: URL) throws -> [LocalModification] {
        let actual = try collectPipelineHashes(in: pipelineDir)
        var mods: [LocalModification] = []
        let allKeys = Set(manifest.pipeline.keys).union(actual.keys).sorted()
        for key in allKeys {
            switch (manifest.pipeline[key], actual[key]) {
            case (let expected?, let found?):
                if expected.lowercased() != found.lowercased() {
                    mods.append(.pipelineModified(key))
                }
            case (nil, _?):
                mods.append(.pipelineAdded(key))
            case (_?, nil):
                mods.append(.pipelineDeleted(key))
            case (nil, nil):
                break
            }
        }
        return mods
    }

    /// 解析 `SHA256SUMS.txt`（每行 `<hex>  <filename>`）查找指定文件的 SHA-256。
    static func parseSHA256Sums(_ text: String, assetName: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts[1]).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "")
            if file == assetName || URL(fileURLWithPath: file).lastPathComponent == assetName {
                return hash
            }
        }
        return nil
    }

    /// 读取 `.app` 的 codesign 信息（使用并发读管道避免死锁）。
    static func inspectSignature(appURL: URL) -> SignatureInfo {
        let res: (status: Int32, stdout: String, stderr: String)
        do {
            res = try UpdateInstaller.runTool("/usr/bin/codesign", args: ["-dv", "--verbose=2", appURL.path])
        } catch {
            return SignatureInfo(isAdHoc: false, summary: "无法运行 codesign：\(error.localizedDescription)")
        }
        guard res.status == 0 else {
            return SignatureInfo(isAdHoc: false, summary: "签名无效或未签名")
        }
        let lines = res.stderr.split(whereSeparator: \.isNewline).map(String.init)
        let isAdHoc = lines.contains { $0.trimmingCharacters(in: .whitespaces) == "Signature=adhoc" }
        let authority = lines.first { $0.hasPrefix("Authority=") }
        let team = lines.first { $0.hasPrefix("TeamIdentifier=") && !$0.contains("not set") }
        if isAdHoc && authority == nil && team == nil {
            return SignatureInfo(isAdHoc: true, summary: "adhoc")
        }
        let detail = [authority, team].compactMap { $0 }.joined(separator: ", ")
        return SignatureInfo(isAdHoc: false, summary: detail.isEmpty ? "非默认 ad-hoc 签名" : detail)
    }

    /// 读取 `.app/Contents/Info.plist` 中的 `CFBundleIdentifier`。
    static func readBundleId(appURL: URL) -> String? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plistDict = (try? Data(contentsOf: plistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        return plistDict?["CFBundleIdentifier"] as? String
    }

    /// 生成旧版备份路径：`<MURMUR_HOME>/backups/Murmur-<oldVersion>-<timestamp>.app`。
    static func backupURL(home: URL, currentVersion: String, now: Date = Date()) -> URL {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let safeVer = currentVersion.replacingOccurrences(of: "/", with: "-")
        return home
            .appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent("Murmur-\(safeVer)-\(fmt.string(from: now)).app", isDirectory: true)
    }

    /// 检测目标目录是否真实可写（不仅看 stat，尝试探针文件）。
    static func isDirectoryWritable(_ dir: URL) -> Bool {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: dir.path) else { return false }
        let probe = dir.appendingPathComponent(".murmur-update-probe-\(UUID().uuidString)")
        let created = fm.createFile(atPath: probe.path, contents: Data())
        if created { try? fm.removeItem(at: probe) }
        return created
    }

    /// 完整更新前体检。
    static func runPreflight(
        appURL: URL,
        home: URL,
        currentVersion: String,
        isRecording: Bool,
        isPipelineBusy: Bool,
        minMacos: String? = nil,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        signatureInspector: (URL) -> SignatureInfo = inspectSignature,
        now: Date = Date()
    ) -> PreflightReport {
        var hardBlocks: [PreflightHardBlock] = []
        var mods: [LocalModification] = []

        if isRecording { hardBlocks.append(.recordingActive) }
        if isPipelineBusy { hardBlocks.append(.pipelineBusy) }
        if let minMacos, !meetsMinMacOS(minMacos, current: osVersion) {
            hardBlocks.append(.unsupportedMacOS(required: minMacos, current: formatOSVersion(osVersion)))
        }

        let stdApp = appURL.standardizedFileURL
        let isApp = stdApp.pathExtension == "app" &&
            FileManager.default.fileExists(atPath: stdApp.appendingPathComponent("Contents/Info.plist").path)
        if !isApp {
            hardBlocks.append(.notAppBundle(stdApp.path))
        } else {
            let parent = stdApp.deletingLastPathComponent()
            if !isDirectoryWritable(parent) {
                hardBlocks.append(.directoryNotWritable(parent.path))
            }
        }

        let actualBundleId = readBundleId(appURL: stdApp) ?? expectedBundleId

        if isApp {
            if actualBundleId != expectedBundleId {
                mods.append(.customBundleId(actual: actualBundleId, expected: expectedBundleId))
            }

            let sig = signatureInspector(stdApp)
            if !sig.isAdHoc {
                mods.append(.customSignature(detail: sig.summary))
            }

            let manifestURL = stdApp.appendingPathComponent("Contents/Resources/update-manifest.json")
            let pipelineDir = stdApp.appendingPathComponent("Contents/Resources/pipeline")
            if let data = try? Data(contentsOf: manifestURL),
               let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: data) {
                if let diff = try? diffPipeline(manifest: manifest, pipelineDir: pipelineDir) {
                    mods.append(contentsOf: diff)
                }
            } else {
                mods.append(.missingManifest)
            }
        }

        return PreflightReport(
            hardBlocks: hardBlocks,
            modifications: mods,
            targetAppURL: stdApp,
            backupURL: backupURL(home: home, currentVersion: currentVersion, now: now),
            currentBundleId: actualBundleId
        )
    }

    /// 检查用户常见目录里是否留有 murmur 源码仓（用于更新后温馨提示）。
    static func detectSourceCheckout(searchRoots: [URL]? = nil) -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let candidates = searchRoots ?? [
            home.appendingPathComponent("murmur"),
            home.appendingPathComponent("murmur-oss"),
            home.appendingPathComponent("Projects/murmur"),
            home.appendingPathComponent("Code/murmur"),
            home.appendingPathComponent("Developer/murmur"),
            home.appendingPathComponent("claude-projects/murmur-oss"),
        ]
        for dir in candidates {
            if fm.fileExists(atPath: dir.appendingPathComponent(".git").path),
               fm.fileExists(atPath: dir.appendingPathComponent("scripts/build-app.sh").path) {
                return true
            }
        }
        return false
    }

    /// 校验解压后的 .app 结构是否完整。
    static func validateExtractedApp(_ appURL: URL) -> Bool {
        let fm = FileManager.default
        let required = [
            "Contents/MacOS/Murmur",
            "Contents/Info.plist",
            "Contents/Resources/pipeline/main.py",
        ]
        return required.allSatisfy { fm.fileExists(atPath: appURL.appendingPathComponent($0).path) }
    }
}

/// 负责生成并执行独立后台替换脚本（支持等待主进程退出、防重名备份、同卷替换、重启、失败回滚与清理）。
enum UpdateInstaller {
    /// 生成独立 POSIX shell 替换脚本。
    /// 通过环境变量传入路径与 PID，避免路径特殊字符导致转义问题。
    /// 可选 `MURMUR_SKIP_OPEN=1`（测试模式）跳过 `open` 仅验证替换和回滚；
    /// `MURMUR_FORCE_FAIL_AFTER_SWAP=1`（测试模式）模拟启动失败触发回滚。
    static var helperScript: String {
        #"""
        #!/bin/sh
        set -eu

        OLD_PID="${MURMUR_OLD_PID:?}"
        TARGET_APP="${MURMUR_TARGET_APP:?}"
        STAGED_APP="${MURMUR_STAGED_APP:?}"
        BACKUP_APP="${MURMUR_BACKUP_APP:?}"
        LOG_FILE="${MURMUR_UPDATE_LOG:?}"
        STAGING_DIR="${MURMUR_STAGING_DIR:-}"
        PENDING_NOTICE="${MURMUR_PENDING_NOTICE:-}"
        NOTICE_FILE="${MURMUR_NOTICE_FILE:-}"
        ERROR_FILE="${MURMUR_ERROR_FILE:-}"
        TARGET_VERSION="${MURMUR_TARGET_VERSION:-}"
        PREVIOUS_VERSION="${MURMUR_PREVIOUS_VERSION:-}"

        mkdir -p "$(dirname "$LOG_FILE")"
        exec >>"$LOG_FILE" 2>&1
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] update helper started pid=$$ old_pid=$OLD_PID"

        json_escape() {
          printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' '
        }

        write_error() {
          ERR_STAGE="$1"
          ERR_REASON="$2"
          if [ -z "$ERROR_FILE" ]; then
            return 0
          fi
          mkdir -p "$(dirname "$ERROR_FILE")"
          TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
          TMP_ERR="${ERROR_FILE}.tmp.$$"
          printf '{"outcome":"rolled_back","target_version":"%s","previous_version":"%s","stage":"%s","reason":"%s","timestamp":"%s"}\n' \
            "$(json_escape "$TARGET_VERSION")" \
            "$(json_escape "$PREVIOUS_VERSION")" \
            "$(json_escape "$ERR_STAGE")" \
            "$(json_escape "$ERR_REASON")" \
            "$(json_escape "$TS")" > "$TMP_ERR" && mv "$TMP_ERR" "$ERROR_FILE" || true
        }

        cleanup_staging() {
          if [ -n "$STAGING_DIR" ] && [ -d "$STAGING_DIR" ]; then
            rm -rf "$STAGING_DIR" 2>/dev/null || true
          fi
        }
        trap cleanup_staging EXIT

        # 1. 等待旧进程退出（最多 15 秒）
        if [ "$OLD_PID" -gt 0 ] 2>/dev/null; then
          i=0
          while kill -0 "$OLD_PID" 2>/dev/null; do
            i=$((i + 1))
            if [ "$i" -ge 30 ]; then
              echo "old process did not exit in time; aborting update"
              write_error "wait_exit" "旧版进程未能在 15 秒内退出"
              exit 1
            fi
            sleep 0.5
          done
        fi

        # 确保备份路径唯一，避免 BACKUP_APP 已存在导致 mv 把旧包嵌进子目录
        mkdir -p "$(dirname "$BACKUP_APP")"
        if [ -e "$BACKUP_APP" ]; then
          BASE_BACKUP="${BACKUP_APP%.app}"
          n=1
          while [ -e "${BASE_BACKUP}-$$-${n}.app" ]; do
            n=$((n + 1))
          done
          BACKUP_APP="${BASE_BACKUP}-$$-${n}.app"
        fi

        rollback() {
          echo "update failed; rolling back from $BACKUP_APP to $TARGET_APP"
          rm -rf "$TARGET_APP" 2>/dev/null || true
          if [ -d "$BACKUP_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP" || true
          fi
          if [ -n "$NOTICE_FILE" ] && [ -e "$NOTICE_FILE" ]; then
            rm -f "$NOTICE_FILE" 2>/dev/null || true
          fi
          if [ "${MURMUR_SKIP_OPEN:-0}" != "1" ] && [ -d "$TARGET_APP" ]; then
            open "$TARGET_APP" || true
          fi
        }

        # 2. 备份旧 .app
        if [ -e "$TARGET_APP" ]; then
          if ! mv "$TARGET_APP" "$BACKUP_APP"; then
            echo "failed to move old app to backup"
            write_error "backup" "备份旧版应用失败"
            exit 1
          fi
        fi

        # 3. 同卷原子移入新 .app
        if ! mv "$STAGED_APP" "$TARGET_APP"; then
          write_error "swap" "替换为新版应用失败"
          rollback
          exit 1
        fi

        # 4. 启动新 .app（失败则回滚到旧版）
        if [ "${MURMUR_FORCE_FAIL_AFTER_SWAP:-0}" = "1" ]; then
          echo "simulated launch failure"
          write_error "launch" "新版启动失败"
          rollback
          exit 1
        fi

        if [ "${MURMUR_SKIP_OPEN:-0}" != "1" ]; then
          if ! open "$TARGET_APP"; then
            write_error "launch" "新版启动失败"
            rollback
            exit 1
          fi
        fi

        # 5. 仅在替换并启动成功后写入 last-update.json，并清理历史失败记录
        if [ -n "$ERROR_FILE" ] && [ -e "$ERROR_FILE" ]; then
          rm -f "$ERROR_FILE" 2>/dev/null || true
        fi
        if [ -n "$PENDING_NOTICE" ] && [ -f "$PENDING_NOTICE" ] && [ -n "$NOTICE_FILE" ]; then
          mkdir -p "$(dirname "$NOTICE_FILE")"
          mv "$PENDING_NOTICE" "$NOTICE_FILE" 2>/dev/null || true
        fi

        echo "[$(date '+%Y-%m-%d %H:%M:%S')] update succeeded; backup kept at $BACKUP_APP"
        """#
    }

    static func stripQuarantineAndResign(appURL: URL, bundleId: String) throws {
        // 清除下载 quarantine（属性不存在时 xattr 可能返回非 0，允许忽略）
        _ = try? runTool("/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", appURL.path])

        // 用新包 Info.plist 一致的 bundle-id 做 ad-hoc 重签，保持固定 designated requirement 以保留 TCC 授权
        let signStatus = try runTool("/usr/bin/codesign", args: [
            "--force", "--deep", "--sign", "-",
            "--identifier", bundleId,
            "-r=designated => identifier \"\(bundleId)\"",
            appURL.path,
        ])
        guard signStatus.status == 0 else {
            throw NSError(domain: "MurmurUpdate", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "重签失败：\(signStatus.stderr)"])
        }

        let verifyStatus = try runTool("/usr/bin/codesign", args: ["--verify", "--strict", appURL.path])
        guard verifyStatus.status == 0 else {
            throw NSError(domain: "MurmurUpdate", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "签名校验失败：\(verifyStatus.stderr)"])
        }
    }

    /// 并发读完 stdout 与 stderr 后再 waitUntilExit，避免管道缓冲区写满导致死锁。
    @discardableResult
    static func runTool(_ executable: String, args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()

        let outBox = SyncDataBox()
        let errBox = SyncDataBox()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: group) {
            outBox.data = out.fileHandleForReading.readDataToEndOfFile()
        }
        DispatchQueue.global(qos: .utility).async(group: group) {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
        }
        group.wait()
        p.waitUntilExit()
        return (
            p.terminationStatus,
            String(decoding: outBox.data, as: UTF8.self),
            String(decoding: errBox.data, as: UTF8.self)
        )
    }
}

private final class SyncDataBox: @unchecked Sendable {
    var data = Data()
}

/// 下载进度快照（已下载字节数 + 总字节数，总大小未知时 totalBytes 为 nil）。
struct DownloadProgress: Equatable, Sendable {
    var receivedBytes: Int64
    var totalBytes: Int64?

    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(max(Double(receivedBytes) / Double(totalBytes), 0), 1)
    }

    var percent: Int? {
        fraction.map { Int(($0 * 100).rounded()) }
    }

    var detailText: String {
        let recv = Self.formatBytes(receivedBytes)
        if let totalBytes, totalBytes > 0, let pct = percent {
            return "\(pct)%（\(recv) / \(Self.formatBytes(totalBytes))）"
        }
        return receivedBytes > 0 ? "已下载 \(recv)" : "连接中…"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useKB, .useMB, .useGB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }
}

/// 应用内一键更新控制器（供 SettingsView / PopoverView 绑定）。
@MainActor @Observable
final class AppUpdater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String)
        case available(AvailableUpdate)
        case confirmingUpdate(AvailableUpdate)
        case blockedByHardCheck(AvailableUpdate, [PreflightHardBlock])
        case blockedByModifications(AvailableUpdate, PreflightReport)
        case downloading(AvailableUpdate, DownloadProgress)
        case verifying(AvailableUpdate)
        case unpackingAndResigning(AvailableUpdate)
        case installing(AvailableUpdate)
        case failed(String)
    }

    typealias DownloadHandler = (URL, @escaping @Sendable (DownloadProgress) -> Void) async throws -> URL

    private(set) var state: State = .idle
    private(set) var postUpdateNotice: PostUpdateNotice?
    private(set) var postUpdateError: PostUpdateError?
    private(set) var runtimeUpgradeNeeded: Bool = false

    var isInProgress: Bool {
        switch state {
        case .checking, .downloading, .verifying, .unpackingAndResigning, .installing: return true
        default: return false
        }
    }

    let currentVersion: String
    let currentRuntimeVersion: Int
    let home: URL
    let appURL: URL

    @ObservationIgnored var isRecordingProvider: () -> Bool = { false }
    @ObservationIgnored var isPipelineBusyProvider: () -> Bool = { false }
    @ObservationIgnored var installedRuntimeVersionProvider: () -> Int = { 1 }
    @ObservationIgnored var osVersionProvider: () -> OperatingSystemVersion = { ProcessInfo.processInfo.operatingSystemVersion }
    @ObservationIgnored var signatureInspector: (URL) -> SignatureInfo = UpdateChecker.inspectSignature
    @ObservationIgnored var dataFetcher: (URL) async throws -> Data = AppUpdater.defaultFetchData
    @ObservationIgnored var fileDownloader: DownloadHandler = AppUpdater.defaultDownloadFile
    @ObservationIgnored var terminateApp: @MainActor () -> Void = { NSApp.terminate(nil) }

    init(
        home: URL,
        appURL: URL = Bundle.main.bundleURL,
        currentVersion: String? = nil,
        currentRuntimeVersion: Int? = nil
    ) {
        self.home = home
        self.appURL = appURL
        let infoVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
        self.currentVersion = currentVersion ?? infoVer
        if let rv = currentRuntimeVersion {
            self.currentRuntimeVersion = rv
        } else {
            let manifestURL = appURL.appendingPathComponent("Contents/Resources/update-manifest.json")
            let manifest = (try? Data(contentsOf: manifestURL)).flatMap { try? JSONDecoder().decode(UpdateManifest.self, from: $0) }
            self.currentRuntimeVersion = manifest?.runtimeVersion ?? 1
        }
    }

    /// App 启动时调用：读取上次更新成功或回滚留下的提示；仅当成功记录的 newVersion 与当前运行版本一致时才展示，避免回滚后误报。
    func loadPostUpdateState() {
        let fm = FileManager.default
        let noticeURL = home.appendingPathComponent("last-update.json")
        if let data = try? Data(contentsOf: noticeURL),
           let notice = try? JSONDecoder().decode(PostUpdateNotice.self, from: data) {
            let versionMatches = (SemVer(notice.newVersion) != nil && SemVer(notice.newVersion) == SemVer(currentVersion))
                || notice.newVersion == currentVersion
            if versionMatches {
                postUpdateNotice = notice
            } else {
                postUpdateNotice = nil
                try? fm.removeItem(at: noticeURL)
            }
        }
        let errorURL = home.appendingPathComponent("last-update-error.json")
        if let data = try? Data(contentsOf: errorURL) {
            if let err = try? JSONDecoder().decode(PostUpdateError.self, from: data) {
                let alreadyOnTarget = !err.targetVersion.isEmpty && (
                    (SemVer(err.targetVersion) != nil && SemVer(err.targetVersion) == SemVer(currentVersion))
                    || err.targetVersion == currentVersion
                )
                postUpdateError = alreadyOnTarget ? nil : err
            } else {
                postUpdateError = nil
            }
            // 读取即消费，避免后续每次冷启动重复弹出旧回滚提示
            try? fm.removeItem(at: errorURL)
        }
        let installed = installedRuntimeVersionProvider()
        let required = max(currentRuntimeVersion, postUpdateNotice?.requiredRuntimeVersion ?? currentRuntimeVersion)
        runtimeUpgradeNeeded = required > installed
    }

    func dismissPostUpdateNotice() {
        postUpdateNotice = nil
        try? FileManager.default.removeItem(at: home.appendingPathComponent("last-update.json"))
    }

    func dismissPostUpdateError() {
        postUpdateError = nil
        try? FileManager.default.removeItem(at: home.appendingPathComponent("last-update-error.json"))
    }

    /// 调用 GitHub Releases API 检查最新版。正在检查或下载/安装时忽略重入。
    func checkForUpdates() async {
        guard !isInProgress else { return }
        state = .checking
        do {
            let data = try await dataFetcher(UpdateChecker.latestReleaseAPI)
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard let remoteVer = SemVer(release.tagName), let localVer = SemVer(currentVersion) else {
                state = .failed("无法解析版本号（本地 \(currentVersion)，远端 \(release.tagName)）")
                return
            }
            if remoteVer <= localVer {
                state = .upToDate(current: currentVersion)
                return
            }

            // 优先读 update-meta.json，其次回退到 SHA256SUMS.txt + .app.zip
            let update: AvailableUpdate
            if let metaAsset = release.assets.first(where: { $0.name == "update-meta.json" }) {
                let metaData = try await dataFetcher(metaAsset.browserDownloadUrl)
                let meta = try JSONDecoder().decode(UpdateMeta.self, from: metaData)
                guard let zipAsset = release.assets.first(where: { $0.name == meta.assetName }) else {
                    state = .failed("Release 缺少安装包：\(meta.assetName)")
                    return
                }
                let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let notesUrl = URL(string: meta.releaseNotesUrl) ?? release.htmlUrl
                update = AvailableUpdate(
                    version: meta.version,
                    releaseNotes: notes,
                    releaseUrl: notesUrl,
                    downloadUrl: zipAsset.browserDownloadUrl,
                    expectedSha256: meta.sha256.lowercased(),
                    minMacos: meta.minMacos,
                    runtimeVersion: meta.runtimeVersion
                )
            } else if let zipAsset = release.assets.first(where: { $0.name.hasSuffix("-arm64.app.zip") || $0.name.hasSuffix(".app.zip") }),
                      let sumsAsset = release.assets.first(where: { $0.name == "SHA256SUMS.txt" }) {
                let sumsData = try await dataFetcher(sumsAsset.browserDownloadUrl)
                let sumsText = String(decoding: sumsData, as: UTF8.self)
                guard let sha = UpdateChecker.parseSHA256Sums(sumsText, assetName: zipAsset.name) else {
                    state = .failed("SHA256SUMS.txt 中找不到 \(zipAsset.name) 的校验值")
                    return
                }
                update = AvailableUpdate(
                    version: remoteVer.description,
                    releaseNotes: (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    releaseUrl: release.htmlUrl,
                    downloadUrl: zipAsset.browserDownloadUrl,
                    expectedSha256: sha,
                    minMacos: "14.0",
                    runtimeVersion: currentRuntimeVersion
                )
            } else {
                state = .failed("该 Release 未附带 macOS 安装包（.app.zip）或校验清单")
                return
            }

            let curOS = osVersionProvider()
            if !UpdateChecker.meetsMinMacOS(update.minMacos, current: curOS) {
                state = .blockedByHardCheck(update, [
                    .unsupportedMacOS(required: update.minMacos, current: UpdateChecker.formatOSVersion(curOS)),
                ])
                return
            }

            state = .available(update)
        } catch {
            state = .failed("检查更新失败：\(error.localizedDescription)")
        }
    }

    /// 用户点击「一键更新」后先进入轻量确认态（非本地魔改拦截场景）。
    func requestUpdateConfirmation(_ update: AvailableUpdate) {
        guard !isInProgress else { return }
        state = .confirmingUpdate(update)
    }

    /// 取消确认，回到可更新状态。
    func cancelUpdateConfirmation() {
        if case .confirmingUpdate(let update) = state {
            state = .available(update)
        }
    }

    /// 开始更新：先做预检；若有本地改动且未传 `forceAfterBackup`，默认拦截并展示改动清单。
    func startUpdate(_ update: AvailableUpdate, forceAfterBackup: Bool = false) async {
        guard !isInProgress else { return }
        let report = UpdateChecker.runPreflight(
            appURL: appURL,
            home: home,
            currentVersion: currentVersion,
            isRecording: isRecordingProvider(),
            isPipelineBusy: isPipelineBusyProvider(),
            minMacos: update.minMacos,
            osVersion: osVersionProvider(),
            signatureInspector: signatureInspector
        )
        if report.isHardBlocked {
            state = .blockedByHardCheck(update, report.hardBlocks)
            return
        }
        if report.hasLocalModifications && !forceAfterBackup {
            state = .blockedByModifications(update, report)
            return
        }

        await performDownloadAndSwap(update: update, report: report)
    }

    private func performDownloadAndSwap(update: AvailableUpdate, report: PreflightReport) async {
        let fm = FileManager.default
        // 建在目标 .app 同父目录的隐藏临时目录，保证同卷原子 mv
        let targetParent = report.targetAppURL.deletingLastPathComponent()
        let stagingDir = targetParent.appendingPathComponent(".murmur-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            postUpdateError = nil
            state = .downloading(update, DownloadProgress(receivedBytes: 0, totalBytes: nil))

            let downloadedTmp = try await fileDownloader(update.downloadUrl) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.state else { return }
                    self.state = .downloading(update, progress)
                }
            }
            let zipPath = stagingDir.appendingPathComponent("Murmur-\(update.version).app.zip")
            if fm.fileExists(atPath: zipPath.path) { try fm.removeItem(at: zipPath) }
            try fm.moveItem(at: downloadedTmp, to: zipPath)

            // 后台线程执行 SHA-256 校验，避免卡住主线程
            state = .verifying(update)
            let expectedSha = update.expectedSha256
            try await Task.detached(priority: .userInitiated) {
                let actualSha = try UpdateChecker.fileSHA256(zipPath)
                guard actualSha.lowercased() == expectedSha.lowercased() else {
                    throw NSError(domain: "MurmurUpdate", code: 20,
                                  userInfo: [NSLocalizedDescriptionKey: "安装包校验失败（SHA-256 不匹配），已取消更新。"])
                }
            }.value

            // 后台线程执行解压、结构检查与重签
            state = .unpackingAndResigning(update)
            let extractedApp = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                let unpackDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)
                try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
                let unzip = try UpdateInstaller.runTool("/usr/bin/ditto", args: ["-x", "-k", zipPath.path, unpackDir.path])
                guard unzip.status == 0 else {
                    throw NSError(domain: "MurmurUpdate", code: 21,
                                  userInfo: [NSLocalizedDescriptionKey: "解压失败：\(unzip.stderr)"])
                }

                let app = unpackDir.appendingPathComponent("Murmur.app", isDirectory: true)
                guard UpdateChecker.validateExtractedApp(app) else {
                    throw NSError(domain: "MurmurUpdate", code: 22,
                                  userInfo: [NSLocalizedDescriptionKey: "解压后的 Murmur.app 结构不完整，已取消更新。"])
                }

                // 以新包 Info.plist 的 CFBundleIdentifier 签名，保证签名与 plist 一致
                let signBundleId = UpdateChecker.readBundleId(appURL: app) ?? UpdateChecker.expectedBundleId
                try UpdateInstaller.stripQuarantineAndResign(appURL: app, bundleId: signBundleId)
                return app
            }.value

            // TOCTOU 二次复检：下载/解压期间若开始录音或有转写/短任务跑起来，立即清理并中止
            var liveBlocks: [PreflightHardBlock] = []
            if isRecordingProvider() { liveBlocks.append(.recordingActive) }
            if isPipelineBusyProvider() { liveBlocks.append(.pipelineBusy) }
            if !liveBlocks.isEmpty {
                try? fm.removeItem(at: stagingDir)
                state = .blockedByHardCheck(update, liveBlocks)
                return
            }

            state = .installing(update)

            // 将待写入的提示文件暂存在 stagingDir，由 helper 在替换并启动成功后才移入 last-update.json
            let notice = PostUpdateNotice(
                previousVersion: currentVersion,
                newVersion: update.version,
                backupPath: report.backupURL.path,
                requiredRuntimeVersion: update.runtimeVersion,
                sourceCheckoutDetected: UpdateChecker.detectSourceCheckout()
            )
            let pendingNoticeURL = stagingDir.appendingPathComponent("pending-notice.json")
            let noticeData = try JSONEncoder().encode(notice)
            try noticeData.write(to: pendingNoticeURL, options: .atomic)

            // 启动独立后台替换脚本
            let scriptURL = stagingDir.appendingPathComponent("apply-update.sh")
            try UpdateInstaller.helperScript.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = [scriptURL.path]
            var env = ProcessInfo.processInfo.environment
            env["MURMUR_OLD_PID"] = String(ProcessInfo.processInfo.processIdentifier)
            env["MURMUR_TARGET_APP"] = report.targetAppURL.path
            env["MURMUR_STAGED_APP"] = extractedApp.path
            env["MURMUR_BACKUP_APP"] = report.backupURL.path
            env["MURMUR_UPDATE_LOG"] = home.appendingPathComponent("update.log").path
            env["MURMUR_STAGING_DIR"] = stagingDir.path
            env["MURMUR_PENDING_NOTICE"] = pendingNoticeURL.path
            env["MURMUR_NOTICE_FILE"] = home.appendingPathComponent("last-update.json").path
            env["MURMUR_ERROR_FILE"] = home.appendingPathComponent("last-update-error.json").path
            env["MURMUR_TARGET_VERSION"] = update.version
            env["MURMUR_PREVIOUS_VERSION"] = currentVersion
            helper.environment = env
            try helper.run()

            terminateApp()
        } catch {
            try? fm.removeItem(at: stagingDir)
            state = .failed("更新失败：\(error.localizedDescription)")
        }
    }

    nonisolated static func buildRequest(for url: URL, timeout: TimeInterval = 20) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Murmur-Updater", forHTTPHeaderField: "User-Agent")
        if url.host?.lowercased() == "api.github.com" {
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        }
        req.timeoutInterval = timeout
        return req
    }

    nonisolated static func httpErrorMessage(statusCode: Int, isDownload: Bool) -> String {
        if statusCode == 403 || statusCode == 429 {
            return "触发了 GitHub 访问限流（HTTP \(statusCode)），请稍后重试，或点击下方前往 GitHub Releases 页面手动下载。"
        }
        return isDownload ? "下载失败（HTTP \(statusCode)）" : "HTTP \(statusCode)"
    }

    private static func defaultFetchData(_ url: URL) async throws -> Data {
        let req = buildRequest(for: url, timeout: 20)
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "MurmurUpdate", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: httpErrorMessage(statusCode: http.statusCode, isDownload: false)])
        }
        return data
    }

    nonisolated private static func defaultDownloadFile(
        _ url: URL,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        let req = buildRequest(for: url, timeout: 300)
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = DownloadSessionDelegate(onProgress: onProgress, continuation: continuation)
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            session.downloadTask(with: req).resume()
        }
    }
}

private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (DownloadProgress) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private let lock = NSLock()
    var session: URLSession?

    init(
        onProgress: @escaping @Sendable (DownloadProgress) -> Void,
        continuation: CheckedContinuation<URL, Error>
    ) {
        self.onProgress = onProgress
        self.continuation = continuation
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let sess = session
        session = nil
        lock.unlock()
        sess?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        onProgress(DownloadProgress(receivedBytes: totalBytesWritten, totalBytes: total))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let err = NSError(
                domain: "MurmurUpdate",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: AppUpdater.httpErrorMessage(statusCode: http.statusCode, isDownload: true)]
            )
            finish(.failure(err))
            return
        }
        // URLSession 在回调返回后会删除 location，先移动到独立临时文件
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("murmur-dl-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 {
                onProgress(DownloadProgress(receivedBytes: size, totalBytes: size))
            }
            finish(.success(dest))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }
}
