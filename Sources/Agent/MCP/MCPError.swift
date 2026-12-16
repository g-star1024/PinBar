import Foundation

/// MCP 对外展示的错误。故意不关联 HTTP 正文、JSON-RPC message、stderr、OAuth 回调 URL
/// 或工具错误正文，避免服务器回显的敏感内容进入 UI、日志或崩溃报告。
enum MCPError: Error, Equatable, LocalizedError {
    case invalidName
    case missingCommand
    case invalidURL
    case invalidEnvironment
    case secretEnvironmentNotSupported(String)
    case duplicateServerID
    case storage
    case unsupportedConfigurationVersion(Int)
    case encoding
    case invalidResponse
    case unsupportedProtocolVersion
    case protocolError(code: Int)
    case http(status: Int)
    case network(code: Int)
    case emptyResponse
    case timedOut
    case cancelled
    case disconnected
    case processLaunchFailed
    case framingError
    case serverNotFound
    case toolNotFound(String)
    case invalidArguments
    case toolCallFailed(server: String, tool: String)
    case paginationLimit

    case keychain(status: Int32)
    case invalidAuthConfiguration
    case invalidHeaderName(String)
    case secretHeaderMustUseKeychain(String)
    case secretMustBeStoredInKeychain
    case missingCredential
    case authenticationFailed
    case oauthReauthorizationRequired
    case oauthAuthorizationDenied
    case oauthStateMismatch
    case oauthCallbackInvalid
    case oauthDiscoveryFailed
    case oauthRegistrationFailed
    case oauthTokenExchangeFailed(status: Int)
    case oauthRefreshFailed
    case oauthUnsupported
    case oauthCancelled
    case oauthLoopbackFailed
    case oauthRevocationFailed
    case oauthNoClientID

    var errorDescription: String? {
        switch self {
        case .invalidName:
            return LT("MCP", "error.invalid_name")
        case .missingCommand:
            return LT("MCP", "error.missing_command")
        case .invalidURL:
            return LT("MCP", "error.invalid_url")
        case .invalidEnvironment:
            return LT("MCP", "error.invalid_environment")
        case .secretEnvironmentNotSupported(let key):
            return LT("MCP", "error.secret_environment", key)
        case .duplicateServerID:
            return LT("MCP", "error.duplicate_server_id")
        case .storage:
            return LT("MCP", "error.storage")
        case .unsupportedConfigurationVersion(let version):
            return LT("MCP", "error.configuration_version", version)
        case .encoding:
            return LT("MCP", "error.encoding")
        case .invalidResponse:
            return LT("MCP", "error.invalid_response")
        case .unsupportedProtocolVersion:
            return LT("MCP", "error.unsupported_protocol")
        case .protocolError(let code):
            return LT("MCP", "error.protocol", code)
        case .http(let status):
            return LT("MCP", "error.http", status)
        case .network(let code):
            return LT("MCP", "error.network", code)
        case .emptyResponse:
            return LT("MCP", "error.empty_response")
        case .timedOut:
            return LT("MCP", "error.timeout")
        case .cancelled:
            return LT("MCP", "error.cancelled")
        case .disconnected:
            return LT("MCP", "error.disconnected")
        case .processLaunchFailed:
            return LT("MCP", "error.process_launch")
        case .framingError:
            return LT("MCP", "error.framing")
        case .serverNotFound:
            return LT("MCP", "error.server_not_found")
        case .toolNotFound(let name):
            return LT("MCP", "error.tool_not_found", name)
        case .invalidArguments:
            return LT("MCP", "error.invalid_arguments")
        case .toolCallFailed(let server, let tool):
            return LT("MCP", "error.tool_call_failed", server, tool)
        case .paginationLimit:
            return LT("MCP", "error.pagination_limit")
        case .keychain(let status):
            return LT("MCP", "error.keychain", status)
        case .invalidAuthConfiguration:
            return LT("MCP", "error.invalid_auth_configuration")
        case .invalidHeaderName(let name):
            return LT("MCP", "error.invalid_header_name", name)
        case .secretHeaderMustUseKeychain(let name):
            return LT("MCP", "error.secret_header_keychain", name)
        case .secretMustBeStoredInKeychain:
            return LT("MCP", "error.secret_must_be_keychain")
        case .missingCredential:
            return LT("MCP", "error.missing_credential")
        case .authenticationFailed:
            return LT("MCP", "error.authentication_failed")
        case .oauthReauthorizationRequired:
            return LT("MCP", "error.oauth_reauthorization")
        case .oauthAuthorizationDenied:
            return LT("MCP", "error.oauth_denied")
        case .oauthStateMismatch:
            return LT("MCP", "error.oauth_state")
        case .oauthCallbackInvalid:
            return LT("MCP", "error.oauth_callback")
        case .oauthDiscoveryFailed:
            return LT("MCP", "error.oauth_discovery")
        case .oauthRegistrationFailed:
            return LT("MCP", "error.oauth_registration")
        case .oauthTokenExchangeFailed(let status):
            return LT("MCP", "error.oauth_token_exchange", status)
        case .oauthRefreshFailed:
            return LT("MCP", "error.oauth_refresh")
        case .oauthUnsupported:
            return LT("MCP", "error.oauth_unsupported")
        case .oauthCancelled:
            return LT("MCP", "error.oauth_cancelled")
        case .oauthLoopbackFailed:
            return LT("MCP", "error.oauth_loopback")
        case .oauthRevocationFailed:
            return LT("MCP", "error.oauth_revocation")
        case .oauthNoClientID:
            return LT("MCP", "error.oauth_no_client_id")
        }
    }
}
