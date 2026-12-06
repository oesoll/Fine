import Foundation

/// Fine이 새로 여는 Codex 대화에만 따로 로그인한 ChatGPT 계정을 쓴다. 선택 사항이다:
/// `~/.fine/codex/auth.json`이 없으면 아무것도 바뀌지 않는다. 로그인은 폴더를 만든 뒤
/// `CODEX_HOME=~/.fine/codex codex login`.
///
/// Codex는 로그인을 `$CODEX_HOME/auth.json`에서만 읽고, 로그인 파일만 따로 가리키는 설정은 없다.
/// 그래서 Fine 탭에는 다른 `CODEX_HOME`을 주되, 그 폴더는 계정만 다르고 나머지는 사용자 Codex 폴더와 같아야 한다.
/// 설정·훅·스킬·대화 기록이 갈리면 sm은 대화를 못 찾아 처음부터 다시 띄우고, peer와 Fine 목록도 그 대화를 잃는다.
/// 그래서 이 폴더는 계정이나 프로세스에 묶인 항목만 빼고 사용자 Codex 폴더를 심볼릭 링크로 비추고(`mirror`),
/// SQLite 상태는 `CODEX_SQLITE_HOME`으로 사용자 쪽 것을 함께 쓴다.
/// 한계: 이 계정 대화의 threads.rollout_path는 `~/.fine/codex/sessions/…`로 적힌다(파일은 링크를 따라
/// 사용자 폴더에 있다). 이 폴더를 지우면 그 경로만 끊긴다 — sm·peer·Fine은 sessions를 직접 뒤져서 상관없다.
///
/// 대화는 만든 계정에 묶인다(rollout의 `account_scoped`, threads.creator_account_id). 그래서 이어 열 때는
/// 그 대화를 만든 계정을 따른다: 이 계정이 만든 대화만 이 계정으로, 나머지는 원래 계정으로.
///
/// 탭 안에서 띄운 하위 에이전트가 이 계정을 물려받지 않게 하는 것은 Codex 설정 몫이다 — sm은 CODEX_HOME을
/// 그대로 넘긴다. `[shell_environment_policy] exclude = ["CODEX_HOME", "CODEX_SQLITE_HOME"]`이면 도구 셸에 안 간다.
struct FineCodexAccount {
    let home: URL
    let userHome: URL

    static var current: FineCodexAccount {
        FineCodexAccount(home: FinePaths.home.appendingPathComponent(".fine/codex", isDirectory: true),
                         userHome: FinePaths.codexHome())
    }

    /// 이 폴더에 로그인한 ChatGPT 워크스페이스. 로그인하지 않았으면 nil이고, 그때 Fine은 이 계정을 쓰지 않는다.
    var accountID: String? {
        guard home.standardizedFileURL != userHome.standardizedFileURL,
              let data = try? Data(contentsOf: home.appendingPathComponent("auth.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = object["tokens"] as? [String: Any],
              let id = tokens["account_id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// 비추지 않는 항목: 로그인, 계정마다 다른 모델 목록과 앱 캐시, 다른 로그인으로 도는 공유 데몬·IPC 소켓,
    /// 프로세스 임시 폴더, SQLite가 잠깐 만드는 곁파일(SQLite는 링크를 풀어 진짜 파일 옆에 둔다).
    static func isAccountLocal(_ name: String) -> Bool {
        name.hasPrefix("auth") || name == "models_cache.json" || name == "cache"
            || name == "app-server-daemon" || name == "app-server-control" || name == "ipc"
            || name == "tmp" || name == ".tmp"
            || name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal")
    }

    /// 이 launch에 붙일 환경. 이 계정을 쓰지 않으면 빈 사전이다.
    func environment(
        for launch: QuickLaunch,
        creator: (String) -> String? = { HarnessSessionStore.local.codexCreatorAccount(sessionID: $0) }
    ) -> [String: String] {
        guard let accountID else { return [:] }
        switch launch {
        case .blank, .initialPrompt:
            break
        case .resume(let sessionId):
            guard creator(sessionId) == accountID else { return [:] }
        case .resumeLatest:
            return [:]   // "마지막 대화"가 어느 계정 것인지는 Codex가 고르기 전엔 모른다
        }
        mirror()
        return [
            "CODEX_HOME": home.path,
            "CODEX_SQLITE_HOME": ProcessInfo.processInfo.environment["CODEX_SQLITE_HOME"] ?? userHome.path,
        ]
    }

    /// 사용자 Codex 폴더의 항목을 이 폴더에 링크로 비춘다. 띄울 때마다 불러서 Codex가 새로 만든 항목도 따라온다.
    func mirror(fileManager: FileManager = .default) {
        try? fileManager.createDirectory(at: home, withIntermediateDirectories: true)
        for name in (try? fileManager.contentsOfDirectory(atPath: home.path)) ?? [] {
            let path = home.appendingPathComponent(name).path
            // 가리키던 것이 사라진 링크만 걷어낸다. 이 계정만의 진짜 파일은 건드리지 않는다.
            if (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil, !fileManager.fileExists(atPath: path) {
                try? fileManager.removeItem(atPath: path)
            }
        }
        for name in (try? fileManager.contentsOfDirectory(atPath: userHome.path)) ?? [] where !Self.isAccountLocal(name) {
            let link = home.appendingPathComponent(name)
            // 이미 있는 것(링크든, Codex가 이 폴더에 만든 진짜 파일이든)은 그대로 둔다.
            guard (try? fileManager.attributesOfItem(atPath: link.path)) == nil else { continue }
            try? fileManager.createSymbolicLink(at: link, withDestinationURL: userHome.appendingPathComponent(name))
        }
    }
}
