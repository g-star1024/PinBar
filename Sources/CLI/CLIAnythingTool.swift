import Foundation

/// 仅表示固定源码已暂存、许可证来源门槛通过且开发环境的 --help 探针曾通过。
/// 这不等于 releaseAllowed、完整 SBOM、依赖已安装或宿主 App 已验证。
struct CLIAnythingToolDescriptor {
    let entry: CLIAnythingCatalogEntry

    var isEligibleForExperimentalAI: Bool {
        guard !entry.distributionExcluded,
              entry.distributionExclusionReason == nil,
              entry.sourceInclusionAllowed,
              entry.sourcePinned,
              entry.executableStatus == "passed-help",
              entry.appBundlePath != nil,
              entry.versionMatches != false,
              !entry.licenseMissing,
              entry.licenseStatus != "conflict",
              entry.licenseStatus != "unknown",
              entry.licenseStatus != "unknown-external-not-audited" else { return false }
        return true
    }
}

enum CLIAnythingError: Error, LocalizedError {
    case unavailable
    case invalidArguments(String)
    case pythonRuntimeMissing
    case entryPointMissing
    case invalidResourcePath
    case invalidExecutablePath

    var errorDescription: String? {
        switch self {
        case .unavailable: return LT("CLI", "error.unavailable")
        case .invalidArguments(let message): return message
        case .pythonRuntimeMissing: return LT("CLI", "error.python_missing")
        case .entryPointMissing: return LT("CLI", "error.entry_missing")
        case .invalidResourcePath: return LT("CLI", "error.resource_path")
        case .invalidExecutablePath: return LT("CLI", "error.invalid_executable_path")
        }
    }
}

@MainActor
final class CLIAnythingTool: AgentToolExecuting {
    let definition: AIToolDefinition
    /// 具体风险由 CLIPermissionPolicy 在每次执行前判断并请求一次性审批。
    let requiresApproval = false

    let entry: CLIAnythingCatalogEntry
    private let pythonURL: URL?
    private let resourceRoot: URL?
    private let timeout: TimeInterval
    private let access: CLIExperimentalAccess

