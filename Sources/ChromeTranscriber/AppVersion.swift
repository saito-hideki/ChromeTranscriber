import Foundation

/// Info.plist からバージョンとビルドIDを読む。
/// ビルドID (CFBundleVersion) は build_app.sh が git のコミットハッシュで書き込む。
enum AppVersion {
    static var version: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    static var build: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// 例: "v0.1.0 (build 2bc8c2d)"。swift run など .app 以外から起動したときは "開発ビルド"。
    static var display: String {
        guard let version else { return "開発ビルド" }
        if let build, !build.isEmpty {
            return "v\(version) (build \(build))"
        }
        return "v\(version)"
    }
}
