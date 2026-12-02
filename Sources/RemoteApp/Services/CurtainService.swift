//
//  CurtainService.swift
//  Remote Control
//
//  Copyright © 2026 Advandz Technologies, LLC.
//

import Foundation

/// Curtain mode: hides the remote computer's physical display (and, where possible,
/// blocks local input) while you control it. Implemented over SSH per OS.
enum CurtainService {
    // Linux / X11: disable physical input devices (not the XTEST device used by VNC servers)
    // and keep DPMS forcing the monitor off until the flag file is removed.
    static let linuxOn = #"""
    export DISPLAY="${DISPLAY:-:0}"
    if [ -z "$XAUTHORITY" ]; then
      for f in "$HOME/.Xauthority" /run/user/$(id -u)/gdm/Xauthority; do [ -f "$f" ] && export XAUTHORITY="$f" && break; done
    fi
    command -v xset >/dev/null 2>&1 || { echo "xset not installed (package x11-xserver-utils)"; exit 3; }
    xset q >/dev/null 2>&1 || { echo "Cannot reach X display $DISPLAY (Wayland sessions are not supported)"; exit 3; }
    FLAG="${TMPDIR:-/tmp}/.remoteapp-curtain-$(id -u)"
    : > "$FLAG"
    if command -v xinput >/dev/null 2>&1; then
      xinput list | grep -E 'slave +(pointer|keyboard)' | grep -v -i xtest | sed -E 's/.*id=([0-9]+).*/\1/' > "$FLAG"
      while read -r id; do xinput disable "$id" 2>/dev/null; done < "$FLAG"
    fi
    xset +dpms
    nohup sh -c "while [ -f '$FLAG' ]; do DISPLAY='$DISPLAY' XAUTHORITY='$XAUTHORITY' xset dpms force off; sleep 2; done" >/dev/null 2>&1 &
    echo "Curtain enabled"
    """#

    // Linux / X11: re-enable the input devices saved in the flag file and remove it, which stops the
    // DPMS loop; wait for the loop's last pass before turning the monitor back on.
    static let linuxOff = #"""
    export DISPLAY="${DISPLAY:-:0}"
    if [ -z "$XAUTHORITY" ]; then
      for f in "$HOME/.Xauthority" /run/user/$(id -u)/gdm/Xauthority; do [ -f "$f" ] && export XAUTHORITY="$f" && break; done
    fi
    FLAG="${TMPDIR:-/tmp}/.remoteapp-curtain-$(id -u)"
    if [ -f "$FLAG" ]; then
      while read -r id; do xinput enable "$id" 2>/dev/null; done < "$FLAG"
      rm -f "$FLAG"
    fi
    sleep 2
    xset dpms force on 2>/dev/null
    echo "Curtain disabled"
    """#

    // Windows: OpenSSH sessions run outside the console session, so schedule a task in the
    // interactive session that broadcasts SC_MONITORPOWER (2 = off, -1 = on).
    static func windowsCommand(on: Bool) -> String {
        let value = on ? 2 : -1
        let ps = "Add-Type -Name M -Namespace W -MemberDefinition '[DllImport(\\\"user32.dll\\\")] public static extern int SendMessage(int h,int m,int w,int l);'; [W.M]::SendMessage(0xFFFF,0x0112,0xF170,\(value))"
        return "schtasks /Create /F /TN RemoteCurtain /SC ONCE /ST 00:00 /IT /TR \"powershell -WindowStyle Hidden -NoProfile -Command \\\"\(ps)\\\"\" >NUL && schtasks /Run /TN RemoteCurtain && schtasks /Delete /F /TN RemoteCurtain >NUL"
    }

    /// Turns curtain mode on or off over SSH. Returns exit code 2 with the reason for unsupported systems.
    @MainActor
    static func set(_ on: Bool, machine: Machine) async -> ProcessResult {
        switch machine.os {
        case .linux:
            return await SSHService.run(machine: machine, command: "sh -c " + SSHService.shellQuote(on ? linuxOn : linuxOff), timeout: 30)
        case .windows:
            return await SSHService.run(machine: machine, command: windowsCommand(on: on), timeout: 30)
        default:
            return ProcessResult(exitCode: 2, stdout: "", stderr: machine.curtainSupport.reason)
        }
    }
}
