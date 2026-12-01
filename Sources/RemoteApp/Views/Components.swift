//
//  Components.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import SwiftUI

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

struct ServiceBadges: View {
    var services: ServiceSet
    var compact = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(services.labels, id: \.0) { label, symbol in
                Label(label, systemImage: symbol)
                    .labelStyle(.titleOnly)
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .glassEffect(.regular.tint(tint(label).opacity(0.35)), in: .capsule)
            }
        }
    }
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

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var symbol: String = "checkmark.circle"
    var isError = false
}

@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()
    var current: Toast?

    func show(_ text: String, symbol: String = "checkmark.circle", error: Bool = false) {
        let t = Toast(text: text, symbol: error ? "exclamationmark.triangle" : symbol, isError: error)
        current = t
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            if current?.id == t.id { current = nil }
        }
    }
}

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
    static func lastSeenText(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
}
