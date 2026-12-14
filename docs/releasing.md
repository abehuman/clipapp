# ClipApp リリース手順

この文書は、ClipAppをMac App Storeを使わずにGitHub Releasesから配布し、
Sparkleで自動更新を届けるための正本である。通常は
`.github/workflows/release.yml`と`.github/workflows/pages.yml`を使い、
GitHub-hosted runner上で署名、Apple Notarization、Release公開、GitHub Pagesへの
appcast配信まで自動化する。

## 普段あなたがやることは3つだけ

初回設定が完了した後は、この3つだけ行う。

1. Codexへ「次のバージョンをリリースして」と依頼する。
2. Codexからpush前の確認を求められたら、対象バージョンを確認して承認する。
3. GitHub Actionsの`release`承認ボタンを押し、完了後にダウンロードしたClipAppを
   起動して動作を確認する。

バージョン変更、テスト、commit、tag作成、署名、Notarization、DMG作成、GitHub
Release、Sparkle appcastの更新はCodexとGitHub Actionsが行う。証明書やAPI Keyの
更新を求められない限り、以下の詳細手順を毎回読む必要はない。

> ここから下は、Codexが作業するとき、初回設定をやり直すとき、または障害から
> 復旧するときの詳細資料である。

## 結論

初回設定が終われば、リリースごとにローカルMacで署名する必要はない。

```text
mainへpush
  → v<version>タグをpush
  → タグを検証して全テストを実行
  → GitHubでrelease Environmentを承認
  → Developer ID署名
  → Apple Notarization
  → Draft Releaseの検証
  → GitHub Release公開
  → appcastをmainへ記録
  → 新しいmain commitからGitHub Pagesへappcast公開
  → 公開appcastが生成物と一致することを検証
```

通常のリリースは`v1.4.3`のようなタグを`origin`へpushして開始する。
ランナーの切り替え時は、同じタグを指定してRelease workflowを手動実行できる。

## 用語

| 用語 | 役割 |
| --- | --- |
| Developer ID署名 | ClipAppが正規の開発者によって作られ、改ざんされていないことをmacOSへ示す |
| Notarization | Appleがアプリの署名と悪意あるコードの有無を自動検査する。App Store Reviewではない |
| Sparkle | ClipApp内の「Check for Updates…」と自動更新を提供する |
| appcast | Sparkleへ最新バージョン、ダウンロードURL、署名を伝えるXMLフィード |
| GitHub Environment | Release用Secretsを保管し、署名ジョブの前に手動承認を要求する境界 |

## 作業頻度

| 作業 | 場所 | 頻度 |
| --- | --- | --- |
| Developer ID証明書の作成と`.p12`エクスポート | Xcode / ローカルMac | 初回と証明書更新時 |
| App Store Connect Team API Keyの作成 | App Store Connect | 初回と鍵のローテーション時 |
| Sparkle秘密鍵のエクスポートとバックアップ | ローカルMac | 初回。鍵は原則維持する |
| GitHub `release` EnvironmentとSecretsの設定 | GitHub | 初回と認証情報更新時 |
| GitHub PagesをActions方式へ変更 | GitHub | 初回のみ |
| バージョン更新、テスト、mainへのpush | ローカル | 毎回 |
| バージョンタグのpush | ローカル | 毎回 |
| `release` Environmentの承認 | GitHub Actions | 毎回 |
| ダウンロード版とSparkle更新の実機確認 | Mac | 毎回 |

## 常に守ること

- push先はユーザー所有の`origin`だけとし、Clipy本家の`upstream`へは絶対に
  pushしない。
- 証明書、`.p12`、`.p8`、Sparkle秘密鍵、パスワードをリポジトリ、Issue、
  workflowログ、Release assetへ入れない。
- Base64は暗号化ではない。GitHub Environment Secretsと承認ルールが保護境界で
  ある。
- appcastが参照するRelease assetsを先に公開し、その後にappcastを公開する。
- 公開済みRelease assetを別内容で置き換えない。変更が必要ならバージョンを
  上げ、再ビルド、再署名、再Notarizationする。
- push済みのバージョンタグを移動または再利用しない。
- 公式配布DMGはAPFS形式からLZFSE圧縮で作成し、Developer ID Applicationで署名、
  Notarization、stapleする。内部のappも署名、Notarization、staple済みにする。
- GitHub Actionsの成功だけで完了とせず、公開物をMacへダウンロードして確認する。

