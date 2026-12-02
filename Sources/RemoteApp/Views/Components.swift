//
//  Components.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI

/// A small green/grey dot showing whether a machine is reachable.
struct StatusDot: View {
    var online: Bool
    var body: some View {
        Circle()
            .fill(online ? Color.green : Color.secondary.opacity(0.35))
            .frame(width: 8, height: 8)
            .shadow(color: online ? .green.opacity(0.6) : .clear, radius: 3)
            .accessibilityLabel(online ? Text("Online") : Text("Offline"))
    }
}

/// Capsule badges for the remote services (ARD, VNC, SSH, RDP) a machine offers.
struct ServiceBadges: View {
    var services: ServiceSet
    var compact = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(services.labels, id: \.0) { label, symbol in
                Label(label, systemImage: symbol)
                    .labelStyle(.titleOnly)
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .glassEffect(.regular.tint(tint(label).opacity(0.35)), in: .capsule)
            }
        }
    }

    /// Badge colour for a service label, so each protocol is recognisable at a glance.
    func tint(_ l: String) -> Color {
        switch l {
        case "ARD": return .purple
        case "VNC": return .blue
        case "SSH": return .green
        case "RDP": return .cyan
        default: return .gray
        }
    }
}

/// The SF Symbol for a machine's operating system, tinted per OS.
struct OSIcon: View {
    var os: RemoteOS
    var size: CGFloat = 14
    var body: some View {
        Image(systemName: os.symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(os.tint)
            .frame(width: size + 6)
    }
}

/// A floating glass status pill used for scans and transient notices.
struct GlassStatusPill: View {
    var text: String
    var progress: Double?
    var systemImage: String = "dot.radiowaves.left.and.right"
    var onCancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .symbolEffect(.variableColor.iterative, isActive: progress != nil && (progress ?? 1) < 1)
            Text(text).font(.callout.weight(.medium)).lineLimit(1)
            if let progress {
                ProgressView(value: progress).frame(width: 120)
            }
            if let onCancel {
                Button { onCancel() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Stop")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// A short message shown briefly at the top of the main window.
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var symbol: String = "checkmark.circle"
    var isError = false
}

/// App-wide queue of one toast at a time; any view can post a message through `shared`.
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()
    var current: Toast?

    /// Shows `text` for a few seconds. Errors get a warning symbol and red tint.
    func show(_ text: String, symbol: String = "checkmark.circle", error: Bool = false) {
        let t = Toast(text: text, symbol: error ? "exclamationmark.triangle" : symbol, isError: error)
        current = t
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            // Only clear our own toast; a newer one may have replaced it meanwhile.
            if current?.id == t.id { current = nil }
        }
    }
}

/// Renders the current toast from `ToastCenter`; place it in an overlay at the top of a window.
struct ToastOverlay: View {
    var center = ToastCenter.shared
    var body: some View {
        if let t = center.current {
            Label(t.text, systemImage: t.symbol)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular.tint(t.isError ? .red.opacity(0.25) : .clear), in: .capsule)
                .transition(.move(edge: .top).combined(with: .opacity))
                .padding(.top, 12)
        }
    }
}

extension Machine {
    /// Short relative time ("5 min. ago") for when a machine was last seen, or a dash if never.
    static func lastSeenText(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
}
