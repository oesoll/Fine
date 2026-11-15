---
name: fine
description: Fine macOS 앱의 탭·대화·터미널을 fine CLI로 제어하거나 Fine 탭의 화면을 읽고 칠 때 사용한다. Fine 탭 에이전트에게 말을 거는 일은 sm 세션이면 peer say가 맡는다.
---

# Fine

앱 상태는 `fine` CLI로 읽고 바꾼다. `fine --help`에서 현재 명령을 확인하고, 먼저 `fine ping`, `fine --json windows`, `fine --json tabs`로 실행 중인 창과 탭을 찾는다. `~/.fine/window-states.json`을 직접 고치면 실행 중인 앱과 어긋난다.

## 주소와 대화

Fine 탭은 이름·index·ID로, 또는 `fine:<UUID 접두사>`로 지정한다(접두사는 탭 하나에만 맞아야 한다). `fine resolve <tab>`은 고정 주소 `fine:<UUID>`를, `fine id`는 지금 탭의 주소를 돌려준다.

sm 세션을 보는 탭(`fine --json tabs`의 `smSession`)의 에이전트와는 `peer say <이름> "…"`로 말한다. `fine msg`도 그런 탭에는 peer로 보낸다. 화면에 치지 않으므로 사람이 쓰던 초안이나 선택 화면을 건드리지 않고, 읽기도 Enter도 필요 없다.

그 밖의 탭(Fine이 직접 띄운 터미널)은 화면에 친다. 치기 전에 반드시 읽는다. 선택·승인 화면에 보지 않고 친 Enter는 사람이 할 결정을 대신한다.

```bash
fine read <tab> 20
fine msg <tab> '검토 결과입니다.'
fine read <tab> 20
fine keys <tab> Enter
```

`fine send`는 꼬리표 없이 글자만 넣고, `fine msg`는 `[from 이름@fine:1a2b3c4d]` 꼬리표를 붙인다(첫 메시지에만 `reply: fine msg …` 답장 명령이 붙는다). `keys Enter`가 제출이다. send·keys·msg는 같은 발신자의 앞선 읽기 하나를 소비하므로 다음 행동 전에 다시 읽는다. 탭의 프로세스가 바뀌었거나 읽은 지 600초가 지났으면 거부된다. 발신자는 `FINE_TAB_ID`(Fine 탭 안) 또는 `PEER_NAME`(sm 세션 안)이고, 기록은 `~/.fine/bridge`에 있다.

같은 Fine 창 안은 자유롭다. 다른 창의 탭에 치려면 사용자 승인을 받은 뒤 `fine trust <tab>`으로 남긴다. 메시지를 받은 탭은 승인 없이 답장할 수 있다. 에이전트에게 제출한 뒤 답장을 기다리며 화면을 반복 조회하지 않는다.

tmux 패널(`%id`, `tmux:label`)과 다른 호스트 주소(`arch:label`, `mac:fine:<UUID>`)는 tmux-bridge가 PATH에 있을 때만 그쪽으로 넘어간다. 없으면 무엇이 필요한지 말하고 끝난다. 다른 기계의 에이전트에게는 `peer say NAME@HOST`가 길이다.

## 화면과 대화 기록

- `fine read <tab> [lines]`: 지금 상호작용할 터미널 버퍼. 읽기 가드를 충족한다.
- `fine transcript <tab> -n 20`: Claude·Codex·OpenCode의 구조화된 대화 기록. 터미널 화면 확인이나 읽기 가드를 대신하지 않는다.
- `fine list`, `fine resume <session-id>`, `fine models`: 최근 대화, 재개, 실제 모델 선택지.
- `fine hide|unhide <session-id>`, `fine hidden`: 최근 목록에서 대화를 숨기거나 되돌린다. transcript는 남으므로 `resume`은 계속 된다.

## 실행과 검증

제어 소켓은 `~/.fine/control.sock`이다. CLI가 연결되지 않으면 `fine ping`과 실행 중인 빌드부터 확인한다. 업데이트한 빌드는 앱을 다시 열어야 적용된다; 현재 작업에 재시작 승인이 있으면 그대로 진행한다.

테스트 앱은 **`FINE_HOME`으로 데이터 경로를 명시**한다. macOS Foundation은 셸의 HOME 변경만으로 격리되지 않는다. sm 세션 층과 sm 노치는 `FINE_HOME`으로 격리되지 않으므로 `FINE_SM_MODE=0 FINE_SM_NOTCH=0`도 준다. 저장소의 `scripts/test-bridge-e2e.py`는 별도 데이터·하네스 스텁·tmux 서버를 사용하고, tmux-bridge가 없는 PATH로도 Fine 탭을 다뤄 보며, 실제 앱 소켓이 유지됐는지도 확인한다(증거 파일 위치는 `FINE_E2E_EVIDENCE`).
