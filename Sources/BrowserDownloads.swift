import Cocoa
import WebKit

/// 下载管理（对标浏览器下载）：
/// navigationAction/navigationResponse 标记 shouldPerformDownload → .download 决策，
/// didBecomeDownload 挂 delegate；文件保存到「下载」文件夹并重名递增；
/// 开始/完成/失败用面板内 toast 提示。
@available(macOS 11.3, *)
extension BrowserViewController {

    func webView(_ webView: WKWebView,
                 navigationAction: WKNavigationAction,
                 didBecomeDownload download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView,
                 navigationResponse: WKNavigationResponse,
                 didBecomeDownload download: WKDownload) {
        download.delegate = self
    }
}

@available(macOS 11.3, *)
extension BrowserViewController: WKDownloadDelegate {

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let destination = Self.uniqueDestination(
            directory: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
            filename: suggestedFilename.isEmpty ? "download" : suggestedFilename)
        showToastMessage("↓ \(suggestedFilename)")
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        showToastMessage(L("download.done"))
    }

    func download(_ download: WKDownload,
                  didFailWithError error: Error,
                  resumeData: Data?) {
        showToastMessage(L("download.failed") + " " + error.localizedDescription)
    }

    /// 重名文件自动追加序号：报告.pdf → 报告 2.pdf
    static func uniqueDestination(directory: URL, filename: String) -> URL {
        let base = filename as NSString
        let stem = base.deletingPathExtension
        let ext = base.pathExtension
        var candidate = directory.appendingPathComponent(filename)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }
}