## 初回だけ行う準備

### 1. Release workflowを`main`へ導入する

`.github/workflows/release.yml`、`.github/workflows/pages.yml`、リリース用
スクリプト、設定ファイル、この文書をコミットして`origin/main`へpushする。
workflowがGitHubに存在する前にタグをpushしない。

push前に必ず対象を確認する。

```sh
git status --short --branch
git remote -v
git diff --check
```

`origin`が`https://github.com/abehuman/clipapp.git`、`upstream`が
`https://github.com/Clipy/Clipy.git`であることを確認する。

### 2. Developer ID Application証明書を用意する

GitHub上の一時MacがClipAppへDeveloper ID署名できるよう、証明書と秘密鍵を
パスワード付きPKCS#12ファイルとしてエクスポートする。

1. Xcodeで **Xcode > Settings > Accounts** を開く。
2. Apple Accountとチームを選択する。
3. **Manage Certificates** を開く。
4. `Developer ID Application`証明書を確認する。なければ作成する。
5. 対象証明書をControlクリックし、**Export Certificate** を選ぶ。
6. 暗号化ストレージへ`.p12`として保存し、強い専用パスワードを設定する。

ローカルで次を実行し、`Developer ID Application`が有効なidentityとして
表示されることを確認する。

```sh
security find-identity -v -p codesigning
```

`.p12`とパスワードの両方を取得した人は、Developer ID名義でソフトウェアへ
署名できる。別々に保管し、GitHub登録後も暗号化したオフラインバックアップを
残す。

### 3. App Store Connect Team API Keyを用意する

この鍵はGitHub runnerがAppleのNotary serviceへ認証するために使う。Individual
API Keyは`notarytool`に使えないため、Team API Keyを作成する。

1. App Store Connectで **Users and Access > Integrations** を開く。
2. **App Store Connect API > Team Keys** を選ぶ。
3. **Generate API Key**を選ぶ。
4. `ClipApp GitHub Release`など用途が分かる名前を付ける。
5. Notarizationに必要な最小権限を持つroleを選ぶ。
6. `.p8`をダウンロードする。
7. Key IDとIssuer IDを安全な場所へ控える。

`.p8`は一度しかダウンロードできない。失った場合は古い鍵をrevokeし、新しい
Team API Keyを作成する。

登録前に、アプリを送信しない読み取り操作で認証を確認できる。

```sh
xcrun notarytool history \
  --key /secure/path/AuthKey_KEY_ID.p8 \
  --key-id YOUR_KEY_ID \
  --issuer YOUR_ISSUER_ID
```

### 4. Sparkle秘密鍵をバックアップする

既存のClipAppは`ClipApp/Supporting Files/Info.plist`内の`SUPublicEDKey`を信頼して
更新を検証する。対応する秘密鍵はログインKeychainの
`jp.co.aiv.clipApp`アカウントにある。

Swift packagesが未解決なら、最初に次を実行する。

```sh
xcodebuild -resolvePackageDependencies \
  -project ClipApp.xcodeproj \
  -scheme ClipApp \
  -clonedSourcePackagesDirPath build/SourcePackages
```

秘密鍵を暗号化ストレージへエクスポートする。

```sh
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys \
  --account jp.co.aiv.clipApp \
  -x /secure/path/clipapp-sparkle-private-key
```

次の2つが同じ公開鍵を表示することをローカルで確認する。

```sh
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys \
  --account jp.co.aiv.clipApp \
  -p

/usr/libexec/PlistBuddy \
  -c 'Print :SUPublicEDKey' \
  'ClipApp/Supporting Files/Info.plist'
```

秘密鍵の内容は表示、共有、commitしない。この鍵を失うと既存ユーザーへの更新が
困難になるため、GitHubとは別に暗号化バックアップを残す。

### 5. GitHub `release` Environmentを作成する

GitHubで次を開く。

```text
abehuman/clipapp > Settings > Environments > New environment
```

Environment名を正確に`release`とし、次の保護ルールを設定する。

- **Required reviewers**: リリース承認者を指定する。
- 一人運営で自分が開始したrunを自分で承認する場合、
  **Prevent self-review**はOFFにする。
- **Deployment branches and tags**: **Selected branches and tags**を選ぶ。
- Tag ruleとして`v*.*.*`を追加する。

