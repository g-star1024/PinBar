import Foundation
import Darwin

struct MonitorProcessSnapshot {
    let pid: pid_t
    let name: String?
    let cpuUsage: Double?
    let residentMemoryBytes: UInt64
}

enum MonitorMemoryPressure: Int {
    case normal = 1
    case warning = 2
    case critical = 4
    case unknown = 0
}

struct MonitorMemorySnapshot {
    let usedBytes: UInt64
    let availableBytes: UInt64
    let compressedBytes: UInt64
    let pressure: MonitorMemoryPressure
}

struct SystemSnapshot {
    let sampledAt: Date
    let uptime: TimeInterval
    let coreCount: Int
    let physicalMemoryBytes: UInt64
    let cpuUsage: Double?
    let userCPUUsage: Double?
    let systemCPUUsage: Double?
    let memory: MonitorMemorySnapshot?
    let processes: [MonitorProcessSnapshot]
}

final class SystemMonitor {
    private struct HostCPU {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }

    private struct ProcessCPU {
        let time: UInt64
    }

    private let queue = DispatchQueue(label: "com.pinbar.monitor.sampling", qos: .utility)
    private let processLimit: Int
    private var previousHostCPU: HostCPU?
    private var previousProcesses: [pid_t: ProcessCPU] = [:]
    private var previousProcessTime: TimeInterval?

    init(processLimit: Int = 12) {
        self.processLimit = processLimit
    }

    func reset() {
        queue.async { [weak self] in
            self?.previousHostCPU = nil
            self?.previousProcesses.removeAll()
            self?.previousProcessTime = nil
        }
    }

    func sample(completion: @escaping (SystemSnapshot) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }

            let now = ProcessInfo.processInfo.systemUptime
            let hostCPU = self.readHostCPU()
            let cpuUsage = self.calculateCPU(current: hostCPU)
            let memory = self.readMemory()
            let processes = self.readProcesses(at: now)

            let snapshot = SystemSnapshot(
                sampledAt: Date(),
                uptime: now,
                coreCount: ProcessInfo.processInfo.activeProcessorCount,
                physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
                cpuUsage: cpuUsage.total,
                userCPUUsage: cpuUsage.user,
                systemCPUUsage: cpuUsage.system,
                memory: memory,
                processes: processes
            )

            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    private func calculateCPU(current: HostCPU?) -> (total: Double?, user: Double?, system: Double?) {
        defer { previousHostCPU = current }

        guard let current, let previous = previousHostCPU else {
            return (nil, nil, nil)
        }

        let userDelta = current.user >= previous.user ? current.user - previous.user : 0
        let niceDelta = current.nice >= previous.nice ? current.nice - previous.nice : 0
        let systemDelta = current.system >= previous.system ? current.system - previous.system : 0
        let idleDelta = current.idle >= previous.idle ? current.idle - previous.idle : 0
        let totalDelta = userDelta + niceDelta + systemDelta + idleDelta

        guard totalDelta > 0 else {
            return (nil, nil, nil)
        }

        let usedDelta = userDelta + niceDelta + systemDelta
        return (
            Double(usedDelta) / Double(totalDelta) * 100,
            Double(userDelta + niceDelta) / Double(totalDelta) * 100,
            Double(systemDelta) / Double(totalDelta) * 100
        )
    }

