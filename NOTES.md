# MusicApp 開発ノート

2026-11-19に MEMORY.md から移行した開発経緯・バグ原因の記録（原文）。

## MEMORY.md 原文（2026-11-19時点）

- iPhone用ネイティブ音楽アプリ（2026-11-17本人がネイティブに挑戦すると決定）: SwiftUI＋SendspinKit v1.0.1＋MA WebSocket API（`~/workspace/music-app-native/`、XcodeGen、トークンは本人がアプリ内入力・Keychain保管）。MA 2.10.12は未ペアリングのprotocol v1 helloを受理し、指定曲再生・キュー並び替え・シャッフル・リピートは動作。**YouTube MusicのプレイリストはMA経由で編集不可（「おきに」は読み取り専用）、並び替えはキューのみ。** 無料ルートはSideStore＋無料Apple ID（7日署名）。GitHub（wamiwami-lab/private）へpush済み、2026-11-18にActionsビルド成功（未署名IPA）。**GitHubコネクタ接続済み（2026-11-18）: privateへの読み書き確認済み。以後はClaude側で直接push・修正・ログ確認する。** 教訓: SendspinKit 1.0.1のAPIは旧形式（SendspinDeviceなし）、XcodeGenのpackage指定は `from` のみ可。2026-11-18夜にSideStore導入・MusicAppインストール・初回起動まで完了し、SendspinKitとMA 2.10.12のセッション確立（プレイヤー「MusicApp iPhone」up8f72a65c）、MA認証・再生・EQ適用・Tailscale経由接続・消音モード再生を実機確認済み。教訓3点: ①MA認証失敗はJSONValue.fromでNSNumberのtrueがIntに化けたため（CFBoolean判定で修正）②Tailscale経由でAPIだけ繋がらなかったのはATS例外がLANのみで、100.100.226.11の例外追加で解決③play_mediaの「play」はキューを消さず挿入するため重複する、「replace」が正解。2026-11-19未明の修正バッチ: 再生中画面からキューへ遷移、指定曲再生時はシャッフル自動オフ、次/前はplayer_queues/next|previous、アプリ復帰時の自動再接続＋APIタイムアウト、検索はmedia_typesを付けずMA画面と完全一致（本人の希望でMAの結果をそのまま表示し、並べ替え・重複除去は撤去）。アプリアイコンは黒めのシンプルなもの（CIでSwift描画、build.ymlは本人がPCで編集・push済み）。曲頭の音程ズレ（約4秒＋巻き戻り＋約4秒、毎曲、Mobile MAでは起きない）はSendspinKitの同期補正が原因の見立てで、開始遅延1秒・バッファ8MBで軽減。2026-11-19朝の第2バッチ: 配信形式をOpus優先に変更（ブツブツ対策）、ロック画面・イヤホン操作対応、プレイリスト全体シャッフル、サムネ拡大・キュー表示をシート化、再生順ソートをpush済み、実機確認待ち。「あなたへのおすすめ」表示はMA APIでfolderの中身が開けず見送り。GitHubコネクタの制約: push_filesは403、ワークフローファイルは更新不可、create_or_update_fileは1ファイルごとに承認カード。ダウンロード機能はMAにオフライン保存がなく実装しない。2026-11-19朝の第2バッチ実機検証: QueueViewのコンパイルエラー（Xcode 26.3の型チェック失敗）は「閉じる」ボタン（dismiss）を外すと解消しビルド成功。ところが再生開始数秒後に毎回クラッシュ。当初疑ったOpus優先は無関係（FLACに戻しても再現）。本人が送ったクラッシュログで原因確定: MPMediaItemArtworkの要求ハンドラはシステム側キューで呼ばれるため、@MainActor文脈で作ったクロージャが実行者チェック（EXC_BREAKPOINT）で落ちていた。生成をnonisolatedヘルパーへ分離してpush済み（実機確認待ち）。教訓: MediaPlayer系のエスケープクロージャはnonisolatedで作る。