Environment承認前には署名ジョブが開始されず、Environment Secretsもrunnerへ
渡らない。承認時にはタグ、対象commit、workflowの変更内容を確認する。

### 6. GitHub Environmentへ認証情報を登録する

Environment variableを1個登録する。

| 名前 | 内容 |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer Team ID。証明書subjectの`OU`またはApple Developer accountで確認する |

Environment secretsを6個登録する。

| 名前 | 内容 |
| --- | --- |
| `APPLE_DEVELOPER_ID_P12_BASE64` | パスワード付き`.p12`のBase64 |
| `APPLE_DEVELOPER_ID_P12_PASSWORD` | `.p12`のエクスポートパスワード |
| `APP_STORE_CONNECT_API_KEY_BASE64` | Team API Key `.p8`のBase64 |
| `APP_STORE_CONNECT_API_KEY_ID` | Team API KeyのKey ID |
| `APP_STORE_CONNECT_API_ISSUER_ID` | Team API KeyのIssuer ID |
| `SPARKLE_PRIVATE_KEY_BASE64` | エクスポートしたSparkle秘密鍵ファイルのBase64 |

`gh`を使う場合は、秘密情報を標準出力やshell historyへ表示せず登録する。

```sh
gh variable set APPLE_TEAM_ID \
  --env release \
  --repo abehuman/clipapp \
  --body 'YOUR_TEAM_ID'

base64 -i /secure/path/developer-id.p12 | \
  gh secret set APPLE_DEVELOPER_ID_P12_BASE64 \
    --env release --repo abehuman/clipapp
gh secret set APPLE_DEVELOPER_ID_P12_PASSWORD \
  --env release --repo abehuman/clipapp

base64 -i /secure/path/AuthKey_KEY_ID.p8 | \
  gh secret set APP_STORE_CONNECT_API_KEY_BASE64 \
    --env release --repo abehuman/clipapp
gh secret set APP_STORE_CONNECT_API_KEY_ID \
  --env release --repo abehuman/clipapp
gh secret set APP_STORE_CONNECT_API_ISSUER_ID \
  --env release --repo abehuman/clipapp

base64 -i /secure/path/clipapp-sparkle-private-key | \
  gh secret set SPARKLE_PRIVATE_KEY_BASE64 \
    --env release --repo abehuman/clipapp
```

値そのものは再表示せず、名前が揃っていることだけを確認する。

```sh
gh variable list --env release --repo abehuman/clipapp
gh secret list --env release --repo abehuman/clipapp
```

GitHub登録と暗号化オフラインバックアップを確認した後、Downloadsなどに残った
不要な平文コピーを削除する。

### 7. GitHub PagesをActions方式へ変更する

GitHubで次を開く。

```text
Settings > Pages > Build and deployment > Source
```

Sourceを**GitHub Actions**へ変更する。Release workflowはGitHub Release assetsを
公開して署名済みappcastを`main`へ記録した後、Pages workflowを`main`から起動する。
Pages workflowは`docs/`をartifactとしてdeployする。タグ上の同じcommit SHAから
Pagesを再deployすると以前のartifactが再利用される場合があるため、Releaseの
タグSHAからPagesを直接deployしない。

変更直後に既存appcastが引き続き取得できることを確認する。

```sh
curl --fail --location \
  https://abehuman.github.io/clipapp/appcast.xml \
  --output /tmp/clipapp-appcast.xml
xmllint --noout /tmp/clipapp-appcast.xml
```

問題がある場合はPages Sourceを
**Deploy from a branch > main > /docs**へ戻せる。

## 毎回の自動リリース手順

以下では`1.4.3`を例にする。実際には現在公開中のバージョンより大きいsemantic
versionを使う。

### 1. リリース対象を確定する

- リリースに含めるcommitと変更を確認する。
- 意図しない変更、秘密情報、ローカル生成物がないことを確認する。
- 変更された機能に必要な手動テストを完了する。
- 公開後にユーザーへ説明する変更点を整理する。

```sh
git status --short --branch
git log --oneline --decorate -10
git diff --check
```

### 2. バージョンを更新する

`Configurations/ClipApp.xcconfig`の2項目を同じ値にする。

```text
MARKETING_VERSION = 1.4.3
CURRENT_PROJECT_VERSION = 1.4.3
```

両方とも現在のappcastより新しい`<major>.<minor>.<patch>`形式にする。

### 3. テストとバージョン検証を実行する

