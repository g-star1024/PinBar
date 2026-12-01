import WebKit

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

    static func userScripts() -> [WKUserScript] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folderURL, includingPropertiesForKeys: nil))?
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        return files.compactMap { url -> WKUserScript? in
            guard let source = try? String(contentsOf: url, encoding: .utf8),
                  !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            switch url.pathExtension.lowercased() {
            case "js":
                return WKUserScript(source: source,
                                    injectionTime: .atDocumentEnd,
                                    forMainFrameOnly: false)
            case "css":
                let escaped = source
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "`", with: "\\`")
                    .replacingOccurrences(of: "$", with: "\\$")
                let js = "(() => { const s = document.createElement('style'); "
                    + "s.textContent = `\(escaped)`; "
                    + "document.head.appendChild(s); })();"
                return WKUserScript(source: js,
                                    injectionTime: .atDocumentEnd,
                                    forMainFrameOnly: true)
            default:
                return nil
            }
        }
    }
}