## 第3バッチ（2026-11-19夜、本人依頼・push済み、ビルド結果待ち）
- プレイリスト一覧を3列グリッド化（正方形サムネ＋下部グラデーションに名前重ね、YouTube Music風）。
- 再生中画面の「MusicApp」タイトルがサムネに被る問題: ナビタイトルをinline化＋コンテンツをScrollView化して解消を狙う。
- 検索履歴: 検索キーワード履歴（最大10件、消去可）と、検索から再生した曲の履歴（最大12件、横スクロールサムネ行）をUserDefaultsに保存して検索タブ初期表示に出す。
- 曲タップ時にグレーに光る PressHighlightButtonStyle を検索結果・プレイリスト内曲行に適用。
- プレイリスト内に「シャッフル再生」ボタン（全曲キュー投入→シャッフルON→ランダム位置から開始、MAClient.playPlaylistShuffled）。
- 追加修正（同日夜）: 一部プレイリストのサムネ未表示の主因は、MA内蔵プレイリストの画像が相対パス「logo.png」で返ること（MAは自サーバーのWebルートで配信）。MAClientで接続先サーバー基準に絶対URL化して解決。「おきに」は上流サムネが404（元プレイリスト削除済み、Mobile MAでも同症状）で修正不可。「Mobile MA - Listen Later」は画像自体なし。
- 「おきに」のカバー差し替え（2026-11-19夜、本人依頼）: 本人が選んだ画像（498×498 JPEG）をK70の `~/server/ha/www/okini-cover.jpg` に配置し、MAClient.playlists() で PLR5tpzSWB7Fg の imageURL を `http://<接続先ホスト>:8123/local/okini-cover.jpg` に差し替え。HAの/local/は認証なしで配信されることを確認済み。アプリ表示だけの差し替えで、YouTube Music側は不変。
- Opus優先に復帰（2026-11-19夜、本人指示）: クラッシュ原因がアートワークと確定したため、ブツブツ対策のOpus優先を再適用。効果は実機で未検証。
- 復帰時の再接続を改善（2026-11-19夜、本人指摘）: アプリを切り替えて戻るたびに「未接続です」のOKダイアログが出て、音楽も止まる問題。原因は、復帰チェックのAPI呼び出しが死んだソケットで最大20秒ハング→再接続がモーダルエラー化していたことと、再接続のたびにSendspinを無条件に作り直して再生が止まること。対策: MAClient.ping()（4秒レース）で生存確認、reconnectIfNeededをサイレント化（エラー表示なし・最大3回リトライ・生きているSendspinは作り直さない・復帰直後に切断が遅れて届いた場合も再接続）。あわせてAVAudioSession割り込み終了時にセッションを再有効化する監視を追加。
- タップ反応の作り直し（2026-11-19夜、本人指摘）: List内でのButtonStyle.isPressed頼みは本人のiOSで視覚反応がなかったため、検索結果・プレイリスト内曲行をListからScrollView+LazyVStackへ移し、FlashRow（押下中グレー＋タップ後0.45秒グレー残し）で確実に反応を出すよう変更。QueueViewは並び替え・削除のためListのまま（行はボタンでない）。
- キューの作り直し（2026-11-19深夜、本人指摘4点）: ①行タップでその曲へジャンプ再生（player_queues/play_index、MAClient.playQueueIndex）②タップ時にグレー点滅（行内オーバーレイ＋0.45秒残し。編集モード中は無効）③表示を「再生中の曲を先頭→続く曲→『再生済み』セクション」の順に変更（MAQueueInfo.current_indexを利用）④サムネイル表示（MAQueueItemにmedia_itemの画像を追加、相対パスは絶対化）。並び替え・削除はセクション内で元のキュー位置に換算して継続。
- シャッフル再ON時の仕様追加（2026-11-20朝、本人依頼）: シャッフルをOFF→ONしたら、再生済みの曲も対象に戻して再シャッフルする。実装はAppState.toggleShuffle: ON時はまず再生済み（currentIndexより前）の曲を1曲ずつキューの末尾へmove_itemで移し（再生中の曲は動かさず再生継続）、その後にsetShuffle(true)。MAのシャッフルは現在位置より後ろだけが対象のため、この前処理で全曲が対象になる。OFF時は通常トグルのみ。
- 形式と緩衝の再調整（2026-11-20朝、本人判断）: Opus優先で「小さくノイズが走る」と本人が聴き取った（YTM圧縮音源への二重圧縮が原因という説明に本人納得）。音飛び対策はコーデックでなく緩衝で取る方針に変更: FLAC優先へ復帰＋initialStaticDelayMs 1000→2000ms。なお今朝の接続はTailscale経由（iPhoneのtailnet IP 100.105.190.103から、MAログで確認）で、外出先＋Tailscaleの揺れが音飛び主因という見立てを本人へ提示済み。家ではLAN 10.39.0.50接続が最短経路。

## 2026-11-20 夜：シャッフル再構築＋キューサムネイル修正（push済み・実機未確認）
- 報告1（本人 20:20）: 再生中画面のシャッフルON/OFFをしても再生済みの曲がキューに戻らない。今朝（06:58）入れた「再生済みを末尾へ move してから shuffle ON」実装が入ったビルドを本人が入れたかは未確認。今回、方式自体を差し替え。
  - 新方式（AppState.reshuffleWholePlaylist）: プレイリストから再生開始したときに元プレイリストを UserDefaults（musicapp.activePlaylist）へ保存。シャッフルON時は (1) プレイリスト全曲のうち再生中の1曲だけを除いて play_media option "add" で末尾へ追加 → (2) 旧キュー項目（再生中を除く）を delete_item で除去 → (3) shuffle ON。追加が失敗したらキュー無傷で従来の move 方式へフォールバック。再生中の曲には一切触らない。検索・履歴からの単曲再生では activePlaylist をクリア。
  - PlaylistsView の行タップは state.ma.playPlaylistTrack 直呼びから AppState.playPlaylist 経由に変更（activePlaylist 保存のため）。
- 報告2（本人 20:22）: キューのサムネイルが再生位置の近くの曲しか出ない。
  - 実測（2026-11-20 20:2x、実機キュー81曲・current_index=30）: player_queues/items の metadata.images は index 26〜31 の6曲だけ。MA は再生位置周辺しか media_item を enrichment しない仕様。
  - music/get_item・music/get_item_by_uri・music/library/get_item は MA 2.10.12 に存在しない（error 12）。music/browse も track URI 不可（999）。
  - 対策（MAClient）: アートワークキャッシュ（uri→URL、UserDefaults 永続・上限2000件）を新設し、searchTracks/playlistTracks/queueItems で学習。キュー項目に画像が無い場合は (1) キャッシュ → (2) YouTube Music 曲は item id = YouTube 動画ID なので https://i.ytimg.com/vi/<id>/hqdefault.jpg を合成（200応答を実測確認）。