```sh
xcodebuild \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  -scheme ClipApp \
  -project ClipApp.xcodeproj \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  -skipMacroValidation \
  test

scripts/validate-release-version.sh v1.4.3
git diff --check
```

テスト失敗、version不一致、現在のappcast以下のversionがある場合は先へ進まない。

### 4. リリース準備をcommitして`origin/main`へpushする

```sh
git status --short
git add Configurations/ClipApp.xcconfig
git diff --cached
git diff --cached --check
git commit -m "Prepare ClipApp 1.4.3 release"
git push origin main
```

機能変更やリリースノートも同じrelease commitへ含める場合は、対象パスを明示的に
stageする。`git add .`で意図しないファイルを含めない。

この`main` pushでは通常CIだけが動き、アプリはまだ公開されない。

### 5. `origin/main`とrelease commitが一致することを確認する

```sh
git fetch origin main
git status --short --branch
test "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)"
```

worktreeがcleanで、ローカル`HEAD`と`origin/main`が一致してからタグを作る。
署名・公開の条件はタグ上の`Validate release`が判定する。`main`へのpushとcommitの
一致確認が済んだらタグをpushでき、通常CIは並行して進む。

### 6. annotated version tagをpushする

```sh
version=1.4.3
git tag -a "v$version" -m "Release ClipApp $version"
git push origin "v$version"
```

このtag pushがRelease workflowの開始操作である。タグは
`origin/main`上のrelease commitを指していなければならない。

### 7. Validate jobを確認する

GitHubで次を開く。

```text
Actions > Release > 対象のv1.4.3 run
```

`Validate release` jobはSecretsを使う前に次を確認する。

- タグが`v<major>.<minor>.<patch>`形式である。
- タグ、`MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`が一致する。
- release commitが`origin/main`上にある。
- タグ内、現在の`main`、公開中のappcastより新しいversionである。
- 全テストが成功する。

ここで失敗した場合、署名Secretsはrunnerへ渡らず、Releaseも公開されない。

### 8. `release` Environmentを承認する

Validate成功後、署名jobは`Waiting`状態になる。

```text
Review deployments > release > Approve and deploy
```

承認前に次を確認する。

- 対象repositoryが`abehuman/clipapp`である。
- タグとversionが意図したものか。
- タグが指すcommitが確認済みrelease commitか。
- Release workflow自体に未確認の変更がないか。

承認すると、Secretsを使った署名、AppleへのNotarization送信、GitHub Releaseの
一般公開まで自動で進む。

### 9. Releaseの3つのjobとPages workflowが完了するまで待つ

1. **Validate release**: version、main、公開appcast、テストを検証する。
2. **Sign, notarize, and publish**: 一時Keychainへ証明書を読み込み、署名、
   appとDMGのNotarization、staple、Sparkle署名、Draft検証、Release公開を行う。
   手動インストールとSparkle更新で共用するDMGは、作成直後とDraftから再取得した
   後の両方でmountされ、Finderレイアウト、Applicationsへのリンク、DMGとappの
   署名・stapled ticket・Gatekeeper判定、arm64 / x86_64、version、4つの
   ライセンス・通知ファイルが検証される。
3. **Record and publish Sparkle feed**: 署名済みappcastを`main`へbot commitし、
   その新しいcommit SHAからPages workflowを起動する。公開appcastが生成物と
   byte単位で一致するまで確認する。

`Pages / Deploy Pages from main` jobが`docs/`を配信する。実行IDと試行番号を付けた
名前で成果物をアップロードし、そのIDをGitHub Actionsの一覧で確認してからdeployする。

workflowは公開済みRelease assetsを上書きしない。GitHub-hosted runner上の
`.p12`、`.p8`、Sparkle秘密鍵、一時Keychainはjob終了時に削除され、runner自体も
破棄される。

### 10. GitHub上の公開結果を確認する

Releaseに最低限、次が存在することを確認する。

```text
ClipApp-<version>.dmg
```

DMG配布への切り替え前に公開したv1.4.2以前のZIPは変更または削除しない。

`.delta`が生成された場合は、その`.delta`も存在することを確認する。SHA-256は
workflow内部でアップロード前後を比較し、Release assetとしては公開しない。
Release本文の先頭に一般ユーザー向けダウンロードリンクとインストール手順が
表示されることも確認する。GitHubが自動生成する`Source code (zip)`と
`Source code (tar.gz)`はインストール用ではなく、Releaseから非表示にはできない。

