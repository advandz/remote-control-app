//
//  KeySymMap.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import AppKit

/// Maps macOS key events to X11 keysyms as used by RFB KeyEvent messages.
enum KeySymMap {
    /// Virtual key codes for keys that don't produce a usable character, mapped to their keysyms.
    static let special: [UInt16: UInt32] = [
        36: 0xff0d,   // Return
        76: 0xff8d,   // Keypad Enter
        48: 0xff09,   // Tab
        51: 0xff08,   // Delete (BackSpace)
        117: 0xffff,  // Forward Delete
        53: 0xff1b,   // Escape
        123: 0xff51, 124: 0xff53, 125: 0xff54, 126: 0xff52, // arrows L R D U
        115: 0xff50,  // Home
        119: 0xff57,  // End
        116: 0xff55,  // Page Up
        121: 0xff56,  // Page Down
        114: 0xff63,  // Help / Insert
        122: 0xffbe, 120: 0xffbf, 99: 0xffc0, 118: 0xffc1, 96: 0xffc2, 97: 0xffc3,
        98: 0xffc4, 100: 0xffc5, 101: 0xffc6, 109: 0xffc7, 103: 0xffc8, 111: 0xffc9, // F1–F12
        105: 0xffca, 107: 0xffcb, 113: 0xffcc, 106: 0xffcd, 64: 0xffce, 79: 0xffcf, 80: 0xffd0, // F13–F19
        // Keypad 0–9, then . * + / - = and Clear (sent as Num_Lock)
        82: 0xffb0, 83: 0xffb1, 84: 0xffb2, 85: 0xffb3, 86: 0xffb4, 87: 0xffb5,
        88: 0xffb6, 89: 0xffb7, 91: 0xffb8, 92: 0xffb9,
        65: 0xffae, 67: 0xffaa, 69: 0xffab, 75: 0xffaf, 78: 0xffad, 81: 0xffbd, 71: 0xff7f
    ]

    /// Modifier key codes → (keysym, flag) pairs.
    /// With `commandAsControl`, Command is sent as Control (useful for Windows/Linux hosts).
    static func modifier(keyCode: UInt16, commandAsControl: Bool) -> (UInt32, NSEvent.ModifierFlags)? {
        switch keyCode {
        case 56: return (0xffe1, .shift)    // Shift_L
        case 60: return (0xffe2, .shift)    // Shift_R
        case 59: return (0xffe3, .control)  // Control_L
        case 62: return (0xffe4, .control)  // Control_R
        case 58: return (0xffe9, .option)   // Alt_L
        case 61: return (0xffea, .option)   // Alt_R
        case 55: return (commandAsControl ? 0xffe3 : 0xffeb, .command)  // Super_L
        case 54: return (commandAsControl ? 0xffe4 : 0xffec, .command)  // Super_R
        case 57: return (0xffe5, .capsLock)
        default: return nil
        }
    }

    /// Keysym for a key event: special keys by key code, everything else by its unmodified character.
    static func keysym(for event: NSEvent) -> UInt32? {
        if let s = special[event.keyCode] { return s }
        guard let chars = event.charactersIgnoringModifiers, let scalar = chars.unicodeScalars.first else { return nil }
        return keysym(for: scalar)
    }

    /// Keysym for a character. Control characters map to their function keysyms,
    /// Latin-1 maps directly, and anything else uses the X11 Unicode range (0x01000000 + code point).
    static func keysym(for scalar: Unicode.Scalar) -> UInt32 {
        let v = scalar.value
        switch v {
        case 0x0d, 0x03: return 0xff0d
        case 0x09: return 0xff09
        case 0x1b: return 0xff1b
        case 0x7f, 0x08: return 0xff08
        case 0x20...0x7e, 0xa0...0xff: return v
        default: return 0x0100_0000 + v
        }
    }
}
