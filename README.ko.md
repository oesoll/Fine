# Fine

[English](README.md) · 한국어 · [日本語](README.ja.md) · [中文](README.zh.md)

Claude Code에서 수정하던 코드와 Codex에 맡긴 검토를 맥의 한 사이드바에서 오갈 수 있습니다. 설치해 둔 CLI의 계정과 대화 기록을 그대로 씁니다.

![왼쪽에는 두 대화가, 오른쪽에는 선택한 대화의 변경 사항이 보입니다.](media/sidebar.png)

## 설치

Apple Silicon 맥, macOS 26 이상이 필요합니다. [seol](https://github.com/oesoll/seol#install)을 설치하면 앱과 CLI가 함께 들어옵니다. Fine만 설치하려면 Xcode와 macOS 26 SDK로 빌드하세요.

```sh
git clone https://github.com/oesoll/Fine.git
cd Fine
./scripts/package-app.sh release
ditto .build/Fine.app /Applications/Fine.app
mkdir -p ~/.local/bin
install -m 755 .build/release/fine-cli ~/.local/bin/fine
```

`~/.local/bin`을 `PATH`에 추가하고 원하는 CLI에 로그인하세요. Claude Code와 `agy`는 승인 요청을 건너뛰고, Codex는 승인과 샌드박스가 해제된 상태로 실행됩니다. 직접 옵션을 정하려면 `fine shell`에서 실행하세요.

seol이 관리하는 세션은 앱을 종료해도 계속 실행됩니다. **Fine에서 탭을 닫으면 해당 세션도 종료됩니다.** [SpaceManager](https://github.com/oesoll/SpaceManager)에서 에이전트 패널만 닫는 것과 다릅니다. seol 없이 실행한 프로세스는 앱을 종료하면 끝납니다.

**열린 대화**에서 탭을 길게 누르면 그 탭을 담은 새 폴더가 생깁니다. 탭을 폴더 이름에 끌어 놓으면 폴더로 옮기고, 다른 탭 가운데에 놓으면 하위 탭으로 묶습니다. 우클릭 메뉴에서 이름과 색상을 바꾸거나 **폴더 풀기**로 탭을 닫지 않고 꺼낼 수 있습니다.

## CLI

```sh
fine doctor            # 뭐가 준비됐고 뭐가 빠졌는지, 그리고 채우는 방법
fine appearance dark   # 바로 반영됩니다
fine tabs              # 지금 뭐가 열려 있는지
fine find zeb 브라우저 만든 세션   # 최근 대화에서 Haiku가 골라 다시 엽니다 (홈에서 ⌘F)
```

홈에서 ⌘F를 누르거나 `fine find`를 실행하면 검색어와 최근 대화 일부를 Claude Code를 통해 Haiku에 보냅니다. 사이드바에서 직접 선택할 수도 있습니다.

[Fine CLI](skills/fine-setup/SKILL.md) · [GhosttyTerminal](https://github.com/oesoll/GhosttyTerminal) · [ascii.rest](https://github.com/bas3line/ascii) (bas3line) · [Lobe Icons](https://github.com/lobehub/lobe-icons)

[MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
