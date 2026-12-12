# Fine

[English](README.md) · [한국어](README.ko.md) · 日本語 · [中文](README.zh.md)

Mac のサイドバーで、Claude Code の変更と Codex のレビューを切り替えられます。お使いの CLI のアカウントと会話履歴をそのまま利用します。

![左の会話一覧から選んだ変更内容が右側に表示されます。](media/sidebar.png)

## インストール

Apple シリコン搭載の Mac と macOS 26 以降が必要です。[seol](https://github.com/oesoll/seol#install) にはアプリと CLI が含まれます。単体で使う場合は Xcode と macOS 26 SDK でビルドします。

```sh
git clone https://github.com/oesoll/Fine.git
cd Fine
./scripts/package-app.sh release
ditto .build/Fine.app /Applications/Fine.app
mkdir -p ~/.local/bin
install -m 755 .build/release/fine-cli ~/.local/bin/fine
```

`~/.local/bin` を `PATH` に追加し、各 CLI にログインしてください。Claude Code と `agy` は承認を省略し、Codex は承認とサンドボックスを無効にして起動します。自分で設定する場合は `fine shell` から起動してください。

seol が管理するセッションはアプリ終了後も動作しますが、**Fine でタブを閉じるとセッションも終了します。** [SpaceManager](https://github.com/oesoll/SpaceManager) でエージェントのペインを閉じた場合とは異なります。単体版ではアプリの終了時にプロセスも終了します。

## CLI

```sh
fine doctor            # 何が整い、何が足りないか、そして埋める方法
fine appearance dark   # すぐ反映されます
fine tabs              # いま何が開いているか
fine find zebブラウザを作った会話   # 最近の会話からHaikuが選んで開き直します（ホームで⌘F）
```

ホームの ⌘F と `fine find` は検索語と最近の会話の一部を Claude Code 経由で Haiku に送信します。サイドバーで直接選ぶこともできます。

[Fine CLI](skills/fine-setup/SKILL.md) · [GhosttyTerminal](https://github.com/oesoll/GhosttyTerminal) · [ascii.rest](https://github.com/bas3line/ascii) (bas3line) · [Lobe Icons](https://github.com/lobehub/lobe-icons)

[MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
