import PhotosUI
import SwiftUI

struct CameraView: View {
    var switchToHistory: () -> Void

    @StateObject private var camera = CameraManager()
    @State private var editorImage: UIImage?
    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            VStack {
                Spacer()
                HStack(alignment: .center) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(Color.white.opacity(0.15), in: Circle())
                    }
                    .frame(maxWidth: .infinity)

                    Button {
                        if let image = camera.captureStill() {
                            editorImage = image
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
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    editorImage = image.normalizedOrientation()
                }
                pickerItem = nil
            }
        }
        .fullScreenCover(item: Binding(
            get: { editorImage.map { EditorSeed(image: $0) } },
            set: { editorImage = $0?.image }
        )) { seed in
            EditorView(image: seed.image) {
                switchToHistory()
            }
        }
    }
}

private struct EditorSeed: Identifiable {
    let id = UUID()
    let image: UIImage
}
