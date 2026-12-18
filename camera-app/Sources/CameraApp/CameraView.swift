import PhotosUI
import SwiftUI

struct CameraView: View {
    var switchToHistory: () -> Void

    @StateObject private var camera = CameraManager()
    @State private var editorSeed: EditorSeed?
    @State private var batchSeed: BatchSeed?
    @State private var pickerItems: [PhotosPickerItem] = []

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            VStack {
                Spacer()
                HStack(alignment: .center) {
                    PhotosPicker(selection: $pickerItems,
                                 maxSelectionCount: BatchSendView.maxCount,
                                 matching: .images) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(Color.white.opacity(0.15), in: Circle())
                    }
                    .frame(maxWidth: .infinity)

                    Button {
                        if let image = camera.captureStill() {
                            editorSeed = EditorSeed(image: image)
                        }
                    } label: {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 76, height: 76)
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.6), lineWidth: 3)
                                    .frame(width: 90, height: 90)
                            )
                    }
                    .frame(maxWidth: .infinity)

                    Color.clear
                        .frame(width: 56, height: 56)
                        .frame(maxWidth: .infinity)
                }
                .padding(.bottom, 28)
            }

            if let message = camera.errorMessage {
                VStack {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.white)
                        .padding(12)
                        .background(Color.red.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                        .padding()
                    Spacer()
                }
            }
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var images: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        images.append(image.normalizedOrientation())
                    }
                }
                pickerItems = []
                if images.count == 1 {
                    editorSeed = EditorSeed(image: images[0])
                } else if images.count > 1 {
                    batchSeed = BatchSeed(images: images)
                }
            }
        }
        .fullScreenCover(item: $editorSeed) { seed in
            EditorView(image: seed.image) {
                switchToHistory()
            }
        }
        .fullScreenCover(item: $batchSeed) { seed in
            BatchSendView(initialImages: seed.images) {
                switchToHistory()
            }
        }
    }
}

private struct EditorSeed: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct BatchSeed: Identifiable {
    let id = UUID()
    let images: [UIImage]
}
