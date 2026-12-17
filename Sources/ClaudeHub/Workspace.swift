import Foundation

/// 앱의 탭 목록. 변경될 때마다 저장해 두고 다음 실행 때 open 인 탭을 다시 연다
struct TabState: Codable {
    var id: String
    var sessionId: String
    var cwd: String
    /// 다음 실행 때 복원할지. 직접 종료한 세션은 false
    var open: Bool
    /// Remote Control 이 켜져 있던 세션. 다시 열 때 --remote-control 을 붙인다
    var remote: Bool?
    /// 프로필 (없으면 Default)
    var profileId: String?
    /// 지휘 세션 (다시 열 때 지휘 도구를 붙인다)
    var conductor: Bool?
    /// 이 세션을 연 지휘 세션의 탭 id (연주 세션)
    var parentId: String?
    /// 지휘 세션이 붙인 이름
    var name: String?
}

struct WorkspaceData: Codable {
    var tabs: [TabState] = []
    var selectedId: String?
    /// Default 프로필의 최근 폴더 (예전 형식과 호환)
    var recentDirs: [String] = []
    /// Default 외 프로필의 최근 폴더
    var recentDirsByProfile: [String: [String]]?
    /// 사이드바에서 보고 있는 프로필 (nil = 전체)
    var profileFilter: String?
    /// 프로필 탭마다 마지막으로 고른 항목 (프로필 id → 선택)
    var selectionByProfile: [String: String]?
}

enum Workspace {
    static func load() -> WorkspaceData {
        guard let data = try? Data(contentsOf: Paths.workspace),
              let ws = try? JSONDecoder().decode(WorkspaceData.self, from: data)
        else { return WorkspaceData() }
        return ws
    }

    static func save(_ ws: WorkspaceData) {
        try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(ws) { atomicWrite(data, to: Paths.workspace) }
    }
}
