import Foundation

/// 统一取词入口。铁律：所有用户可见字符串必须走 L()，禁止硬编码。
@inline(__always)
func L(_ key: String) -> String {
    NSLocalizedString(key, bundle: .main, comment: "")
}

@inline(__always)
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, bundle: .main, comment: "")
    return String(format: format, locale: Locale.current, arguments: args)
}
