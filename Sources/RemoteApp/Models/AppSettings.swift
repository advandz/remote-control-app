//
//  AppSettings.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation
import Observation

@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let d = UserDefaults.standard

    var scanTimeout: Double { didSet { d.set(scanTimeout, forKey: "scanTimeout") } }
    var scanConcurrency: Int { didSet { d.set(scanConcurrency, forKey: "scanConcurrency") } }
    var customRanges: String { didSet { d.set(customRanges, forKey: "customRanges") } }
    var useBonjour: Bool { didSet { d.set(useBonjour, forKey: "useBonjour") } }
    var extraPorts: String { didSet { d.set(extraPorts, forKey: "extraPorts") } }

    var preferZRLE: Bool { didSet { d.set(preferZRLE, forKey: "preferZRLE") } }
    var syncClipboard: Bool { didSet { d.set(syncClipboard, forKey: "syncClipboard") } }
    var captureShortcuts: Bool { didSet { d.set(captureShortcuts, forKey: "captureShortcuts") } }
    var commandAsControlForPC: Bool { didSet { d.set(commandAsControlForPC, forKey: "commandAsControlForPC") } }
    var observeInterval: Double { didSet { d.set(observeInterval, forKey: "observeInterval") } }

    var sshStrictHostKeys: Bool { didSet { d.set(sshStrictHostKeys, forKey: "sshStrictHostKeys") } }
    var batchTimeout: Double { didSet { d.set(batchTimeout, forKey: "batchTimeout") } }
    var batchConcurrency: Int { didSet { d.set(batchConcurrency, forKey: "batchConcurrency") } }

    init() {
        d.register(defaults: [
            "scanTimeout": 0.6, "scanConcurrency": 48, "customRanges": "", "useBonjour": true, "extraPorts": "",
            "preferZRLE": true, "syncClipboard": true, "captureShortcuts": true, "commandAsControlForPC": true,
            "observeInterval": 1.0, "sshStrictHostKeys": false, "batchTimeout": 120.0, "batchConcurrency": 16
        ])
        scanTimeout = d.double(forKey: "scanTimeout")
        scanConcurrency = d.integer(forKey: "scanConcurrency")
        customRanges = d.string(forKey: "customRanges") ?? ""
        useBonjour = d.bool(forKey: "useBonjour")
        extraPorts = d.string(forKey: "extraPorts") ?? ""
        preferZRLE = d.bool(forKey: "preferZRLE")
        syncClipboard = d.bool(forKey: "syncClipboard")
        captureShortcuts = d.bool(forKey: "captureShortcuts")
        commandAsControlForPC = d.bool(forKey: "commandAsControlForPC")
        observeInterval = d.double(forKey: "observeInterval")
        sshStrictHostKeys = d.bool(forKey: "sshStrictHostKeys")
        batchTimeout = d.double(forKey: "batchTimeout")
        batchConcurrency = d.integer(forKey: "batchConcurrency")
    }
}
