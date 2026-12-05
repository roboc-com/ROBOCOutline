# ROBOC Outline

[English](README.md) · 日本語

ROBOC Outline は、見出しと本文を一つの編集画面で扱える macOS 用アウトラインエディタです。見出しを折りたたんだり、階層を変えたりしながら文章を組み立てられます。文書はプレーンテキストで保存されるので、ほかのテキストエディタでも読み返せます。

フォルダをワークスペースとして開くと、ファイル一覧から複数の文書を開けます。見出し一覧から長い文書の目的の箇所に移動したり、ワークスペース内の文書を検索したりできます。

このリポジトリは ROBOC Outline の公式開発リポジトリです。メンテナーによる開発と外部からの PR の受け入れをここで行い、Mac App Store 版もここからリリースします。開発ビルドの製品名も「ROBOC Outline」です。

## Mac でビルドする

アプリの動作対象は macOS 14.6 以降です。開発には macOS 用の Xcode を使用します。以下はリポジトリのルートから実行します。

```sh
xcodebuild -project SingleTextOutline/SingleTextOutline.xcodeproj \
  -scheme SingleTextOutline -configuration Debug \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

Xcode で実行するときは、同じプロジェクトを開き、スキームに `SingleTextOutline`、実行先に自分の Mac を選びます。テストは Xcode の Product → Test から実行できます。

## 公式版と派生版

公式版は「ROBOC Outline」の名前で [Mac App Store](https://apps.apple.com/jp/app/roboc-outline/id6783617247) から配布しています。ソースコードは [MIT License](LICENSE) で利用できます。このライセンスによるコードの利用許諾には、公式のアプリ名および公式アイコンを派生版のブランドとして使う許諾は含まれません。

派生版を配布する際は、別のアプリ名と独自のアイコンを使用してください。説明文などで「ROBOC Outline をもとに開発」と派生元を示すことは歓迎します。PR の準備や手元での動作確認のためにアプリを改名する必要はありません。

## 不具合報告・開発への参加

不具合の報告や機能の提案は GitHub Issues へお願いします。変更を提案する方は [コントリビューションガイド](CONTRIBUTING.ja.md) をご覧ください。
