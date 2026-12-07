import CryptoKit
import Foundation

/// 自定义 JS/CSS 脚本（对标 MenubarX ScriptModel/EditScript 简化版）：
/// 脚本以文件形式存放于 Application Support/PinBar/scripts/，
/// 用户可用任意编辑器修改；每次创建 WebView 时注入。
enum ScriptManager {

    static var folderURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PinBar/scripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// 每次调用都重新读取目录，确保重建 WebView 时能拿到用户最新保存的文件。
    static func directoryScripts() -> [UserScript] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folderURL, includingPropertiesForKeys: nil))?
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        return files.compactMap { url -> UserScript? in
            let fileExtension = url.pathExtension.lowercased()
            guard fileExtension == "js" || fileExtension == "css",
                  let source = try? String(contentsOf: url, encoding: .utf8) else {
                return nil
            }
            let parsed = ScriptMetadataParser.parse(source)
            guard !parsed.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }

            let fallbackName = url.deletingPathExtension().lastPathComponent
            var script = UserScript(id: stableID(for: url),
                                    name: fallbackName,
                                    sourceURL: url.absoluteString)
            script.apply(parsed, baseURL: nil, fallbackName: fallbackName)
            if fileExtension == "js" {
                script.js = parsed.body
            } else {
                script.css = parsed.body
            }
            // 没有 @match/@include 时只注入普通 http(s) 页面，不触碰 file:// 等来源。
            if parsed.patterns.isEmpty && parsed.includePatterns.isEmpty {
                script.matchPatterns = ["http://*/*", "https://*/*"]
            }
            return script
        }
    }

    /// 内容世界与 GM 存储使用稳定 ID，避免每次重建 WebView 后变成另一个脚本。
    private static func stableID(for url: URL) -> UUID {
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
        let bytes = Array(digest.prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
