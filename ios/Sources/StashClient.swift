import Foundation

struct StashScene: Decodable, Identifiable {
    struct File: Decodable {
        let basename: String
        let width: Int
        let height: Int
        let video_codec: String
        let audio_codec: String
        /// Seconds.
        let duration: Double
    }

    let id: String
    let title: String?
    let files: [File]

    var name: String {
        if let title, !title.isEmpty { return title }
        return files.first?.basename ?? "장면 \(id)"
    }

    var lengthMs: Int32 { Int32((files.first?.duration ?? 0) * 1000) }

    var detail: String {
        guard let file = files.first else { return "파일 없음" }
        return "\(file.width)×\(file.height) · \(file.video_codec) · \(file.audio_codec)"
    }
}

struct StashError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct StashClient {
    let root: URL
    let apiKey: String

    private struct Response: Decodable {
        struct Payload: Decodable {
            struct Scenes: Decodable {
                let count: Int
                let scenes: [StashScene]
            }
            let findScenes: Scenes
        }
        struct Problem: Decodable { let message: String }
        let data: Payload?
        let errors: [Problem]?
    }

    private static let query = """
    query Scenes($filter: FindFilterType) {
      findScenes(filter: $filter) {
        count
        scenes { id title files { basename width height video_codec audio_codec duration } }
      }
    }
    """

    func scenes(search: String) async throws -> [StashScene] {
        var filter: [String: Any] = [
            "per_page": AppConfig.stashPageSize, "sort": "created_at", "direction": "DESC",
        ]
        if !search.isEmpty { filter["q"] = search }
        var request = URLRequest(url: root.appendingPathComponent("graphql"), timeoutInterval: AppConfig.stashTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "ApiKey") }
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["query": Self.query, "variables": ["filter": filter]])

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw StashError(message: "Stash 로그인 실패 (401). API 키를 확인하세요.") }
        guard status == 200 else { throw StashError(message: "Stash 응답 오류 (HTTP \(status))") }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        if let problem = decoded.errors?.first { throw StashError(message: "Stash: \(problem.message)") }
        guard let payload = decoded.data else { throw StashError(message: "Stash 응답이 비어 있습니다.") }
        AppLog.shared.add("Stash 장면 \(payload.findScenes.count)개 중 \(payload.findScenes.scenes.count)개 받음")
        return payload.findScenes.scenes
    }

    /// VLC cannot send the ApiKey header, so the key goes in the query as Stash's own stream URLs do.
    func streamURL(sceneID: String) -> URL? { sceneURL(sceneID, "stream") }

    /// The cover picture Stash made for the scene.
    func screenshotURL(sceneID: String) -> URL? { sceneURL(sceneID, "screenshot") }

    private func sceneURL(_ sceneID: String, _ kind: String) -> URL? {
        let url = root.appendingPathComponent("scene/\(sceneID)/\(kind)")
        guard !apiKey.isEmpty else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "apikey", value: apiKey)]
        return components?.url
    }
}
