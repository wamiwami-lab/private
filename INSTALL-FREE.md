# 無料ルートでのビルドとインストール手順

対象: 未署名IPAを GitHub Actions でビルドし、SideStore（無料Apple ID）で iPhone に入れる。
費用は全部無料。代わりに署名は7日周期で SideStore が自動更新する形になる。

## 全体の流れ
1. GitHub にプロジェクトを置く → Actions が自動でビルド → 未署名IPAをダウンロード
2. iPhone に SideStore を入れる（初回だけPCが必要）
3. SideStore で IPA をインストール
4. アプリに MA の接続情報を入れて動作確認

---

## 1. GitHub でビルドする

1. GitHub アカウントがなければ github.com で無料作成する。
2. 新しいリポジトリを作る（Private 推奨。名前は例: `music-app`）。
3. `music-app-native.zip` をPCで展開し、中身を全部リポジトリにアップロードする
   （Web画面の「uploading an existing file」でも可。`.github/workflows/build.yml` が
   フォルダごと入っていることを確認する）。
4. リポジトリの「Actions」タブを開く。`Build unsigned IPA` が自動で走る。
   - 走らなければ「Run workflow」ボタンで手動実行する。
5. 完了したら、その実行ページの下部 Artifacts から `MusicApp-unsigned.ipa` をダウンロードする。
   - 注意: ランナーに Xcode 26 以降（Swift 6.2）が要る。失敗したらログの内容を Muse に見せること。
     初回は小さなコンパイル修正が必要になる可能性がある。

## 2. SideStore を iPhone に入れる（初回のみPC使用）

公式: https://sidestore.io/

大まかな手順（公式ガイドが正）:
1. PCに SideStore のインストーラ（AltServer方式）を取得し、iPhoneをケーブル接続する。
2. 自分の Apple ID でサインインして SideStore を iPhone にインストールする。
   - Apple ID のパスワードは SideStore 公式の仕組み（anisette）で扱われる。Muse には送らないこと。
3. iPhone の「設定 → 一般 → VPNとデバイス管理」で、自分の Apple ID の開発者アプリを「信頼」する。
4. 「設定 → プライバシーとセキュリティ → デベロッパモード」をオンにする（再起動あり）。
5. SideStore の案内に従ってペアリングファイルを生成・読み込む。

制約（無料Apple IDの仕様）:
- 入れられるアプリは SideStore 本体を含めて3つまで。
- 署名は7日で切れる。SideStore がバックグラウンドで自動更新を試みるので、普段は意識しなくてよい。
  更新に失敗して開けなくなったら、SideStore を開いて手動で Refresh する。

## 3. アプリを入れる

1. ダウンロードした `MusicApp-unsigned.ipa` を iPhone に送る（AirDrop、iCloud Drive、LINE経由など何でも可）。
2. SideStore の「My Apps」→「+」から IPA を選んでインストールする。

## 4. アプリの初期設定

1. アプリを開き、設定タブで MA サーバーのアドレスを入れる。
   - 自宅Wi-Fi: `10.39.0.50`
   - Tailscale: `100.100.226.11`
2. トークンは MA の画面で新規発行したものを入れる（既存のトークンの使い回しはしない）。
   - MA（http://10.39.0.50:8095）を開く → 左下のユーザーアイコン →「ロングリブアクセストークン（長期トークン）」→ 新規作成（名前の例: `music-app`）→ 表示されたトークンをアプリの設定に貼る。
   - トークンはアプリの Keychain に保存される。チャットに貼らないこと。
3. Sendspin の状態が「接続済み」になり、MA のプレイヤー一覧にこのアプリが出ることを確認する。
4. 検索やプレイリストから1曲再生してみる（これが SendspinKit と MA 2.10.12 の互換性の最終確認になる）。
5. 設定タブの「EQプリセット『perfect』を適用」を1回押す（このアプリのプレイヤー登録に perfect／-11dB が入る）。

## うまくいかないとき
- ビルド失敗: Actions のログ全文を Muse に見せる。
- 再生できない・プレイヤーが出ない: アプリの表示と MA 側のプレイヤー一覧の状態を Muse に伝える。
- 署名切れで開けない: SideStore で Refresh。直らなければ SideStore ごと入れ直し。
