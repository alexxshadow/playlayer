import SwiftUI

struct Panel: View {
    let room: Room
    @Bindable var layer: Layer
    @Environment(\.physicalMetrics) private var metrics

    var body: some View {
        let size = metrics.convert(CGSize(width: CGFloat(layer.record.size.x), height: CGFloat(layer.record.size.y)), from: .meters)
        let scale = min(size.width / 520, size.height / 320, 1.65)
        ZStack {
            if let content = layer.record.content {
                let revision = layer.revision
                Group {
                    if case .solid = content {
                        Color.clear.allowsHitTesting(false)
                    } else if case .image(let id) = content {
                        LayerImage(file: room.archive.imageURL(id)) { room.revealed(layer, revision: revision) }
                    } else {
                        LayerWebView(content: content, onReady: { room.revealed(layer, revision: revision) }) {
                            room.edit(layer, listen: false, refining: false)
                            layer.message = "Couldn’t open this layer. Try another."
                        }
                        .padding(.bottom, 60)
                    }
                }
                .id(layer.revision)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(!layer.editing && layer.record.depth == nil)
                .accessibilityHidden(layer.editing)
            }
            if layer.editing || layer.record.content == nil {
                if layer.record.content != nil { Color.black.opacity(0.65) }
                Composer(room: room, layer: layer)
            }
        }
        .frame(width: size.width / scale, height: size.height / scale)
        .overlay(alignment: .top) {
            if !layer.editing {
                HStack {
                    Button { room.edit(layer) } label: { Image(systemName: "wand.and.stars") }
                        .accessibilityLabel("Refine creation")
                    Spacer()
                    Button { room.remove(layer.id) } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Remove layer")
                }
                .tint(.black.opacity(0.5))
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.white)
                .padding(12)
            }
        }
        .clipShape(.rect(cornerRadius: 26))
        .glassBackgroundEffect(in: .rect(cornerRadius: 26), displayMode: photo || (layer.record.depth != nil && !layer.editing) ? .never : .always)
        .scaleEffect(scale)
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(!room.addingLayer)
        .opacity(room.addingLayer ? 0.4 : 1)
    }

    private var photo: Bool {
        if case .image = layer.record.content { return true }
        return false
    }
}

private struct LayerImage: View {
    let file: URL
    var onReady: () -> Void = {}
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                PhotoFill(image: image)
                    .onAppear(perform: onReady)
            } else if failed {
                Text("Can’t open this image. Choose another layer.")
            } else {
                ProgressView()
            }
        }
        .task(id: file) {
            image = UIImage(contentsOfFile: file.path)
            failed = image == nil
        }
    }
}

struct PhotoFill: View {
    let image: UIImage

    var body: some View {
        GeometryReader { box in
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: box.size.width, height: box.size.height)
                .clipped()
        }
    }
}

struct Composer: View {
    let room: Room
    @Bindable var layer: Layer
    @FocusState private var typing: Bool

    var body: some View {
        let speech = layer.speech
        ZStack {
            if layer.generating {
                VStack(spacing: 20) {
                    Text(layer.waiting ? "Waiting…" : layer.refining ? "Refining…" : "Creating…")
                        .font(.headline)
                    LoadingBar()
                    Button("Cancel") { layer.cancel() }
                }
            } else {
                if speech.busy {
                    Label(layer.record.depth == nil ? speech.notice : "3D object · " + speech.notice, systemImage: "waveform")
                        .foregroundStyle(Color.ember).offset(y: -68)
                } else {
                    TextField(layer.refining ? "What would you change?" : layer.record.depth == nil ? "Describe your idea" : "Describe a 3D object", text: $layer.prompt)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("idea")
                        .focused($typing)
                        .onSubmit { room.submit(layer) }
                        .frame(maxWidth: 480).padding(.horizontal, 40)
                        .offset(y: -72)
                }

                Button(layer.refining ? "Refine" : "Create") {
                    if speech.listening { speech.create() }
                    else { room.submit(layer) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.ember).foregroundStyle(.black)
                .controlSize(.large).font(.title2.bold())
                .disabled(!speech.listening && (speech.busy || layer.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

                Button {
                    if speech.busy {
                        speech.stop()
                        typing = true
                    } else {
                        typing = false
                        room.listen(to: layer)
                    }
                } label: {
                    Image(systemName: speech.busy ? "keyboard" : "mic.fill")
                }
                .accessibilityLabel(speech.busy ? "Type instead" : "Dictate")
                .offset(y: 68)
                if !speech.busy && (!speech.notice.isEmpty || !layer.message.isEmpty) {
                    Text(speech.notice.isEmpty ? layer.message : speech.notice)
                        .font(.subheadline).multilineTextAlignment(.center)
                        .padding(.horizontal, 24).frame(maxWidth: 510).offset(y: 121)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if !layer.generating, let reference = room.reference(for: layer) {
                Button { layer.usePrevious = false } label: {
                    Label(reference.title, systemImage: "xmark.circle")
                }
                .accessibilityLabel("Remove reference · " + reference.title)
                .controlSize(.small).padding(12)
            } else if layer.refining && !layer.generating {
                Button("Start over") {
                    let listening = layer.speech.busy
                    layer.speech.stop()
                    layer.refining = false
                    layer.prompt = ""
                    layer.message = ""
                    if listening { room.listen(to: layer) }
                }.padding(12)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { room.closeComposer(layer) } label: { Image(systemName: "xmark") }
                .accessibilityLabel(layer.record.content == nil ? "Remove layer" : "Back")
                .padding(12)
        }
        .task { await WebGuard.shared.prewarm() }
        .onDisappear { speech.stop() }
    }
}

private struct LoadingBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moving = false

    var body: some View {
        GeometryReader { box in
            Capsule().fill(.white.opacity(0.18))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.ember)
                        .frame(width: box.size.width * 0.34)
                        .offset(x: box.size.width * (reduceMotion ? 0.33 : moving ? 0.66 : 0))
                }
        }
        .frame(maxWidth: 320, maxHeight: 8)
        .padding(.horizontal, 48)
        .accessibilityElement()
        .accessibilityLabel("Generation in progress")
        .accessibilityIdentifier("generationBar")
        .onAppear {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { moving = true }
            }
        }
    }
}
