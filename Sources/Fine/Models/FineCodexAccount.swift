import Foundation

/// 새 대화는 지정한 로컬 계정을 쓰고, 자동 선택은 기존 Fine 로그인을 유지한다.
/// 자동 선택에서 `~/.fine/codex/auth.json`이 없으면 Codex 기본 로그인을 쓴다. 로그인은 폴더를 만든 뒤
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
/// 같은 워크스페이스의 다른 시트로 넘어가지 않도록 creator_user_id까지 대조한다.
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

    struct Owner: Equatable {
        let workspace: String
        let user: String?
    }

    // Only compare the local identity hints used by sm. Credentials stay in Codex's own files.
    private static func owner(profile: URL) -> Owner? {
        guard let data = try? Data(contentsOf: profile.appendingPathComponent("auth.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["auth_mode"] as? String == "chatgpt",
              let tokens = json["tokens"] as? [String: Any],
              let workspace = tokens["account_id"] as? String, !workspace.isEmpty,
              let token = tokens["access_token"] as? String, !token.isEmpty else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        var user: String?
        if parts.count == 3 {
            var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
            if let bytes = Data(base64Encoded: payload),
               let claims = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
               let auth = claims["https://api.openai.com/auth"] as? [String: Any] {
                user = auth["chatgpt_user_id"] as? String
            }
        }
        return Owner(workspace: workspace, user: user)
    }

    /// nil은 시작 중단, 빈 사전은 기존 기본 로그인이다. 새 탭과 기존 대화 재개 모두 한 번만 결정한다.
    func resolvedEnvironment(_ seat: String?, launch: QuickLaunch, root: URL = FinePaths.home,
                             creator: (String) -> Owner? = { HarnessSessionStore.local.codexCreator(sessionID: $0) })
        -> [String: String]? {
        let target: Owner? = if case .resume(let id) = launch { creator(id) } else { nil }
        if seat == nil, target == nil {
            switch launch {
            case .resume, .resumeLatest: return [:]
            case .blank, .initialPrompt:
                guard accountID != nil else { return [:] }
                mirror()
                return ["CODEX_HOME": home.path,
                        "CODEX_SQLITE_HOME": ProcessInfo.processInfo.environment["CODEX_SQLITE_HOME"] ?? userHome.path]
            }
        }

        let shared = root.appendingPathComponent(".codex")
        let rows = FreehandAccount.available(for: .codex, home: root)
        var profiles = rows.filter { seat == nil || $0.id == seat }.compactMap { $0.localProfile(home: root) }
        // Fine 설치만 있고 계정 선택기를 쓰지 않는 환경도 기존 두 로그인을 인식한다.
        if seat == nil, !FileManager.default.fileExists(atPath: root.appendingPathComponent(".config/kimicodexstatus/accounts.json").path) {
            profiles = [home, userHome]
        }
        let matches = Set(profiles.map(\.standardizedFileURL)).filter { profile in
            guard let owner = Self.owner(profile: profile) else { return false }
            guard let target else { return true }
            return owner.workspace == target.workspace && (target.user == nil || owner.user == target.user)
        }
        guard matches.count == 1, let profile = matches.first else { return nil }
        return ["CODEX_HOME": profile.path, "CODEX_SQLITE_HOME": shared.path, "CODEX_QUOTA_ROUTE_OFF": "1"]
    }

    /// 비추지 않는 항목: 로그인, 계정마다 다른 모델 목록과 앱 캐시, 다른 로그인으로 도는 공유 데몬·IPC 소켓,
    /// 프로세스 임시 폴더, SQLite가 잠깐 만드는 곁파일(SQLite는 링크를 풀어 진짜 파일 옆에 둔다).
    static func isAccountLocal(_ name: String) -> Bool {
        name.hasPrefix("auth") || name == "models_cache.json" || name == "cache"
            || name == "app-server-daemon" || name == "app-server-control" || name == "ipc"
            || name == "tmp" || name == ".tmp"
            || name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal")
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
