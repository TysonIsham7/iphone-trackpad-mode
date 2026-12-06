import SwiftUI
import UIKit

struct RootView: View {
    @ObservedObject var model: SessionModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var wantsBluetoothRestore = false

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack(alignment: .topLeading) {
                surface
                    .ignoresSafeArea()
                ModeRail(mode: model.mode, landscape: landscape) { model.setMode($0) }
                    .padding(.top, landscape ? 8 : 12)
                    .padding(.leading, landscape ? 18 : 8)
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        // The bottom edge stays with iOS (home, app switcher). Do not defer it.
        .sheet(isPresented: $model.showExitSheet) {
            ExitSheet(model: model)
                .presentationDetents([.height(220)])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                wantsBluetoothRestore = true
            }
            if phase == .active {
                if wantsBluetoothRestore {
                    wantsBluetoothRestore = false
                    model.restoreBluetoothLink()
                }
                model.resumeInput()
            } else {
                model.pauseInput()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            model.pauseInput()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if scenePhase == .active {
                model.resumeInput()
            }
        }
    }

    @ViewBuilder
    private var surface: some View {
        switch model.mode {
        case .home:
            PairingView(model: model)
        case .keyboard:
            KeyboardSurface(model: model)
        case .trackpad:
            TrackpadSurface(model: model)
        }
    }
}

struct ModeRail: View {
    var mode: SessionModel.Mode
    var landscape: Bool
    var select: (SessionModel.Mode) -> Void

    var body: some View {
        let buttons = HStackOrVStack(landscape: landscape) {
            railButton(.home, symbol: "house", label: "Home")
            railButton(.keyboard, symbol: "keyboard", label: "Keyboard")
            railButton(.trackpad, symbol: "hand.draw", label: "Trackpad")
        }
        buttons
            .padding(3)
            .background(Color.white.opacity(0.14), in: Capsule())
    }

    private func railButton(_ target: SessionModel.Mode, symbol: String, label: String) -> some View {
        Button {
            select(target)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(mode == target ? Color.white : Color.white.opacity(0.45))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Vertical in portrait, horizontal in landscape. The rail is the only chrome.
private struct HStackOrVStack<Content: View>: View {
    var landscape: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        if landscape {
            HStack(spacing: 0, content: content)
        } else {
            VStack(spacing: 0, content: content)
        }
    }
}

struct PairingView: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Sign in")
                    .font(.system(size: 28, weight: .semibold))
                Text("Pair this phone with a Mac. The name and the 6-digit code have to match. The code never leaves this phone; it only confirms the encrypted link.")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.72))

                HStack(spacing: 8) {
                    choice("Network", active: model.linkChoice == .localNetwork) {
                        model.useLocalNetwork()
                    }
                    choice("Address", active: isAddress) {
                        model.linkChoice = .address(host: model.manualHost, port: LinkConstants.port)
                    }
                    choice("Bluetooth", active: model.linkChoice == .bluetooth) {
                        model.useBluetooth()
                    }
                }

                if case .address = model.linkChoice {
                    TextField("Host or address", text: $model.manualHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    Button("Connect") { model.connectAddress() }
                        .buttonStyle(QuietButton())
                } else if model.linkChoice == .bluetooth {
                    Text("Bluetooth uses a private service, not the system keyboard service. The Mac helper has to be running.")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.6))
                } else if model.linkChoice == .localNetwork {
                    if model.macs.isEmpty {
                        Text("No Macs yet. Open the menu-bar helper on the Mac, on the same network.")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.6))
                    } else {
                        ForEach(model.macs) { mac in
                            Button {
                                model.select(mac)
                            } label: {
                                HStack {
                                    Text(mac.name)
                                    Spacer()
                                    if model.macName == mac.name {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .buttonStyle(QuietButton())
                        }
                    }
                }

                if !model.macName.isEmpty {
                    Text(model.macName)
                        .font(.system(size: 20, weight: .medium))
                }

                TextField("Code", text: $model.code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 28, weight: .medium, design: .monospaced))
                    .padding(12)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: model.code) { _, value in
                        let cleaned = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                        if cleaned != value {
                            model.code = cleaned
                        }
                    }

                Button("Confirm code") { model.confirmPair() }
                    .buttonStyle(QuietButton())

                Text(model.status)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.7))

                if model.paired {
                    Text("Encrypted link to \(model.macName).")
                        .font(.system(size: 15, weight: .medium))
                }

                Button("Check system HID (debug)") { model.probeHID() }
                    .font(.system(size: 13, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                if !model.hidLog.isEmpty {
                    Text(model.hidLog)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                        .textSelection(.enabled)
                }
            }
            .padding(.leading, 52)
            .padding(.trailing, 20)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.black)
    }

    private var isAddress: Bool {
        if case .address = model.linkChoice { return true }
        return false
    }

    private func choice(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? Color.white.opacity(0.18) : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
            .buttonStyle(.plain)
    }
}

struct ExitSheet: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        VStack(spacing: 12) {
            Button("Keyboard") {
                model.showExitSheet = false
                model.setMode(.keyboard)
            }
            .buttonStyle(QuietButton())
            Button("Switch Mac") {
                model.disconnect()
            }
            .buttonStyle(QuietButton())
            Button("Quit") {
                model.disconnect()
            }
            .buttonStyle(QuietButton())
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}

private struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.white.opacity(configuration.isPressed ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
    }
}
