# Fine

[English](README.md) · [한국어](README.ko.md) · [日本語](README.ja.md) · 中文

在 Mac 上，用同一个侧边栏切换 Claude Code 的修改和 Codex 的审查意见。Fine 沿用各个 CLI 的账号和对话记录。

![左侧列出两个对话，右侧显示选中对话中的代码改动。](media/sidebar.png)

## 安装

需要 Apple 芯片的 Mac 和 macOS 26 或更高版本。[seol](https://github.com/oesoll/seol#install) 包含应用和命令行工具。如果只用 Fine，请使用 Xcode 和 macOS 26 SDK 构建。

```sh
git clone https://github.com/oesoll/Fine.git
cd Fine
./scripts/package-app.sh release
ditto .build/Fine.app /Applications/Fine.app
mkdir -p ~/.local/bin
install -m 755 .build/release/fine-cli ~/.local/bin/fine
```

把 `~/.local/bin` 加入 `PATH`，并登录要使用的 CLI。Fine 启动 Claude Code 和 `agy` 时会跳过权限确认，启动 Codex 时会关闭审批和沙箱。要自行指定选项，请从 `fine shell` 启动。

退出应用后，seol 管理的会话仍在运行，但**关闭 Fine 标签页会结束对应的会话**。这与在 [SpaceManager](https://github.com/oesoll/SpaceManager) 中关闭智能体窗格不同。单独使用 Fine 时，退出应用也会结束进程。

## CLI

```sh
fine doctor            # 哪些已就绪、哪些还缺，以及怎么补上
fine appearance dark   # 立即生效
fine tabs              # 现在开着什么
fine find 做 zeb 浏览器的那次对话   # 由 Haiku 从最近的对话里挑出来重新打开（主页按 ⌘F）
```

在主页按 ⌘F 或运行 `fine find` 时，Fine 会通过 Claude Code 将搜索词和近期对话片段发送给 Haiku。也可以直接从侧边栏选择。

[Fine CLI](skills/fine-setup/SKILL.md) · [GhosttyTerminal](https://github.com/oesoll/GhosttyTerminal) · [ascii.rest](https://github.com/bas3line/ascii) (bas3line) · [Lobe Icons](https://github.com/lobehub/lobe-icons)

[MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