```sh
gh release view v1.4.3 --repo abehuman/clipapp
curl --fail --location \
  https://abehuman.github.io/clipapp/appcast.xml \
  --output /tmp/clipapp-appcast-1.4.3.xml
xmllint --noout /tmp/clipapp-appcast-1.4.3.xml
```

さらに`main`へ次の形式のbot commitが追加されていることを確認する。

```text
Publish ClipApp 1.4.3 update feed
```

## 公開後のMac実機確認

### 1. ブラウザからClipApp DMGをダウンロードする

GitHub Releaseページをブラウザで開き、
`ClipApp-<version>.dmg`をダウンロードする。ブラウザ経由にすることで
macOSのquarantine属性を含む、実ユーザーに近い状態を確認できる。

DMGを開き、Finderウィンドウの案内どおり`ClipApp`を`Applications`へドラッグし、
Applicationsから通常どおり開く。

### 2. 署名、Notarization、CPU architectureを確認する

```sh
app_path=/Applications/ClipApp.app
codesign --verify --deep --strict --all-architectures --verbose=4 "$app_path"
xcrun stapler validate "$app_path"
spctl --assess --type execute --verbose=4 "$app_path"
lipo -archs "$app_path/Contents/MacOS/ClipApp"
```

- `codesign`が成功する。
- `stapler validate`が成功する。
- Gatekeeper assessmentが`Notarized Developer ID`としてacceptedになる。
- `lipo`が`arm64`と`x86_64`を含む。
- `ClipApp.app/Contents/Frameworks/Sparkle.framework`が存在する。

### 3. ClipAppの主要機能を確認する

- 設定でコピー音をONにし、`Command+C`で音が鳴る。
- コピー音をOFFにし、`Command+C`で音が鳴らない。
- `Command+Shift+V`で最初の選択可能項目が選択済みになる。
- 続けてReturnだけで貼り付けできる。
- ChromeまたはEdgeのaddress barで確認する。
- GitHub repository searchで確認する。
- Codex promptで確認する。
- GitHub **Go to file**で確認する。
- Login Item登録と、sign outまたは再起動後の起動を確認する。
- Accessibility permissionの付与と貼り付けを確認する。

### 4. Sparkleによる旧版からの更新を確認する

現在公開中の1つ前のバージョンをインストールしたMacで
**Check for Updates…**を実行する。

- 新versionが表示される。
- signature errorが出ない。
- downloadとinstallが完了する。
- ClipAppが再起動する。
- 再起動後のversionが新versionになっている。
- 更新後の署名とNotarizationが有効である。
- 既存設定、履歴、Accessibility behaviorが維持される。

次のリリースが`1.4.3`なら、`1.4.2 → 1.4.3`を確認する。

## 失敗時の対応

| 失敗地点 | 公開状態 | 対応 |
| --- | --- | --- |
| macOSランナーの割り当て待ち | Releaseなし | 署名jobの開始前に同じタグをIntelランナーで実行する |
| Validateで失敗 | Secrets未使用、Releaseなし | version、main、テスト、appcastを修正する。code変更が必要なら新しいversionとtagを使う |
| 署名またはNotarizationで失敗 | Releaseなし | notary logと証明書/API Keyを確認する。公開しない |
| Draft asset検証で失敗 | Draftのみ | 原因が一時的なら`Re-run failed jobs`。code変更が必要なら新versionを作る |
| appcast記録またはPages起動に失敗 | Releaseは公開済み、旧appcastのまま | Release workflowの**Re-run failed jobs**だけを実行する |
| Pages workflowが失敗 | Releaseは公開済み、mainには新appcast、liveは旧appcast | 下記の手順でPagesを再実行する |
| Pages成功後も公開appcastが一致しない | Releaseは公開済み、mainには新appcast、liveは旧appcast | 下記の手順で`main`からPagesを実行する |
| 公開後にアプリ不具合を発見 | Releaseとappcastは公開済み | assetを差し替えず、versionを上げて新しいReleaseを作る |

公開済みReleaseが存在するときに**Re-run all jobs**を実行すると、workflowは
公開済みassetsの置き換えを拒否して意図的に失敗する。後段だけが失敗した場合は
必ず**Re-run failed jobs**を使う。

push済みtagのcodeを修正する必要がある場合、tagを移動して再利用しない。次の
patch versionを作る。

### macOSランナーの切り替え

