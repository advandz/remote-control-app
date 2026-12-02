//
//  BonjourBrowser.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Network

/// Browses Bonjour for remote-access services (screen sharing, SSH, file sharing, RDP) and resolves
/// each one to an IPv4 address, so machines that advertise themselves are found even outside the scanned ranges.
@MainActor
final class BonjourBrowser {
    /// A resolved service instance.
    struct Found {
        var name: String
        var address: String
        var port: Int
        var services: ServiceSet
    }

    /// Bonjour service types to browse, and the service each one implies.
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
    /// "name|type" keys already resolved, so repeated browse updates don't reconnect.
    private var resolved = Set<String>()
    /// Addresses found so far; the scanner keeps these online even if no port probe answered.
    private(set) var foundAddresses: [String] = []
    private let onFound: (Found) -> Void

    init(onFound: @escaping (Found) -> Void) { self.onFound = onFound }

    /// Starts one browser per service type on the main queue.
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

    /// Cancels all browsers and in-flight resolutions.
    func stop() {
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        resolving.forEach { $0.cancel() }
        resolving.removeAll()
    }

    /// Resolves a service endpoint to an address. Network.framework has no plain "resolve" call, so this
    /// opens a TCP connection and reads the remote address from the connected path.
    private func resolve(_ endpoint: NWEndpoint, service: ServiceSet) {
        guard case let .service(name, type, _, _) = endpoint else { return }
        let key = "\(name)|\(type)"
        guard !resolved.contains(key) else { return }
        resolved.insert(key)

        // Force IPv4: the rest of the app (scanning, ARP, Wake-on-LAN) works with IPv4 addresses.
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
                    // Drop any "%en0" interface scope suffix.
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
        // Give up on services that never become reachable.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak conn] in conn?.cancel() }
    }
}