    init?(entry: CLIAnythingCatalogEntry,
          pythonURL: URL? = nil,
          resourceRoot: URL? = nil,
          timeout: TimeInterval = 120,
          access: CLIExperimentalAccess = CLIExperimentalAccess()) {
        // 商业排除始终优先；总开关和单项启用缺一不可。
        guard CLIExperimentalAccess.isUserSelectable(entry),
              access.isMasterEnabled(), access.isEnabled(for: entry) else { return nil }
        let hasExternalExecutable = access.executablePath(for: entry) != nil
        guard hasExternalExecutable || CLIExperimentalAccess.hasBundledExecutionCandidate(entry) else { return nil }
        self.access = access
        self.entry = entry
        self.pythonURL = pythonURL ?? Self.findPython()
        self.resourceRoot = resourceRoot ?? Bundle.main.resourceURL?
            .appendingPathComponent("CLIAnything", isDirectory: true)
        self.timeout = timeout
        let risk = entry.riskLevel
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "arguments": [
                    "type": "array",
                    "items": ["type": "string"],
                    "maxItems": 128,
                    "description": "Argument array only; do not include a shell command or executable name."
                ],
                "working_directory": [
                    "type": "string",
                    "description": "Optional existing relative directory inside the current Agent workspace."
                ]
            ],
            "required": ["arguments"],
            "additionalProperties": false
        ]
        guard let definition = try? AIToolDefinition(
            name: "cli_anything_\(entry.name.replacingOccurrences(of: "-", with: "_"))",
            description: "EXPERIMENTAL. Run the fixed, bundled \(entry.displayName) CLI. Catalog risk: \(risk). Dependencies or its host app may be missing. Every execution requires explicit user approval; this is not a sandbox and not a verified host integration.",
            parameters: schema
        ) else { return nil }
        self.definition = definition
    }

    func execute(argumentsJSON: String,
                 context: AgentToolContext,
                 completion: @escaping (Result<String, AgentToolError>) -> Void) -> AgentToolCancellable? {
        let plan: CLIExecutionPlan
        do {
            plan = try makePlan(argumentsJSON: argumentsJSON, context: context)
        } catch let error as AgentToolError {
            completion(.failure(error))
            return nil
        } catch {
            completion(.failure(.invalidArguments(error.localizedDescription)))
            return nil
        }

        let runner = CLIProcessRunner(timeout: timeout, approvalHandler: context.approval)
        let authorizationToken = plan.authorizationToken
        var handle: AgentToolCancellable?
        handle = runner.run(
            plan.spec,
            toolID: entry.id,
            policy: plan.policy,
            revalidateAuthorization: { [weak self] in
                guard let self else { return false }
                // 同时比较 token：撤销后重新启用、替换外部程序路径也会使旧审批失效。
                return self.access.executionAuthorizationToken(for: self.entry) == authorizationToken
            }
        ) { result in
            switch result {
            case .success(let process):
                var text = "exit=\(process.exitCode)\n"
                if !process.stdout.isEmpty { text += process.stdout }
                if !process.stderr.isEmpty { text += "\nSTDERR:\n" + process.stderr }
                if process.outputTruncated { text += "\n[output truncated]" }
                completion(.success(AgentPathPolicy.truncatedText(from: text).text))
            case .failure(let error):
                switch error {
                case CLICommandError.rejected:
                    completion(.failure(.rejectedByUser))
                case CLICommandError.timedOut:
                    completion(.failure(.commandTimedOut))
                case CLICommandError.cancelled:
                    completion(.failure(.commandCancelled))
                case let pathError as CLICommandError:
                    switch pathError {
                    case .pathOutsideWorkspace, .invalidWorkingDirectory:
                        completion(.failure(.pathOutsideRoot(plan.workingDirectory.path)))
                    default:
                        completion(.failure(.commandLaunchFailed(pathError.localizedDescription)))
                    }
                default:
                    completion(.failure(.commandLaunchFailed(error.localizedDescription)))
                }
            }
        }
        context.registerActiveCancellable(handle)
        return handle
    }

    struct CLIExecutionPlan {
        let spec: CLICommandSpec
        let policy: CLIPermissionPolicy
        let workingDirectory: URL
        let authorizationToken: String
    }

    private func makePlan(argumentsJSON: String, context: AgentToolContext) throws -> CLIExecutionPlan {
        // 用户可能在工具注册后关闭总开关或撤销单项授权；执行前重新读取。
        guard let authorizationToken = access.executionAuthorizationToken(for: entry) else {
            throw CLIAnythingError.unavailable
        }
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["arguments", "working_directory"]),
              let rawArguments = object["arguments"] as? [Any],
              rawArguments.count <= 128 else {
            throw AgentToolError.invalidArguments(LT("CLI", "error.invalid_arguments"))
        }
        let arguments = try rawArguments.map { value -> String in
            guard let argument = value as? String,
                  argument.range(of: "\0") == nil,
                  argument.count <= 32_000 else {
                throw AgentToolError.invalidArguments(LT("CLI", "error.invalid_arguments"))
            }
            return argument
        }
        let workingRoot = context.policy.rootURL.standardizedFileURL
        let policy = CLIPermissionPolicy(authorizedRoots: [workingRoot])
        let workingDirectory: URL
        if let relative = object["working_directory"] {
            guard let text = relative as? String else {
                throw AgentToolError.invalidArguments(LT("CLI", "error.invalid_arguments"))
            }
            workingDirectory = try policy.validatePath(text, root: workingRoot)
        } else {
            workingDirectory = workingRoot
        }

        let risk = CLIRiskLevel.from(catalogRisk: entry.riskLevel)
        let requiresNetwork = entry.permissionFlags.contains { $0.hasPrefix("network:") }

        if let externalPath = access.executablePath(for: entry) {
            guard let executable = CLIExperimentalAccess.validatedUserExecutable(at: externalPath) else {
                throw CLIAnythingError.invalidExecutablePath
            }
            let spec = CLICommandSpec(
                executableURL: executable,
                arguments: arguments,
                workingDirectory: workingDirectory,
                // 外部二进制的真实行为不受目录静态扫描约束：即使 catalog
                // 标记 readOnly，也必须逐次审批并提示潜在联网风险。
                risk: .high,
                requiresNetwork: true,
                environment: [:]
            )
            return CLIExecutionPlan(spec: spec, policy: policy, workingDirectory: workingDirectory,
                                    authorizationToken: authorizationToken)
        }

        guard CLIExperimentalAccess.hasBundledExecutionCandidate(entry),
              let resourceRoot,
              let bundlePath = entry.appBundlePath else {
            throw CLIAnythingError.invalidResourcePath
        }
        let stagedRoot = URL(fileURLWithPath: AgentPathPolicy.fullyResolvedPath(resourceRoot.path))
        let packageRelative = bundlePath.replacingOccurrences(of: "CLIAnything/", with: "")
        let packageRoot = stagedRoot.appendingPathComponent(packageRelative, isDirectory: true)
        let harnessRoot = packageRoot.appendingPathComponent("agent-harness", isDirectory: true)
        guard AgentPathPolicy.isContained(harnessRoot, within: stagedRoot),
              FileManager.default.fileExists(atPath: harnessRoot.path) else {
            throw CLIAnythingError.invalidResourcePath
        }

        let executable: URL
        var prefix: [String] = []
        let language = entry.language.lowercased()
        if language == "python" {
            guard let pythonURL, FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
                throw CLIAnythingError.pythonRuntimeMissing
            }
            guard let target = entry.entryTarget?.split(separator: ":").first.map(String.init),
                  !target.isEmpty else {
                throw CLIAnythingError.entryPointMissing
            }
            executable = pythonURL
            // 与 Task 8 的 help 探针一致，按 setup metadata 的 module:callable
            // 调用，而不是把 `module:callable` 误传给 `python -m`。
            let callableName = entry.entryTarget.map { String($0.split(separator: ":", maxSplits: 1).last ?? "") } ?? "main"
            let moduleLiteral = Self.pythonString(target)
            let callableLiteral = Self.pythonString(callableName)
            let programLiteral = Self.pythonString(entry.entryPoint ?? entry.name)
            let wrapper = """
            import importlib,sys
            module=importlib.import_module(\(moduleLiteral))
            value=module
            for part in \(callableLiteral).split('.'):
                value=getattr(value,part)
            sys.argv=[\(programLiteral)]+sys.argv[1:]
            value()
            """
            prefix = ["-B", "-s", "-c", wrapper]
        } else if language == "javascript/node.js" || language == "node" {
            let target = entry.entryTarget ?? "src/cli.js"
            let targetURL = harnessRoot.appendingPathComponent(target)
            guard AgentPathPolicy.isContained(targetURL.standardizedFileURL, within: harnessRoot),
                  FileManager.default.isExecutableFile(atPath: targetURL.path)
                    || FileManager.default.fileExists(atPath: targetURL.path) else {
                throw CLIAnythingError.entryPointMissing
            }
            executable = URL(fileURLWithPath: "/usr/bin/env")
            prefix = ["node", targetURL.path]
        } else {
            let target = entry.entryTarget ?? entry.entryPoint ?? ""
            let executableURL = harnessRoot.appendingPathComponent(target)
            guard AgentPathPolicy.isContained(executableURL.standardizedFileURL, within: harnessRoot),
                  FileManager.default.isExecutableFile(atPath: executableURL.path) else {
                throw CLIAnythingError.entryPointMissing
            }
            executable = executableURL
        }

        let spec = CLICommandSpec(
            executableURL: executable,
            arguments: prefix + arguments,
            workingDirectory: workingDirectory,
            risk: risk,
            requiresNetwork: requiresNetwork,
            environment: [
                // 固定随包依赖优先于用户 site-packages；PYTHONPATH 只含
                // PinBar 自己的运行时与当前 harness，不继承外部依赖目录。
                "PYTHONPATH": ([
                    stagedRoot.appendingPathComponent("python", isDirectory: true).path,
                    harnessRoot.path
                ] as [String]).joined(separator: ":"),
                "PYTHONNOUSERSITE": "1"
            ]
        )
        return CLIExecutionPlan(spec: spec, policy: policy, workingDirectory: workingDirectory,
                                authorizationToken: authorizationToken)
    }

    private static func pythonString(_ value: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    private static func findPython() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["PINBAR_CLI_PYTHON"],
           FileManager.default.isExecutableFile(atPath: override) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: override)
            process.arguments = ["-c", "import sys; raise SystemExit(0 if sys.version_info >= (3,10) else 1)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 { return URL(fileURLWithPath: override) }
            } catch {}
            return nil
        }
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("Python/bin/python3").path,
            "/usr/local/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/bin/python3"
        ].compactMap { $0 }
        // 固定的 click 8.1.7 要求 Python >= 3.10；不要把系统 3.9 的
        // ModuleNotFound/SyntaxError 当成命令自身的失败。
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-c", "import sys; raise SystemExit(0 if sys.version_info >= (3,10) else 1)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 { return URL(fileURLWithPath: path) }
            } catch {}
        }
        return nil
    }
}