`macos-26`の割り当て待ちが5分を超えたら、runのジョブ状態を確認する。署名jobが
まだ開始していなければ、そのrunをキャンセルし、終了を確認してから同じタグを指定する。
Intelランナーでもタグ上の全テストと`release` Environmentの承認を通す。

```sh
gh workflow run release.yml --repo abehuman/clipapp \
  --ref "v$version" -f macos_runner=macos-26-intel
```

### Pagesの再実行

成果物の取得に失敗し、runのcommitが現在の`main`なら、Pagesの`Re-run failed jobs`を
実行できる。再実行では新しい成果物名が使われる。`main`が進んでいる場合は、配信する
appcastの版と、それを含む現在の`main`のSHAを指定してPagesを起動する。

```sh
gh workflow run pages.yml --repo abehuman/clipapp --ref main \
  -f expected_sha="$main_sha" -f expected_version="$version"
```

## 認証情報の更新

### Developer ID証明書

証明書の期限切れ、revoke、交換時は新しい`.p12`を作り、次を更新する。

- `APPLE_DEVELOPER_ID_P12_BASE64`
- `APPLE_DEVELOPER_ID_P12_PASSWORD`

有効期限内で秘密鍵も残っている既存のDeveloper ID Application証明書は、そのまま
使ってよい。理由なく新しい証明書へ切り替えない。

証明書を交換するときは、既存Secretsを更新する前に同じMac上で署名・Notarization
済みのRelease buildを作成する。新しい証明書を利用できるKeychainとNotarization用
環境変数を設定したうえでDMGを作成し、次を通す。

```sh
scripts/create-release-dmg.sh \
  /path/to/ClipApp.app <version> /path/to/output
scripts/notarize-release-dmg.sh \
  /path/to/output/ClipApp-<version>.dmg
scripts/verify-release-dmg.sh \
  /path/to/output/ClipApp-<version>.dmg <version>
```

さらに、別のMacまたはクリーンな利用者環境でも展開後のappを確認する。新しい
証明書での配布物が確認できるまで、既知の正常な旧証明書をrevokeしない。

### App Store Connect Team API Key

鍵を失った、漏えいした、またはローテーションする場合は新しいTeam API Keyを
作り、次を更新する。

- `APP_STORE_CONNECT_API_KEY_BASE64`
- `APP_STORE_CONNECT_API_KEY_ID`
- `APP_STORE_CONNECT_API_ISSUER_ID`

新しい鍵でNotarizationが成功したことを確認してから古い鍵をrevokeする。漏えい
が疑われる場合は確認を待たず、古い鍵を直ちにrevokeする。

### Sparkle秘密鍵

Sparkle秘密鍵は既存インストールが信頼する公開鍵と対になっている。通常のRelease
ごとに変更しない。失った場合や漏えいした場合は、Sparkleのkey rotation手順を
別途計画し、単純に新しい鍵へ差し替えない。

### GitHubのbranch protection

`Record and publish Sparkle feed` jobは`GITHUB_TOKEN`で`main`へcommitをpushし、
Pages workflowをdispatchする。後から`main`へbranch protectionやrulesetを
追加する場合は、workflowによるappcast pushとActions workflowのdispatchが
許可されるか確認する。許可されない場合、Releaseは公開されてもappcast公開jobが
失敗し、live appcastは旧versionのままになる。

## 手動リリースへの復旧

macOSランナーでリリースを進められない場合は、対象runの終了とタグのcommitを確認し、
同じソースをローカルでテストしてから配布物を作る。

### 1. ローカル署名設定

KeychainにDeveloper ID Application証明書と秘密鍵を用意する。`APPLE_TEAM_ID`には
証明書subjectの`OU`、`DEVELOPER_ID_APPLICATION_IDENTITY`には
`security find-identity -v -p codesigning`に表示される証明書のSHA-1を設定する。
ローカルでAppleへ送信する場合は、このチームの認証済み`asc`プロファイルを指定する。
GitHub Actionsと同じTeam API Keyを使う場合は、`APP_STORE_CONNECT_API_KEY_ID`、
`APP_STORE_CONNECT_API_ISSUER_ID`、`APP_STORE_CONNECT_API_KEY_PATH`を設定する。

```sh
export APPLE_TEAM_ID='YOUR_TEAM_ID'
export DEVELOPER_ID_APPLICATION_IDENTITY='YOUR_CERTIFICATE_SHA1'
```