- push: MAClient.swift (9499272)、AppState.swift (dae3c4b)、PlaylistsView.swift (3c034d4)。未検証リスク: play_media の option "add" は未実測（失敗時はフォールバックで無傷）、削除処理中に曲が切り替わると次曲が消えて1曲スキップする可能性が残る。

### 追記：上記pushの初回ビルド失敗と修正（2026-11-20 20:29）
- ログ（logs_121065793233.zip）確認：エラーは1件のみ。PlaylistsView.swift:126 の呼び出し `state.playPlaylist(playlist:...)` が extraneous argument label。AppState 側の宣言は `playPlaylist(_ playlist:trackIndex:)`（ラベルなし）で、呼び出し側に付けた `playlist:` ラベルが誤り。
- 呼び出し側を `state.playPlaylist(playlist, trackIndex: index)` に修正して再push（f0856f9）。MAClient/AppState の中身にはエラーなし。

### 追記2：再構築で曲が増える不具合（2026-11-20 20:35 本人報告→原因特定・修正push）
- 本人スクショ：キュー241曲（おきに81曲のはず）。表示順は変わらず、サムネイルは全曲表示されるようになっていた（修正2は成功）。
- 実測：実機キュー241件・unique URI 79・最大6重複。追加（option "add"）だけ成功し、旧分の削除が全滅していた。
- 原因：MAClient.deleteQueueItem が `player_queues/delete_item` に引数 `queue_item_id` を渡していたが、正しくは `item_id_or_index`（実測：queue_item_id だと error 999 で引数不足、item_id_or_index だと通常の not found 系 error 3）。move_item は queue_item_id が正しい（実測で確認）。キューのスワイプ削除も同じ関数経由で以前から壊れていた。
- 修正：deleteQueueItem の引数名を item_id_or_index に変更（MAClient b62e2ea）。AppState.reshuffleWholePlaylist に検証を追加：削除後に旧IDが残っていたら追加分を消して復元しフォールバックへ（AppState c3e0893）。
- 現在の241曲キューは、修正ビルドでシャッフルOFF→ONを1回行えば旧分が消えて81曲に戻る（自己修復）。プレイリスト再再生でもリセット可。

## 2026-11-20 22:12〜22:15：接続フラッピング（自己回復）
- 症状：再生ボタンを押しても曲をタップしても再生されない。MAログでは MusicApp の Sendspin 接続が接続後約2秒で close_code=1006 になるのを繰り返し、play_media が「Queue is not available」で2回失敗（22:13:13、22:14:51）。ストリーム開始ログは出るが接続が落ちて継続しなかった。
- 本人の帰宅直後（外出先→自宅のタイミング）と重なる。原因は未確定（推測：ネットワーク経路・VPN/Tailscale の切り替え中だった）。コード変更なしで自己回復し、再生可能になった。
- 再発時はまず接続経路を確認する：設定のサーバーアドレス（自宅では 10.39.0.50 が確実）、LocalDevVPN／Tailscale の状態。

## 2026-11-21 朝：シャッフルOFFで元の順序に戻す（YouTube Music仕様に合わせる）
- 本人要望（動画付き）：YouTube Music のシャッフル仕様にしたい。動画で確認した YTM の挙動：ONにすると再生中の曲はそのまま残り、残り全曲（再生済み含む）が即ランダム順に並び替わってキュー表示もその順になる。OFFに戻すと元のプレイリスト順に戻る。
- 変更前：ONは全曲再構築＋シャッフルでほぼ同等だったが、OFFはフラグを切るだけでキューの並びは戻らなかった。
- 変更（AppState.swift のみ、commit 7f07c9a）：toggleShuffle の OFF 分岐を restoreOriginalOrder に差し替え。再生中の曲を基点にプレイリスト原本の順序（再生中の曲の後ろ→前の順で回転）でキューを積み直し（追加→旧コピー削除→検証、失敗時は追加分を消して復旧）、再生中のアイテムは一切触らないので再生は止まらない。先にシャッフルを切ってから追加するので追加分は並び通りに入る。プレイリストが分からない場合（検索再生など）は従来通りフラグだけ切る。
- 実機確認待ち：ON→OFFで元の順序に戻ること、切り替え中に再生が止まらないこと。

## 2026-11-23 デザイン試作（art-directionスキルの手法で再生画面を再設計）

- きっかけ: Xで見た OSS スキル「anything-frontend-art-direction」（RNA4219）の手法を音楽アプリで試すという本人指示。スキルファイル自体のインストールは安全チェックで保留（ダウンロード物のコピー不可）。SKILL.md と references/visual-direction.md を読み、手法だけを手で適用した。
- 手法の適用: 主役＝「鳴っている曲そのもの」、動詞＝再生/停止・スキップ・残り時間の確認。同じ内容・同じ操作で表現だけが違う2案（A: ジャケットが主役＝色は作品に譲る型、B: ライナーノーツ型＝黒地に大きな文字が主役）を作り、本人が A を選択（2026-11-23 10:31）。
- 実装（NowPlayingView.swift のみ、commit ca45a3bf）: 背景にアートワークを blur 60 で敷き暗く沈める（無ければ温かい黒のグラデーション）、タイトルは title2 bold 白、アーティストは白72%、進捗は白カプセルバー＋経過/残り時間ラベル、再生ボタンは半透明円＋白アイコン、シャッフル/リピートの有効色はアンバー #FFB35C、音量スライダーは白 tint、ナビバーは dark スキーム。キュー行・状態テキストも白系に統一。
- 残り: ビルド結果は GitHub Actions で本人が確認。実機インストールは SideStore 復旧待ち（anisette 503 の Fix 1 未実施）。入れたら案Aの見え方（ぼかし背景の効き、文字の読みやすさ）を確認する。

