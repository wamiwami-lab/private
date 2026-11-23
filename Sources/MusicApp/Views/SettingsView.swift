import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var host = KeychainStore.load(key: SettingsKeys.maHost) ?? ""
    @State private var token = KeychainStore.load(key: SettingsKeys.maToken) ?? ""
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Music Assistant サーバー") {
                    TextField("アドレス（例: 10.39.0.50 / 100.100.226.11）", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("長期トークン", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("トークンはこの端末の Keychain にだけ保存されます。アプリに埋め込まれることはありません。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("保存して接続") {
                        KeychainStore.save(key: SettingsKeys.maHost, value: host.trimmingCharacters(in: .whitespaces))
                        KeychainStore.save(key: SettingsKeys.maToken, value: token.trimmingCharacters(in: .whitespaces))
                        saved = true
                        Task { await state.connect() }
                    }
                    if saved {
                        Text("保存しました").font(.caption).foregroundStyle(.green)
                    }
                }
                Section("Sendspin（iPhone再生）") {
                    LabeledContent("状態", value: state.sendspin.statusText)
                    LabeledContent("プレイヤー名", value: SendspinService.clientName)
                    Button("再接続") { Task { await state.connect() } }
                }
                Section("イコライザー") {
                    Button("EQプリセット『perfect』を適用（出力 -11dB）") {
                        Task { await state.applyPerfectEQ() }
                    }
                    Text("このアプリ自身のプレイヤーにだけ適用します。Echo やテレビの設定は変更しません。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("情報") {
                    LabeledContent("自分のプレイヤー", value: state.ownPlayer?.name ?? "未検出")
                    LabeledContent("プレイヤーID", value: state.ownPlayer?.id ?? "-")
                }
            }
            .scrollContentBackground(.hidden)
            .background { AppBackground() }
            .navigationTitle("設定")
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}
