import Cocoa
@preconcurrency import WebKit

/// 下载管理（对标浏览器下载）：
/// navigationAction/navigationResponse 标记 shouldPerformDownload → .download 决策，
/// didBecomeDownload 挂 delegate；实际记录、进度、持久化与重试由 DownloadManager 负责。
/// 文件仍保存到「下载」文件夹并重名递增；开始/完成/失败用面板内 toast 提示。
@available(macOS 11.3, *)
extension BrowserViewController {

    func webView(_ webView: WKWebView,
                 navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
        DownloadManager.shared.attach(
            download,
            webView: webView,
            sourceURL: navigationAction.request.url
        )
        download.delegate = self
    }

    func webView(_ webView: WKWebView,
                 navigationResponse: WKNavigationResponse,
                 didBecome download: WKDownload) {
        DownloadManager.shared.attach(
            download,
            webView: webView,
            sourceURL: navigationResponse.response.url
        )
        download.delegate = self
    }
}

@available(macOS 11.3, *)
extension BrowserViewController: WKDownloadDelegate {

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let isCurrent = DownloadManager.shared.decideDestination(
            for: download,
            response: response,
            suggestedFilename: suggestedFilename
        ) { destination in
            completionHandler(destination)
        }
        if isCurrent {
            showToastMessage("↓ \(suggestedFilename)")
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        if DownloadManager.shared.downloadDidFinish(download) {
            showToastMessage(L("download.done"))
        }
    }

    func download(_ download: WKDownload,
                  didFailWithError error: Error,
                  resumeData: Data?) {
        let showFailureToast = DownloadManager.shared.downloadDidFail(
            download,
            error: error,
            resumeData: resumeData
        )
        if showFailureToast {
            showToastMessage(L("download.failed") + " " + error.localizedDescription)
        }
    }

    /// 重名文件自动追加序号：报告.pdf → 报告 2.pdf
    static func uniqueDestination(directory: URL, filename: String) -> URL {
        DownloadManager.uniqueDestination(directory: directory, filename: filename)
    }
}