### 追記（同日）: 案Aを全画面へ展開
- 本人指示「再生画面以外も変えてみて」で、案Aの地を全画面に広げた。共通背景を新ファイル Views/AppBackground.swift に切り出し（NowPlayingView 内の private 実装と同内容）、各画面に適用。
- ContentView: アプリ全体をダーク固定＋タブの選択色をアンバーに。
- SearchView / PlaylistsView / PlaylistTracksView: 背景に AppBackground、行の地やタップフィードバックを白系に、シャッフル再生ボタンは深アンバー tint。
- QueueView: List の地を透明化して AppBackground を透かし、行は白6%の面、再生中アイコンはアンバー。
- SettingsView: Form の地を透明化して AppBackground を透かす。
- push 6件すべて承認済み（AppBackground c48408ae / ContentView c3fe3790 / SearchView 53d5e805 / PlaylistsView 834dddcb / QueueView dbd856e9 / SettingsView 0c063075）。最終ビルドの成否は Actions で未確認。

### 追記（同日）: 背景がレイアウトを膨らませる不具合の修正
- 実機報告（スクショ2枚）：アートワークのある曲が読み込まれると、プレイリストのタイルが巨大化し、再生画面のタイトルが両端からはみ出す。アートワーク無しの待機画面では正常だった。
- 原因：AppBackground / NowPlaying の背景層で AsyncImage を scaledToFill + frame(maxWidth/maxHeight: .infinity) で ZStack に同居させたため、画像の固有サイズが ZStack の幅を押し広げ、中身全体が拡大されていた。
- 修正：AppBackground を GeometryReader で親の提案サイズに固定。NowPlayingView の private な背景層は廃し、共通の AppBackground を使うよう統一（AppBackground e081e89d / NowPlayingView 6f8ad541、push承認済み）。実機での再確認待ち。
- 別件として未決：待機状態（ジャケット無し）の画面が試作イメージより平坦という本人の指摘。空状態のデザインを寄せるかどうかは本人の返答待ち。

### 追記（同日）: 待機状態もA案の色合いに
- 本人指示「再生してない状態でもこんなかんじにして」。AppBackground のフォールバックを、試作Aのジャケット色（アンバー→橙→プラム）のぼかした色面3枚に変更。NowPlaying の仮ジャケットも同色のグラデーション＋白い音符に変更（グレーの無地を廃止）。push 承認済み（AppBackground f6c353ad / NowPlayingView d3702e46）。実機確認待ち。

## 2026-11-23 午後：シャッフル不具合の真因と作り直し
- 本人報告：シャッフルのオンオフでキューが約50曲に減り、再生済みの曲がシャッフルされない。
- 実機検証（Echoキューで再現）：`player_queues/items` は limit 500 で全件返る、`play_media` の add は80曲一括でも全件入る。ところが再構築の削除は「成功」が返るのに、**再生中より前（再生済み）の曲は delete_item でも move_item でも一切動かせない**（delete は無言で無効、move はエラー999）。削除できたのは再生中より後ろの50曲だけで、残り30曲（再生済み）が残り続けた＝報告どおりの症状。
- 対策（別解決策として実装）：トグル時はキューを clear してから作り直す。再生中の曲を先頭に、残り全曲を後ろへ（オン時はMAシャッフルで混合、オフ時はプレイリストの元の順序を再生中の曲で回転）。再生位置は `players/cmd/seek`（実在を実機確認）で復元し、再生/一時停止の状態も戻す。MAClient に seek を追加（c686e96e）、AppState の toggleShuffle を rebuildQueue に置換（635eb80f）。push 承認済み、実機確認待ち。
- 代償：トグルの瞬間、再生中の曲のストリームだけ張り直しになる（数秒の無音がありうる）。再生済み履歴は新しいキューには残らない（YouTube Music の仕様と同じ）。

### 追記（同日15:17）: 作り直し方式の実機確認
- 本人が新ビルドで検証：キューは81曲に一致、再生済みも含めてシャッフルされるようになった。オンオフ時に曲が止まる件は、少し待ったら自動で再開した（本人の体感）。サーバーログでは 15:15〜15:16 に Sendspin の再生開始が一度失敗（AssertionError）してから復帰しており、復帰まで10秒強。想定（数秒）より長いので、再開が毎回この長さなら短縮を検討する。

### 追記（同日15:21）: オフ→オンでキューが空になる不具合
- 本人報告：オン→オフは数秒で再開するが、オフ→オンは止まったままになり、再生中のプレイリスト自体が消える。
- 原因（サーバーログ 15:15:12 で確認）：キューを clear した直後、プレイヤーの再登録が済むまで `player_queues/play_media` が "Queue is not available" で失敗する瞬間がある。入れ直しがそこで失敗すると、消去だけ済んだ空のキューが残った。
- 対策：rebuildQueue の enqueue を「最大4回リトライ＋ queueInfo で着地確認（items > 0）」に変更。play_index の開始も1回リトライ。push 承認済み（AppState 87a9a3eb）。実機確認待ち。

## 2026-11-24 夜：SendspinKit のアップグレード可否を調査（結論：見送り）

