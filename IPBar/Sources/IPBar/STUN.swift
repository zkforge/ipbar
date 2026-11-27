import Foundation
import Network
import Darwin

struct CheckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum STUNResult: Equatable {
    case address(String)
    case timeout
}

// All connection callbacks and the timeout run on one queue; the continuation
// is consumed once, including when cancellation follows a successful reply.
final class STUNQuery: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.ipbar.stun.\(UUID().uuidString)")
    private let connection: NWConnection
    private let transaction = (0..<12).map { _ in UInt8.random(in: 0...255) }
    private var continuation: CheckedContinuation<STUNResult, Error>?
    private var deadline: DispatchWorkItem?
    private var retries: [DispatchWorkItem] = []

    init(host: String, port: UInt16) {
        let parameters = NWParameters.udp
        // Compare IPv4 to the primary IPv4 exit; IPv6 is checked separately.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
    }

    func run() async throws -> STUNResult {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.continuation = continuation
                let deadline = DispatchWorkItem { self.finish(.success(.timeout)) }
                self.deadline = deadline
                self.queue.asyncAfter(deadline: .now() + 4, execute: deadline)
                self.connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        self.send()
                        self.receive()
                        for delay in [0.5, 1.5, 3.5] {
                            let retry = DispatchWorkItem { self.send() }
                            self.retries.append(retry)
                            self.queue.asyncAfter(deadline: .now() + delay, execute: retry)
                        }
                    case .failed(let error): self.finish(.failure(error))
                    default: break
                    }
                }
                self.connection.start(queue: self.queue)
            }
        }
    }

    private func send() {
        guard continuation != nil else { return }
        let bytes: [UInt8] = [0, 1, 0, 0, 0x21, 0x12, 0xa4, 0x42] + transaction
        connection.send(content: Data(bytes), completion: .contentProcessed { error in
            if let error { self.finish(.failure(error)) }
        })
    }

    private func receive() {
        connection.receiveMessage { data, _, _, error in
            if let error { self.finish(.failure(error)); return }
            if let data {
                do {
                    if let address = try Self.parse(data, transaction: self.transaction) {
                        self.finish(.success(.address(address)))
                        return
                    }
                } catch { self.finish(.failure(error)); return }
            }
            if self.continuation != nil { self.receive() }
        }
    }

    private func finish(_ result: Result<STUNResult, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel()
        deadline = nil
        retries.forEach { $0.cancel() }
        retries.removeAll()
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }

    // nil means an unrelated datagram. Malformed replies to this transaction
    // are errors, never evidence that UDP is blocked.
    static func parse(_ data: Data, transaction: [UInt8]) throws -> String? {
        let bytes = Array(data)
        guard bytes.count >= 20, Array(bytes[4..<8]) == [0x21, 0x12, 0xa4, 0x42],
              Array(bytes[8..<20]) == transaction else { return nil }
        guard bytes[0] == 1, bytes[1] == 1 else {
            throw CheckError(message: "STUN 服务器返回错误")
        }
        let length = Int(bytes[2]) << 8 | Int(bytes[3])
        guard length % 4 == 0, bytes.count >= 20 + length else {
            throw CheckError(message: "STUN 响应不完整")
        }
        var offset = 20
        let end = 20 + length
        var mapped: String?
        var xorMapped: String?
        while offset + 4 <= end {
            let type = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            let size = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let start = offset + 4
            guard start + size <= end else { throw CheckError(message: "STUN 属性长度错误") }
            if type == 0x0020 || type == 0x0001 {
                guard size >= 4 else { throw CheckError(message: "STUN 地址缺失") }
                let family = bytes[start + 1]
                let count = family == 1 ? 4 : family == 2 ? 16 : 0
                guard count > 0, size == count + 4 else {
                    throw CheckError(message: "STUN 地址格式错误")
                }
                var address = Array(bytes[(start + 4)..<(start + 4 + count)])
                if type == 0x0020 {
                    let mask: [UInt8] = [0x21, 0x12, 0xa4, 0x42] + transaction
                    for index in 0..<count { address[index] ^= mask[index] }
                }
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                let value = address.withUnsafeBytes { pointer -> String in
                    inet_ntop(family == 1 ? AF_INET : AF_INET6, pointer.baseAddress!, &buffer, socklen_t(buffer.count))
                    return String(cString: buffer)
                }
                if type == 0x0020 { xorMapped = value } else { mapped = value }
            }
            offset = start + ((size + 3) & ~3)
            guard offset <= end else { throw CheckError(message: "STUN 属性填充错误") }
        }
        guard let result = xorMapped ?? mapped else { throw CheckError(message: "STUN 未返回映射地址") }
        return result
    }
}
