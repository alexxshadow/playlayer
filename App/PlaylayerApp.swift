import SwiftUI
import RealityKit

@main
struct PlaylayerApp: App {
    @State private var room: Room

    init() {
        WallTarget.registerComponent()
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-isolated-test") {
            _room = State(initialValue: Room(archive: Archive(folder: .temporaryDirectory.appending(path: UUID().uuidString))))
            return
        }
        #endif
        _room = State(initialValue: Room())
    }

    var body: some SwiftUI.Scene {
        ImmersiveSpace(id: "walls") {
            RoomView(room: room)
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
        WindowGroup(id: "home") {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-composer-test") {
                ComposerTest(room: room)
            } else {
                Home(room: room)
            }
            #else
            Home(room: room)
            #endif
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 340, height: 108)
    }
}

extension Color {
    static let ember = Color(red: 1, green: 0.73, blue: 0.43)
}

struct Home: View {
    let room: Room
    @Environment(\.openImmersiveSpace) private var open
    @Environment(\.dismissWindow) private var dismiss
    @State private var settings = false
    @State private var launchError = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    room.launching = true
                    Task {
                        let result = await open(id: "walls")
                        room.launching = false
                        switch result {
                        case .opened: dismiss(id: "home")
                        case .userCancelled: break
                        default: launchError = true
                        }
                    }
                } label: {
                    Label(room.launching ? "Opening…" : "Open room", systemImage: "viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .tint(.ember).buttonStyle(.borderedProminent).foregroundStyle(.black)
                .disabled(room.launching || room.opened)
                .accessibilityIdentifier("openRoom")
                Button { settings.toggle() } label: {
                    Image(systemName: settings ? "xmark" : "desktopcomputer")
                }.accessibilityLabel(settings ? "Done" : "Mac settings")
            }
            if settings { MacSettings(room: room) }
            if launchError { Text("Close any other immersive experience and try again.") }
        }
        .padding(22)
        .frame(width: settings ? 400 : 340)
    }
}

private struct MacSettings: View {
    let room: Room
    @State private var address = ""
    @State private var status = "Connect"

    var body: some View {
        VStack(spacing: 12) {
            TextField("Mac.local or private IP", text: $address)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .textFieldStyle(.roundedBorder)
                .onChange(of: address) { status = "Connect" }
                .disabled(status == "Checking…")
            Button(status) {
                room.mac = address
                status = "Checking…"
                Task { status = await MacRelay(name: address).check() ? "Mac connected" : "Mac unavailable · Retry" }
            }.disabled(!MacAddress.valid(address) || status == "Checking…")
        }
        .onAppear { address = room.mac }
    }
}

struct Tools: View {
    let room: Room
    let exit: () -> Void
    @State private var clearing = false
    @State private var settings = false

    var body: some View {
        VStack(spacing: 10) {
            if settings {
                MacSettings(room: room)
                    .padding(18).frame(width: 360)
                    .glassBackgroundEffect(in: .rect(cornerRadius: 30))
            }
            HStack(spacing: 8) {
                if clearing {
                    Button("Keep") { clearing = false }
                    Button("Clear all", role: .destructive) {
                        for id in Array(room.layers.keys) { room.remove(id) }
                        clearing = false
                    }
                } else {
                    if !room.error.isEmpty || !room.feedback.isEmpty || room.needsSurface || room.layers.isEmpty || !room.hasWall || room.addingLayer {
                        Text(!room.error.isEmpty ? room.error : room.feedback.isEmpty ? room.scanStatus : room.feedback)
                            .frame(maxWidth: 310).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                    }
                    if !room.layers.isEmpty {
                        Button { room.setAddingLayer(!room.addingLayer) } label: {
                            Image(systemName: room.addingLayer ? "xmark" : "plus")
                        }.accessibilityLabel(room.addingLayer ? "Cancel drawing" : "Add layer")
                        Button { clearing = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Clear layers")
                    }
                    Button { settings.toggle() } label: {
                        Image(systemName: "desktopcomputer")
                    }.accessibilityLabel("Mac settings").tint(settings ? .ember : nil)
                    Button(action: exit) { Image(systemName: "rectangle.portrait.and.arrow.right") }
                        .accessibilityLabel("Leave room").accessibilityIdentifier("leaveRoom")
                }
            }
            .padding(8).glassBackgroundEffect(in: .capsule)
        }
    }
}