- 本人指示で「問題がないなら」最新版へ切り替えを検討。実地に確認した結果、**新しいリリース自体が存在しない**ため見送り。push なし、コード変更なし。
- 根拠：SendspinKit の最新タグは今も **v1.0.1（2026-04-16）** で、アプリは既にそれを使っている（project.yml は `from: "1.0.0"`、Package.resolved は同梱せず CI が毎回解決 → 解決先は v1.0.1）。
- #48 等の修正が入っているのは未リリースの main（v1.0.1 から189コミット先、HEAD 2026-10-23）のみ。main は破壊的変更を含む：`events` がプロパティ→メソッド化、`SendspinClient` の直接 init が消え `SendspinDevice`＋ペアリング保存（SendspinDeviceStorage / DevicePairingRecordStore）経由の生成に移行、`PlayerConfiguration` も再構成。SendspinService.swift の全面的な書き換えが必要で、MA 2.10.12（protocol v1、ペアリングなし受理）との互換も未検証。本人の条件（問題がないなら）に反するため実施しない。
- 次に動ける条件：SendspinKit に v1.0.1 後継の正式タグ（v1.1.0 / v1.2.0 等）が出たら、その時点で API 差分を再確認して再検討する。

## 2026-11-23 夜：デザインAを「配置から」作り直し
- きっかけ：本人の感想「色が変わっただけで見た目がそんなに変わっていない」。前回のA適用は背景・色・文字強調のみで、要素配置は従来どおりだったことを認め、レイアウトから変更。
- NowPlayingView（全面書き換え、新SHA 43e7ffd5）：スクロールする縦積みを廃止し「舞台＋下部デッキ」の1画面構図に。ジャケットは画面幅いっぱいの正方形（PlaylistTile実績の Color.clear＋aspectRatio＋overlay＋clip パターンで拡大バグ回避）、曲名は左寄せ .title bold、アーティストは .body。デッキ＝プログレス（6pt）→トランスポート（再生ボタン88pt円）→副操作行（シャッフル／リピート／停止／キュー入口を集約）→音量→状態テキスト。
- PlaylistsView（新SHA 8fa6b7b5）：3列タイル＋名前重ね書きを廃止し、2列の大きなタイル＋名前はジャケット下に独立表示（カタログ型）。曲一覧の頭にヘッダー（ジャケット64＋名前＋曲数）を追加。
- SearchView（新SHA 2354b191）：TrackRowのサムネイル44→56pt、行の余白拡大、見出しを title3 bold に、最近の検索タイル92→104。
- QueueView（新SHA 6e177816）：行サムネイル44→52pt。
- AppBackground／ContentView は変更なし。実機の見た目確認待ち。CIがコンパイラ（ローカルにSwiftなし）。

## 2026-11-24 Sendspin static delay 2000 → 6000 ms
- 長時間再生時の微ノイズ調査（hidden_files/noise-investigation-2026-11-24.md）を受けて、SendspinService.swift の initialStaticDelayMs を 2000→6000 に変更し push（commit b7a21316、file SHA 23c712c4）。狙い：Tailscale経由ソケットの数秒級 send stall（今夜21:09–21:38に最大8.5秒×5回、MAログ）で同期フィルタが飢えて補正バーストが出るのを、初期クッション拡大で吸収する。代償：曲頭・スキップの発音が遅くなる。
- SendspinKit の新版切替は不可（最新正式版が現行 v1.0.1 のまま。main は SendspinDevice 等の破壊的変更で作り直しが必要＝本人の「問題がないなら」条件に合わず見送り。同日調査済み）。
- 実機での効果確認待ち（長時間再生でノイズが減るか）。
- 追記（同日23:21）: 6000はキットの検証範囲外（0–5000ms）で接続エラーになり実機で発覚。上限の5000に修正して再push（commit 0864bb7b、file SHA f0272700）。initialStaticDelayMs の上限は5000ms（キット側バリデーション）。

## 直接再生ルート（MAバイパス）— 2026-11-29 追加

Sendspin の時刻同期補正がノイズ源という仮説の検証と、再生の単純化のため、
MA/Sendspin を経由しない第2の再生経路を追加（設定タブ「再生経路」で切替、既定はMA）。

### K70 中継サーバー（relay）
- 実体: K70 `~/server/relay/`（relay.py、venv は uv 管理、yt-dlp 2026.11.23 + ytmusicapi 1.12.4）
- 起動: crontab @reboot `~/server/relay/run.sh`、ポート **55225**、ソースは `Tools/relay/relay.py`
- 接続許可: 127.0.0.0/8、192.168.11.0/24、100.64.0.0/10（tailnet）のみ
- `GET /health` / `GET /track?v=<videoId>`（yt-dlp で itag140 m4a を取得し `cache/` に保存、Range対応）
  / `GET /search?q=`（ytmusicapi 無認証）/ `GET /playlist?id=`（無認証では本人のプレイリストは読めず未使用）
- 実測（2026-11-29）: Surges（2:01）の初回取得＋配信 3.2秒・1.96MB。以後はキャッシュから即配信。

### アプリ側
- `DirectPlayer.swift`: AVAudioEngine（PlayerNode → AVAudioUnitEQ → 出力）。
  EQ は EQPreset の perfect 18バンドをそのまま移植（Q→帯域幅[octave]変換）、globalGain -11dB。
  設定で EQ バイパス切替可（聴き比べ用）。曲は丸ごとダウンロードして端末キャッシュ（Caches/direct-audio）、
  次曲を先読み。キュー・シャッフル・リピート・シーク・ロック画面・リモコン対応。
