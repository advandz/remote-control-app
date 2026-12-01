//
//  BonjourBrowser.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Network

/// Browses Bonjour for screen sharing / SSH services and resolves them to IPv4 addresses.
@MainActor
final class BonjourBrowser {
    struct Found {
        var name: String
        var address: String
        var port: Int
        var services: ServiceSet
    }

    static let types: [(String, ServiceSet)] = [
        ("_rfb._tcp", .vnc),
        ("_ssh._tcp", .ssh),
        ("_sftp-ssh._tcp", .ssh),
        ("_smb._tcp", .smb),
        ("_afpovertcp._tcp", .afp),
        ("_rdp._tcp", .rdp)
    ]

    private var browsers: [NWBrowser] = []
    private var resolving: [NWConnection] = []
    private var resolved = Set<String>()
    private(set) var foundAddresses: [String] = []
    private let onFound: (Found) -> Void

    init(onFound: @escaping (Found) -> Void) { self.onFound = onFound }

    func start() {
        for (type, service) in Self.types {
            let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    for r in results { self?.resolve(r.endpoint, service: service) }
                }
            }
            browser.start(queue: .main)
            browsers.append(browser)
        }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        resolving.forEach { $0.cancel() }
        resolving.removeAll()
    }

    private func resolve(_ endpoint: NWEndpoint, service: ServiceSet) {
        guard case let .service(name, type, _, _) = endpoint else { return }
        let key = "\(name)|\(type)"
        guard !resolved.contains(key) else { return }
        resolved.insert(key)

        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let conn = NWConnection(to: endpoint, using: params)
        resolving.append(conn)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let conn else { return }
            switch state {
            case .ready:
                if case let .hostPort(host, port)? = conn.currentPath?.remoteEndpoint {
                    var address = "\(host)"
                    if let pct = address.firstIndex(of: "%") { address = String(address[..<pct]) }
                    if NetworkInterfaceInfo.parseIP(address) != nil {
                        let found = Found(name: name, address: address, port: Int(port.rawValue), services: service)
                        Task { @MainActor in
                            self?.foundAddresses.append(address)
                            self?.onFound(found)
                        }
                    }
                }
                conn.cancel()
            case .failed, .waiting:
                conn.cancel()
            default: break
            }
        }
        conn.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak conn] in conn?.cancel() }
    }
}
