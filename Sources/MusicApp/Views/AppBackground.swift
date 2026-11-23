import SwiftUI

/// 案A「ジャケットが主役」の地を全画面で共有する背景。
/// 再生中のアートワークを強くぼかして全面に敷き、暗く沈める。
/// アートワークがないときは温かみのある黒のグラデーション。
///
/// GeometryReader で親から提案された大きさに固定する。画像を
/// scaledToFill + 無限フレームで置くと、画像の固有サイズが ZStack
/// ごと横に膨らみ、中身（グリッドやタイトル）が拡大表示される
/// 不具合があったため（2026-11-23 実機で確認）。
struct AppBackground: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.13, green: 0.11, blue: 0.10),
                             Color(red: 0.05, green: 0.04, blue: 0.04)],
                    startPoint: .top, endPoint: .bottom)
                if let urlString = state.queue.currentImageURL, let url = URL(string: urlString) {
                    AsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .blur(radius: 60)
                    .opacity(0.85)
                }
                LinearGradient(
                    colors: [Color.black.opacity(0.18), Color.black.opacity(0.55)],
                    startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }
}

/// 案Aのアクセント。操作が「効いている」状態にだけ使う、深めのアンバー。
let appAccentOn = Color(red: 1.0, green: 0.70, blue: 0.36)
let appAccentDeep = Color(red: 0.82, green: 0.44, blue: 0.08)