- 経路の分担（v1）: 検索＝中継（ytmusicapi）、再生＝中継、プレイリスト表示＝MA のメタデータのみ
  （曲の URI から videoId を抜いて中継再生する）。MA の音声経路は一切通らない。
- 既知の制限: 音質は v1 では AAC 128kbps（itag 140）。FLAC希望なら中継側で Opus→FLAC 変換が今後の課題。
  プレイリストの曲順タップは変換後のリストで対象曲を引き直すため、YouTube 以外の曲が混ざるとずれる可能性あり。
- コミット: a4b37605（push-files で9ファイル一括）。実機検証待ち。

## 直接再生ルート 実機確認（2026-11-29夜）
- ビルド推移: a4b37605（RelayClient Sendableエラー）→ 7639ebd3（DirectPlayer通知のSendableエラー）→ 913a3ed0（ビルド成功・実機導入）→ 6ac8b4b4（シャッフル表示修正）。
- 本人確認済み: 直接再生で曲が流れる／シャッフル動作OK。
- シャッフル問題の正体: 内部の再生順（playOrder）はシャッフルされていたが、DirectQueueViewが元のキュー順を表示していたため「変わらない」ように見えた。対策: playOrder/orderPosを@Published化し、キュー画面は実効再生順（この後の順番＋再生済みセクション）を表示。
- 未確認: MA経路とのノイズ比較、EQバイパスA/B。

## 直接再生の音質アップグレード（2026-11-29夜、本人が選択肢①を選択）
- 中継: yt-dlpで最良のOpus（itag 251級）を取得し、ffmpegでFLAC（s16）へ無劣化変換して配信。ffmpegは静的バイナリ7.0.2を ~/server/relay/bin/ffmpeg に配置（sudo不要）。失敗時は従来のAAC 140 (m4a)へ自動フォールバック。旧m4aキャッシュのみの曲は初回リクエスト時にFLACへ自動アップグレード。
- 実測（Surges 2分）: FLAC s16で15.4MB、取得+変換+配信2.7秒。s32だと26.8MBになるためs16採用（音源が約140kbpsの非可逆のため聞き分け不可の想定）。
- ハマりどころ: ffmpegは出力形式を拡張子で決めるため、一時名「.flac.part」では失敗する。`-f flac` 明示が必須。
- アプリ: キャッシュを拡張子で判別（flac優先）、ダウンロード時にContent-Typeで保存先を決定。
- 却下した選択肢②: PremiumクッキーでAAC 256k（本人が①を選択）。

## 保存ライブラリ（ダウンロード）追加（2026-11-30、本人の「これならダウンロード出来るんじゃん」で実装、コミット9d118675）
- 直接ルートは元々ファイル丸ごとをスマホに落として再生する仕組みなので、「保存」は落としたファイルを消さない約束にするだけ。保存先は Documents/direct-library/（iOSに消されない）＋ index.json にメタデータ。再生時はライブラリ→キャッシュ→中継DLの順に探すため、保存曲は完全オフライン再生可。
- UI: 再生中画面（直接モード時のみ）に ↓ ボタンを追加（保存済みは塗りつぶし、再タップで削除）。新タブ「保存済み」で一覧・再生・スワイプ削除。
- MA経由では不可（音が断片でしか届かないため）。これは直接ルート専用機能。

## Premiumクッキー導入（2026-11-30、本人が選択肢②へ切替）
- 発端: Premium限定曲 VpZ67UmTvfU が「音源の取得に失敗」で再生不可（yt-dlpが "only available to Music Premium members" で拒否）。他曲は正常。
- 本人がPCブラウザ（music.youtube.com）から Get cookies.txt LOCALLY で書き出した cookies.txt をチャット経由で受領 → K70 ~/server/relay/cookies.txt に権限600で配置。こちら側のコピーは転送直後に削除済み。値は未閲覧。
- クッキー使用時はEJSチャレンジで deno が必須: 静的バイナリ deno 2.9.8 を ~/server/relay/bin/deno に配置し、venv に yt-dlp-ejs 0.8.0 を追加。relay は cookies と --js-runtimes を自動付加。
- 結果: 限定曲は取得可能になった（実測: VpZ67UmTvfU が FLAC で 200、11秒・35MB）。ただし itag 141（AAC 256k）は複数クライアント（default/ios/web_music/tv系）で実測しても出なかった。公式アプリ＋POトークン限定の渡し方になっている模様で、yt-dlp経由の音質は Opus約138k→FLAC が実質の天井。141は relay が今も最初に試行し、取れた曲だけ .hq マーカーで記録する（将来の復活に備える）。
- 週次チェック cron「relay-cookie-weekly-check」（毎週月曜10時頃、goal:iphone-native-music-app 配下）: カナリア限定曲の -F で生存確認し、切れていたら本人へ再書き出しを依頼。正常時は無報告。

## プレイリスト全曲保存ボタン（2026-11-30追加、本人の依頼）
- PlaylistTracksView（直接再生モード時のみ）: シャッフル再生ボタンの下に「全曲を保存（あとN曲）」。確認ダイアログ（容量・所要時間・アプリを開いたまま、の注意）→ DirectPlayer.startBulkSave が未保存曲を1曲ずつ順に保存。進捗バー＋現在の曲名＋中止ボタン、完了/中止サマリ表示。保存済みの曲はスキップ（再開は実質レジューム）。
- 注意: 編集時に bulkSaveSection を誤って PlaylistsView 側へ挿入→即座に検出して PlaylistTracksView 側へ移設済み（grepで配置検証済み）。

