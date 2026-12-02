# 写真質問カメラ (CameraApp)

問題集の写真を無音で撮り、切り抜き・回転して、Muse の勉強質問ボードへ送るための個人用 iPhone アプリ。回答はボード側のワーカーが自動で付け、アプリの「履歴」タブでも読める。

## 仕組み

1. アプリ → 自宅サーバー (K70) 上のリレー (`http://100.100.226.11:55226`、予備 `http://192.168.11.100:55226`) へ写真を POST（トークン認証つき）
2. リレーの新着を Muse 側のフックが検知し、ボードの `submitPhotoQuestion` アクションへ取り込む
3. ボードの既存ワーカーが写真を読んで解説を投稿する
4. 取り込みワーカーが回答をリレーへ同期し、アプリの履歴に表示される

## 無音撮影について

日本の iPhone では通常の写真撮影 (AVCapturePhotoOutput) のシャッター音を消せないため、本アプリは動画フレーム (AVCaptureVideoDataOutput) から静止画を切り取る方式で撮影する。解像度は端末が対応すれば 4K フレーム。

## ビルド

- XcodeGen: `project.yml` からプロジェクトを生成
- CI: `.github/workflows/build.yml`（未署名 IPA をビルドして artifact 化）— ただしこのフォルダは当面 `wamiwami-lab/private` リポジトリ内のサブフォルダとして置かれているため、この workflow はそのままでは動かない。単独リポジトリ化したときに有効になる
- インストール: SideStore で未署名 IPA を署名して入れる（音楽アプリと同じ手順、拡張なしなので通常のインストールでよい）

## ファイル

- `Sources/CameraApp/` — SwiftUI ソース一式
  - `CameraManager.swift` — 無音カメラ（動画フレーム取得）
  - `EditorView.swift` — 切り抜き・回転エディタと送信画面
  - `APIClient.swift` — リレー通信と履歴のローカル保存
  - `Config.swift` — リレーの URL とトークン（個人用トークンを含むので取り扱い注意）
- `Tools/render_icon.swift` — CI でアプリアイコンを描画するスクリプト