`asc`を使う場合は`export CLIPAPP_ASC_PROFILE='YOUR_CLIPAPP_ASC_PROFILE'`も設定する。

### 2. 配布用アプリの書き出しとNotarization

`build-notarized-app.sh`はGitHub Actionsと同じArchiveとDeveloper ID書き出しを実行する。
IntelとApple Siliconの両方を含むことを確認し、Sparkleのヘルパーを含む全Mach-Oの
Developer ID、Team ID、セキュアタイムスタンプが揃ってからAppleへ送信する。
引数の`version`はcheckoutしたソースのバージョンに合わせる。

```sh
version=$(awk -F ' = ' '/^MARKETING_VERSION = / {print $2}' Configurations/ClipApp.xcconfig)
release_dir=$(mktemp -d "${TMPDIR:-/tmp}/ClipApp-release.XXXXXX")
scripts/build-notarized-app.sh "$version" "$release_dir"
```

署名の事前検証には`--sign-only`を指定する。署名用の2つの環境変数で書き出しと署名検証まで
実行できる。コマンドごとに新しい出力先を使う。

```sh
preflight_dir=$(mktemp -d "${TMPDIR:-/tmp}/ClipApp-signing.XXXXXX")
scripts/build-notarized-app.sh --sign-only "$version" "$preflight_dir"
```

### 3. 手動インストール・Sparkle共用DMGを作成する

```sh
app_path="$release_dir/export/ClipApp.app"
updates_dir="$release_dir/updates"
mkdir -p "$updates_dir"

scripts/create-release-dmg.sh \
  "$app_path" "$version" "$updates_dir"

scripts/notarize-release-dmg.sh \
  "$updates_dir/ClipApp-$version.dmg"

scripts/verify-release-dmg.sh \
  "$updates_dir/ClipApp-$version.dmg" \
  "$version"
```

DMGのNotarizationにはアプリと同じ認証設定を使う。GitHub Actionsでは、一時Keychainに
読み込んだDeveloper ID Application identityのSHA-1を自動選択する。

公式Releaseでは、ClipAppとApplicationsへのリンクを配置したDMGを手動
インストールとSparkle更新で共用する。検証スクリプトはDMGを実際にmountし、
Finderレイアウト、DMGとappの署名、stapled ticket、Gatekeeper判定、両
アーキテクチャ、versionを確認し、アプリ内の4つのライセンス・通知ファイルが
欠けていれば失敗する。

### 4. 署名済みappcastを生成する

```sh
scripts/generate-appcast.sh "$updates_dir" "$version"
```

必要に応じて古い`ClipApp-<version>.zip`または`.dmg`も`updates_dir`へ置き、
deltaを生成する。ZIPからDMGへ移行する最初のリリースでも、前版ZIPを一緒に
処理して旧版からの更新経路を維持する。
`docs/appcast.xml`や署名済みrelease notesを手編集せず、変更後はgeneratorを
再実行する。

### 5. 公開順序を守る

1. Draft GitHub Releaseを作る。
2. `ClipApp-<version>.dmg`と、生成された場合はdeltaを添付する。
3. Draft assetsをダウンロードして検証する。
4. GitHub Releaseを公開する。
5. Release assetsのURLが取得できることを確認する。
6. `docs/appcast.xml`をcommitし、`origin/main`へpushする。
7. Pages workflowの完了後、live appcastとRelease URLを確認する。
8. 旧版からSparkle updateを実行する。

## 公式参考資料

- [Apple: Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)
- [Apple: Share signing certificates with another Mac](https://developer.apple.com/documentation/xcode/sharing-your-teams-signing-certificates)
- [Apple: Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
- [Apple: Packaging Mac software for distribution](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)
- [Apple: Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
- [Apple: App Store Connect API](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/)
- [GitHub: Deployments and environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)
- [GitHub: Using secrets in GitHub Actions](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets)
- [GitHub: Installing an Apple certificate on macOS runners](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)
- [GitHub: Using custom workflows with GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)
- [GitHub: REST API endpoints for GitHub Pages](https://docs.github.com/en/rest/pages/pages)
- [GitHub deploy-pages: release eventで同じbuild versionが再利用される問題](https://github.com/actions/deploy-pages/issues/383)
- [Sparkle documentation](https://sparkle-project.org/documentation/)
- [Sparkle: Publishing an update](https://sparkle-project.org/documentation/publishing/)