## Live Activity ドット絵ヤチヨ＋本物波形（2026-11-30 企画承認、未実装）
- 本人の発案: Dynamic Island に Live Activity で「左=歌うドット絵ヤチヨ（停止中は待機+まばたき）」「右=中継が事前計算した曲ごとの本物波形」を出す。右の本物波形はシステム波形と同時表示できないため、Live Activity 側で自作する（Now Playing の枠とは競合し優先はシステム決定）。
- ドット絵 v3 を本人が承認（2026-11-30）。アセットと検証済みデザイン仕様は `design/yachiyo-pixel/SPEC.md` と同フォルダの sing3-64.png / idle3-64.png / idle3-blink-64.png。
- 実装時の要点: relay に波高ピーク列の生成・配信を追加、アプリは ContentState に「次の数十秒分のピーク+開始時刻」を渡して表示側でスクロール。直接再生ルート専用。Live Activity は島では8時間で自動終了（再開可）。

## Live Activity（ドット絵ヤチヨ＋本物波形）実装（2026-11-30、コミット 642acf1f、実機確認待ち）
- 中継（K70 relay.py、バックアップ relay.py.bak-20261130）: GET /waveform?v=<id> を追加。ffmpegでモノラル8kHzデコード→240区間の最大振幅ピーク（0-255正規化）を <id>.peaks.json にキャッシュ。実測: キャッシュ済み曲で約1.1秒、生成込みでも約1.1秒。relayは再起動済み（PID確認・/health OK）。
- アプリ: 新ターゲット MusicWidgets（app-extension, bundle id com.yachiyo.musicapp.widgets）を project.yml に追加し、MusicApp に embed。アプリ側に NSSupportsLiveActivities: true。
- 共有モデル Sources/Shared/MusicActivityAttributes.swift（app/widget 両ターゲットでコンパイル）。ContentState = title/artist/isPlaying/startedAt/frozenElapsed/duration/peaks[240]。再生中は startedAt から表示側が現在位置を算出（更新なしで波形が進む）。
- LiveActivityController（app）: AppState の Now Playing 更新（2秒ポーリング）と currentIndex/isPlaying の Combine 購読から sync。重複排除（同一曲・同一再生状態・startedAtドリフト3秒未満・ピーク数同じなら送らない）。ピークは曲ごとに1回だけ中継から取得しキャッシュ。停止・MA経路・曲なしで end。前回アプリ実行の残骸アクティビティは初回 sync で掃除。
- ウィジェット表示: compactLeading=ヤチヨ（再生中: sing画像が0.34秒周期で上下＋金色♪点滅 / 停止中: idle、0.85秒×4周期に1回 blink 差し替え）、compactTrailing=現在位置周辺6本の実波形バー（ミント色、1秒更新）、minimal=ヤチヨ、展開: leading ヤチヨ大・center 曲名/アーティスト・bottom 全曲波形56本（再生済み分ミント色）＋経過/総時間。ロック画面バナーも同じ構成。
- スプライトは Asset Catalog ではなく base64 埋め込み（Sources/MusicWidgets/YachiyoSprites.swift）: push-files がテキスト前提のため PNG バイナリを避けた。黒背景は島の黒と同化する。
- 注意: 直接再生ルート専用（MA経路では出ない）。未キャッシュ曲はピーク取得まで波形が平ら。Live Activity は島で最大8時間で自動終了。SideStore 署名時に拡張も一緒に署名されるはずだが、インストール可否は実機確認待ち。

## Live Activity 撤回（2026-11-30夜、本人決定「元に戻そ」）
- ビルド 8916b658 を実機テスト。症状: 波形なし／ヤチヨが動かない／島の右に別の丸（ジャケット）が出る。
- 監査結果: (1) 右の丸はシステムの Now Playing 表示。直接ルートで Now Playing を張ると自動で出て、Live Activity と競合すると島が分割され、こちらは最小表示（ヤチヨのみ）に格下げ＝コンパクト波形は構造的に出ない。Now Playing を消すとロック画面・イヤホン操作が死ぬため両立不可。(2) 凍結は Live Activity の更新予算と 0.34s TimelineView の相性（Pixel Pals 方式は通常ウィジェット用）。(3) peaks は取得完了時の再 sync がなく、次回ポーリング頼み＋失敗無ログの弱点あり。
- 代替案（ジャケットをドット絵に差し替え）も検討したが、GIF を渡してもシステム UI は静止画扱いで動かないため、本人が撤回を決定。
- 対応: LiveActivityController.isEnabled = false（sync は既存アクティビティを全終了して何もしない）。ウィジェット拡張とコードは dormant で残置。push は GitHub Actions 枠リセット（2026-12-01）後に実施。

