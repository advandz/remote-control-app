//
//  VNCDisplayView.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import AppKit
import SwiftUI

/// AppKit view that renders the remote framebuffer and forwards input.
final class VNCDisplayView: NSView {
    weak var session: VNCSession?
    var inputEnabled = false {
        didSet { if !inputEnabled { releaseAllKeys() } }
    }
    var captureShortcuts = true
    var commandAsControl = false
    var scaleToFit = true { didSet { needsLayout = true } }

    private var buttonMask: UInt8 = 0
    private var pressedKeys: [UInt16: UInt32] = [:]
    private var pressedModifiers: Set<UInt16> = []
    private var scrollAccumulator: CGFloat = 0
    private var trackingArea: NSTrackingArea?
    private let imageLayer = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { inputEnabled }
    override var isFlipped: Bool { true }

    func display(image: CGImage) {
        imageLayer.contents = image
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let ta = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    // MARK: - Geometry

    private var contentRect: CGRect {
        guard let size = session?.framebufferSize, size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    private func remotePoint(_ event: NSEvent) -> (Int, Int)? {
        guard let size = session?.framebufferSize, size.width > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let r = contentRect
        let x = (p.x - r.minX) / r.width * size.width
        let y = (p.y - r.minY) / r.height * size.height
        return (Int(min(max(0, x), size.width - 1)), Int(min(max(0, y), size.height - 1)))
    }

    private func sendPointer(_ event: NSEvent) {
        guard inputEnabled, let (x, y) = remotePoint(event) else { return }
        session?.connection?.sendPointer(x: x, y: y, buttons: buttonMask)
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        if inputEnabled { window?.makeFirstResponder(self) }
        buttonMask |= 1
        sendPointer(event)
    }
    override func mouseUp(with event: NSEvent) { buttonMask &= ~1; sendPointer(event) }
    override func rightMouseDown(with event: NSEvent) { buttonMask |= 4; sendPointer(event) }
    override func rightMouseUp(with event: NSEvent) { buttonMask &= ~4; sendPointer(event) }
    override func otherMouseDown(with event: NSEvent) { buttonMask |= 2; sendPointer(event) }
    override func otherMouseUp(with event: NSEvent) { buttonMask &= ~2; sendPointer(event) }
    override func mouseMoved(with event: NSEvent) { sendPointer(event) }
    override func mouseDragged(with event: NSEvent) { sendPointer(event) }
    override func rightMouseDragged(with event: NSEvent) { sendPointer(event) }
    override func otherMouseDragged(with event: NSEvent) { sendPointer(event) }

    override func scrollWheel(with event: NSEvent) {
        guard inputEnabled, let (x, y) = remotePoint(event), let conn = session?.connection else { return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 12 : event.scrollingDeltaY
        let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX / 12 : event.scrollingDeltaX
        scrollAccumulator += dy
        while abs(scrollAccumulator) >= 1 {
            let bit: UInt8 = scrollAccumulator > 0 ? 8 : 16
            conn.sendPointer(x: x, y: y, buttons: buttonMask | bit)
            conn.sendPointer(x: x, y: y, buttons: buttonMask)
            scrollAccumulator += scrollAccumulator > 0 ? -1 : 1
        }
        if abs(dx) >= 1 {
            let bit: UInt8 = dx > 0 ? 32 : 64
            conn.sendPointer(x: x, y: y, buttons: buttonMask | bit)
            conn.sendPointer(x: x, y: y, buttons: buttonMask)
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard inputEnabled, let sym = KeySymMap.keysym(for: event) else { return }
        pressedKeys[event.keyCode] = sym
        session?.connection?.sendKey(sym, down: true)
    }

    override func keyUp(with event: NSEvent) {
        guard inputEnabled else { return }
        let sym = pressedKeys.removeValue(forKey: event.keyCode) ?? KeySymMap.keysym(for: event)
        if let sym { session?.connection?.sendKey(sym, down: false) }
    }

    override func flagsChanged(with event: NSEvent) {
        guard inputEnabled, let (sym, flag) = KeySymMap.modifier(keyCode: event.keyCode, commandAsControl: commandAsControl) else { return }
        let down: Bool
        if event.keyCode == 57 {
            down = event.modifierFlags.contains(.capsLock)
            session?.connection?.sendKey(sym, down: true)
            session?.connection?.sendKey(sym, down: false)
            _ = down
            return
        }
        down = event.modifierFlags.contains(flag) && !pressedModifiers.contains(event.keyCode)
        if down { pressedModifiers.insert(event.keyCode) } else { pressedModifiers.remove(event.keyCode) }
        session?.connection?.sendKey(sym, down: down)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard inputEnabled, captureShortcuts, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        if event.type == .keyDown {
            keyDown(with: event)
            // Key-up for command shortcuts is often not delivered; synthesize it.
            if let sym = pressedKeys.removeValue(forKey: event.keyCode) {
                session?.connection?.sendKey(sym, down: false)
            }
            return true
        }
        return false
    }

    override func resignFirstResponder() -> Bool {
        releaseAllKeys()
        return super.resignFirstResponder()
    }

    func releaseAllKeys() {
        guard let conn = session?.connection else { pressedKeys.removeAll(); pressedModifiers.removeAll(); return }
        for (_, sym) in pressedKeys { conn.sendKey(sym, down: false) }
        for code in pressedModifiers {
            if let (sym, _) = KeySymMap.modifier(keyCode: code, commandAsControl: commandAsControl) { conn.sendKey(sym, down: false) }
        }
        pressedKeys.removeAll()
        pressedModifiers.removeAll()
        if buttonMask != 0 { buttonMask = 0 }
    }

    /// Sends a key combination, e.g. Ctrl-Alt-Delete.
    func sendCombo(_ syms: [UInt32]) {
        guard let conn = session?.connection else { return }
        for s in syms { conn.sendKey(s, down: true) }
        for s in syms.reversed() { conn.sendKey(s, down: false) }
    }
}

/// SwiftUI wrapper.
struct VNCDisplay: NSViewRepresentable {
    let session: VNCSession
    var inputEnabled: Bool
    var captureShortcuts: Bool = true

    func makeNSView(context: Context) -> VNCDisplayView {
        let v = VNCDisplayView(frame: .zero)
        v.session = session
        session.attach(view: v)
        v.inputEnabled = inputEnabled
        v.captureShortcuts = captureShortcuts
        v.commandAsControl = session.commandAsControl
        return v
    }

    func updateNSView(_ v: VNCDisplayView, context: Context) {
        v.inputEnabled = inputEnabled
        v.captureShortcuts = captureShortcuts
        v.commandAsControl = session.commandAsControl
        if inputEnabled, v.window?.firstResponder !== v {
            DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        }
    }
}