    private func readHostCPU() -> HostCPU? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { values in
                host_statistics64(host, HOST_CPU_LOAD_INFO, values, &count)
            }
        }

        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return HostCPU(
            user: UInt64(ticks.0),
            system: UInt64(ticks.1),
            idle: UInt64(ticks.2),
            nice: UInt64(ticks.3)
        )
    }

    private func readMemory() -> MonitorMemorySnapshot? {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { values in
                host_statistics64(host, HOST_VM_INFO64, values, &count)
            }
        }

        guard result == KERN_SUCCESS else { return nil }

        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else {
            return nil
        }

        let pageBytes = UInt64(pageSize)
        let usedPages = UInt64(info.active_count) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        let availablePages = UInt64(info.free_count) + UInt64(info.inactive_count) + UInt64(info.speculative_count)
        let pressure = readMemoryPressure()

        return MonitorMemorySnapshot(
            usedBytes: usedPages * pageBytes,
            availableBytes: availablePages * pageBytes,
            compressedBytes: UInt64(info.compressor_page_count) * pageBytes,
            pressure: pressure
        )
    }

    private func readMemoryPressure() -> MonitorMemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard result == 0 else { return .unknown }
        return MonitorMemoryPressure(rawValue: Int(level)) ?? .unknown
    }

    private func readProcesses(at now: TimeInterval) -> [MonitorProcessSnapshot] {
        let pids = listPIDs()
        let elapsed = previousProcessTime.map { now - $0 } ?? 0
        var currentProcesses: [pid_t: ProcessCPU] = [:]
        var candidates: [(pid: pid_t, cpu: Double?, memory: UInt64)] = []
        candidates.reserveCapacity(pids.count)

        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)

        for pid in pids where pid > 0 {
            var info = proc_taskinfo()
            let result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, taskInfoSize)
            guard result == taskInfoSize else { continue }

            let cpuTime = info.pti_total_user &+ info.pti_total_system
            var cpuUsage: Double?

            if elapsed > 0,
               let previous = previousProcesses[pid],
               cpuTime >= previous.time {
                let cpuSeconds = Double(cpuTime - previous.time) / 1_000_000_000
                cpuUsage = cpuSeconds / elapsed * 100
            }

            currentProcesses[pid] = ProcessCPU(time: cpuTime)
            candidates.append((pid, cpuUsage, info.pti_resident_size))
        }

        previousProcesses = currentProcesses
        previousProcessTime = now

        candidates.sort { lhs, rhs in
            let leftCPU = lhs.cpu ?? -1
            let rightCPU = rhs.cpu ?? -1
            if leftCPU != rightCPU {
                return leftCPU > rightCPU
            }
            return lhs.memory > rhs.memory
        }

        return candidates.prefix(max(0, processLimit)).map { candidate in
            MonitorProcessSnapshot(
                pid: candidate.pid,
                name: processName(pid: candidate.pid),
                cpuUsage: candidate.cpu,
                residentMemoryBytes: candidate.memory
            )
        }
    }

    private func listPIDs() -> [pid_t] {
        let estimatedCount = proc_listallpids(nil, 0)
        let capacity = max(Int(estimatedCount), 256) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let result = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))

        guard result > 0 else { return [] }
        let count = min(Int(result), capacity)
        return Array(pids.prefix(count))
    }

    private func processName(pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if pathLength > 0 {
            let path = String(cString: pathBuffer)
            let name = (path as NSString).lastPathComponent
            if !name.isEmpty {
                return name
            }
        }

        var nameBuffer = [CChar](repeating: 0, count: 4096)
        let nameLength = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        if nameLength > 0 {
            return String(cString: nameBuffer)
        }

        return nil
    }
}

struct OllamaModel {
    let name: String?
    let sizeBytes: UInt64
    let vramBytes: UInt64
}

enum OllamaError: Error, Equatable {
    case invalidURL
    case unavailable
    case badResponse
    case http(Int)
    case cancelled
}

final class OllamaClient {
    private struct ModelsResponse: Decodable {
        let models: [ModelResponse]?
    }

    private struct ModelResponse: Decodable {
        let name: String?
        let model: String?
        let size: UInt64?
        let sizeVRAM: UInt64?

        enum CodingKeys: String, CodingKey {
            case name
            case model
            case size
            case sizeVRAM = "size_vram"
        }
    }

    private let session: URLSession
    private var task: URLSessionDataTask?

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func fetch(baseURL: String, completion: @escaping (Result<[OllamaModel], OllamaError>) -> Void) {
        task?.cancel()

        guard let endpoint = endpointURL(from: baseURL) else {
            completion(.failure(.invalidURL))
            return
        }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { data, response, error in
            let result: Result<[OllamaModel], OllamaError>

            if let error = error as NSError?,
               error.domain == NSURLErrorDomain,
               error.code == NSURLErrorCancelled {
                result = .failure(.cancelled)
            } else if error != nil {
                result = .failure(.unavailable)
            } else if let httpResponse = response as? HTTPURLResponse,
                      !(200...299).contains(httpResponse.statusCode) {
                result = .failure(.http(httpResponse.statusCode))
            } else if let data,
                      let decoded = try? JSONDecoder().decode(ModelsResponse.self, from: data) {
                let models = (decoded.models ?? []).map { model in
                    OllamaModel(
                        name: model.name ?? model.model,
                        sizeBytes: model.size ?? 0,
                        vramBytes: model.sizeVRAM ?? 0
                    )
                }
                result = .success(models)
            } else {
                result = .failure(.badResponse)
            }

            DispatchQueue.main.async {
                completion(result)
            }
        }

        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func endpointURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.hasSuffix("/api/ps") {
            path += "/api/ps"
        }
        if !path.hasPrefix("/") {
            path = "/" + path
        }

        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