## プレイリスト表示のYTM化＋ホーム棚（2026-11-30夜、本人依頼、コミット 979f3d9b）
- 中継: GET /home を追加（バックアップ relay.py.bak-20261130-home）。cookies.txt から認証付き ytmusicapi クライアントを構築（Netscape形式をパース→Cookieヘッダー＋SAPISIDHASH認証、X-Goog-AuthUser: 0、ja/JP）。クライアントはキャッシュし、cookies.txt の mtime 変化で再構築、認証失敗時はクライアントを捨てて未認証 get_home にフォールバックし "authed": false を返す。棚・アイテムは正規化JSON（videoId/browseId/title/artist/subtitle/thumbnail/kind=song|video|playlist|album|other）。実測（K70 localhost）: authed=true、12棚（もう一度聴く／最近聞いていないお気に入り／冬🧣／曲のミックス／カバーとリミックス／おすすめの話題の曲／新作 ほか）。
- 中継 /playlist も認証優先に変更（本人のライブラリプレイリストは未認証では読めないため。実測: おきに PLR5tpzSWB7Fg が84曲取得可）。MPRE で始まるアルバム browseId は get_album で解決（実測: 夜と青）。
- アプリ: プレイリストタブを刷新。(1) 一覧を2列タイル→YouTube Music式の行リスト（左56pt正方形サムネ＋タイトル＋サブタイトル）。MAの一覧には所有者・曲数がないため、サブタイトルは提供元名（YouTube Music 等）。(2) 上部におすすめ棚セクション（棚タイトル＋横スクロールカード140pt）。曲/動画タップ＝その棚の再生可能曲をキューにして直接ルートで再生（MAルート時はMA側を停止してから直接再生）。プレイリスト/アルバムタップ＝中継 /playlist で曲一覧を開く新画面 RelayPlaylistView（シャッフル再生付き）。/home 読み込み中は棚エリアだけにインジケータ、失敗・空なら棚は無言で非表示。
- 未検証: 実機での見た目（Actionsビルド→本人がインストール後に確認）。Actions枠の都合でビルドが回るのは 2026-12-01 リセット後の見込み。

## 棚タップ時のラジオ継続（2026-12-04、本人依頼「直して」）
- 発端（本人フィードバック）: 棚がランダムプレイリスト的でなく若干不満。おすすめを持ってきているはずなのに既存の曲しか流れない。実測では中継 /home のデータは正常（認証あり12棚、曲のミックス・毎日のおすすめには新規曲も含まれる、おすすめミックスは /playlist で400曲取得可）。問題は再生方式で、棚タップでは棚の固定リスト（最大20曲）しかキューに入らず、本家YTMのようなラジオ継続がなかった。先頭棚が履歴系（もう一度聴く等）なのも既存曲感を強めていた。
- 中継（K70 relay.py、バックアップ relay.py.bak-20261204-radio）: GET /radio?videoId=<id> を追加。/home・/playlist と同じ認証付き ytmusicapi クライアントで get_watch_playlist(videoId, radio=True, limit=50) を呼び、認証失敗時は未認証へフォールバック。watch トラックは形式が playlist と違う（duration は "length" の "M:SS" 文字列、サムネは "thumbnail" 単数キー）ため専用正規化 radio_song_json で /playlist と同じ形（videoId/title/artist/album/duration[秒]/thumbnail）に揃える。**シード曲自身（常に先頭に入る）は中継側で除去**し、応答内の重複も潰す。relay は再起動済み（run.sh を setsid nohup で再投入、PID交代を確認）。実測（K70 localhost）: /health OK、/radio?videoId=8JD3qIErHYw（夜と青）→ 49曲・シード混入なし・全て一意（例: アカシア／BUMP OF CHICKEN、アスノヨゾラ哨戒班、だれかの心臓になれたなら）。
- アプリ: RelayClient.radio(seedVideoId:)（失敗時は空＝無言で棚キューだけ再生）、DirectPlayer.appendToQueue(_:ifQueueMatches:)（取得開始時点のキューの videoId 列と一致しない＝別リストに差し替わっていたら追加を捨てる。既キューとの重複は除外。新規分は再生順の末尾へラジオ順のまま追加＝シャッフル時も二重シャッフルしない）、AppState.extendQueueWithRadio（再生開始後に detached Task で取得・追加、再生はブロックしない）。HomeShelfRow.play が playDirectList の後にこれを呼ぶ。プレイリスト/アルバムタップ（/playlist を開く）と MA ルートの挙動は変更なし。
- 未検証: 実機での体感（Actionsビルド→本人がインストール後に確認）。棚の並び順自体（履歴系が先頭）は YTM の /home の順のままで今回は触っていない。

## デザイン監査の小物ポリッシュ（2026-12-01、本人承認「判断不要の小物だけ」）
- 新規導入スキル（Impeccable / ui-ux-pro-max）の監査指摘のうち、見た目を変えないものだけを適用。対象外（本人の判断が要るもの）は未実施: コントラスト保証（スクリム強化）、クロスフェード、FlashRow 保持時間、シークバー、画像キャッシュ、Dynamic Type 逃がし、余白リズムのトークン化。
- 44ptタッチターゲット: NowPlayingView の副操作行（シャッフル/リピート/保存/停止/キュー）と前・次曲ボタンの当たり判定を frame(min 44) + contentShape で拡張（グリフ寸法は不変）。
- VoiceOver: 再生画面のアイコンボタンに日本語ラベル付与（再生/一時停止・前/次・シャッフル・リピート・保存・停止・キュー）。シャッフル/リピートは accessibilityValue（オン/オフ、全曲/1曲）と isSelected trait で状態も通知。
- アクセント統一: NowPlayingView 内の accentOn 二重定義を削除し、AppBackground の appAccentOn に一本化（色値は同一）。白の不透明度は役割と値の対応が画面ごとに一貫せず、クリーンにトークン化できないため今回は据え置き。
- 行サムネ統一: Queue/Library/DirectQueue の行アートワーク 52→56pt（プレイリスト/検索行に一致）。PlaylistsView の Divider 左余白 88→86（本文開始位置に一致）。
