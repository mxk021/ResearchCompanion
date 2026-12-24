import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// An explicit install or verified Community Beta upgrade. DSH owns profile locking, validation and bundle reconciliation.
struct ResearchSetup {
    static let identifier = "com.deepseek.dsh"
    static let supportedVersions = ["0.2.2-rc.5", "0.3.0-rc.2", "0.3.0-rc.3", "0.3.0-rc.5"]
    static let bridgeName = "dsh-research-companion"
    static let download = URL(string: "https://www.deepseek.com/harness/")!
    private static let communityBridges: [String: (archive: String, installed: String)] = [
        "0.2.3": ("fed8184516967505b5a747ca0c76a0580854dca8f467bc8c6c050d7812900f72",
                  "f984135ea2b42a75ba36750602483e2cc281007aa6ab4e425570ecd8f8ac0555"),
        "0.2.4": ("4bd2cb3025fe81bc77ff41b149f5e930e4eebbf700b4c527197a8529ed0d4b9b",
                  "aae20432c77d9ceb704067ec430d87780134629d605a4881edcd887a2849e1fd"),
        "0.2.9": ("d28fc429dd08b0bae5b6231436b42a547ef33d28b20f1da1dc5e856d4cfa275b",
                  "7f955a5e50130c3db75b3b28561580d0e31a41666f1007fc949bd1e437eed887"),
        "0.2.10": ("374640ac4351bf4da224fa43b0fe6ce883325dcf6a056232b2b601384b6b2af0",
                   "7e7de330ce1a401d2b7b683cc0e2a7d5466c1de6bbc7350a77f758e116d84ebe"),
        "0.2.11": ("48078b20cb69641e8b39ddb0f9a8729833bf1acc00eff0952f16656098a3ade4",
                   "c42c2877e7e88627031b463b2bb894dc547fe43deb63e58bac8fe6c96f5a5fd6"),
    ]
    let desktop: URL?
    let home: URL
    let archive: URL?
    var archiveDigest: String? = nil
    var profile: URL { home.appendingPathComponent(".dsh/profiles/desktop") }
    var cli: URL? { desktop?.appendingPathComponent("Contents/Resources/runtime/cli/bin/dsh") }
    var version: String? {
        guard let desktop, let bundle = Bundle(url: desktop), bundle.bundleIdentifier == Self.identifier else { return nil }
        return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
    var isCompatible: Bool {
        version.map(Self.supportedVersions.contains) ?? false
    }

    @MainActor static func current() -> Self {
        let standard = URL(fileURLWithPath: "/Applications/DeepSeek Harness.app")
        let app = Bundle(url: standard)?.bundleIdentifier == identifier
            ? standard : NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
        return Self(desktop: app, home: FileManager.default.homeDirectoryForCurrentUser,
                    archive: packagedArchive(in: .main),
                    archiveDigest: Bundle.main.object(forInfoDictionaryKey: "ResearchCompanionBridgeSHA256") as? String)
    }

    private static func isBridgeArchiveName(_ name: String) -> Bool {
        name.range(of: #"^dsh-research-companion-[0-9]+\.[0-9]+\.[0-9]+\.tgz\z"#, options: .regularExpression) != nil
    }

    static func packagedArchive(in bundle: Bundle) -> URL? {
        guard let digest = bundle.object(forInfoDictionaryKey: "ResearchCompanionBridgeSHA256") as? String,
              digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let name = bundle.object(forInfoDictionaryKey: "ResearchCompanionBridgeArchive") as? String,
              isBridgeArchiveName(name) else { return nil }
        return bundle.url(forResource: name, withExtension: nil)
    }

    enum BridgeState: Equatable { case uninitialized, absent, selected, upgradeable, customPrevious, disabled, invalid }
    func bridgeState() -> BridgeState {
        let file = profile.appendingPathComponent("package.json")
        if !FileManager.default.fileExists(atPath: file.path) { return .uninitialized }
        guard let data = try? Data(contentsOf: file),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dsh = root["dsh"] as? [String: Any], let metadata = dsh["profile"] as? [String: Any],
              let bundles = metadata["bundles"] as? [String] else { return .invalid }
        let dependency = (root["dependencies"] as? [String: String])?[Self.bridgeName]
        if bundles.contains(Self.bridgeName) {
            guard let dependency else { return .invalid }
            let package = profile.appendingPathComponent("node_modules/" + Self.bridgeName)
            guard let manifest = try? Data(contentsOf: package.appendingPathComponent("package.json")),
                  let installed = (try? JSONSerialization.jsonObject(with: manifest)) as? [String: Any],
                  installed["name"] as? String == Self.bridgeName else { return .invalid }
            guard let version = installed["version"] as? String,
                  FileManager.default.isReadableFile(atPath: package.appendingPathComponent("lib/index.js").path)
            else { return .invalid }
            if let expected = Self.communityBridges[version] {
                return isOriginalCommunityBridge(dependency, installed: package, version: version, digests: expected)
                    ? .upgradeable : .customPrevious
            }
            if let archive, archive.lastPathComponent != "\(Self.bridgeName)-\(version).tgz" {
                return .customPrevious
            }
            return .selected
        }
        return dependency == nil ? .absent : .disabled
    }

    /// Match both the released tarball and the installed execution files before changing the profile.
    private func isOriginalCommunityBridge(_ dependency: String, installed: URL, version: String,
                                           digests: (archive: String, installed: String)) -> Bool {
        guard dependency.hasPrefix("file:") else { return false }
        let pathname = String(dependency.dropFirst("file:".count))
        let resolved = (pathname as NSString).isAbsolutePath ? URL(fileURLWithPath: pathname) : profile.appendingPathComponent(pathname)
        let original = home.appendingPathComponent(".dsh/local-plugins/ResearchCompanion/" + digests.archive)
            .appendingPathComponent("\(Self.bridgeName)-\(version).tgz")
        guard resolved.standardizedFileURL == original.standardizedFileURL,
              original.resolvingSymlinksInPath().standardizedFileURL == original.standardizedFileURL,
              let bytes = try? Data(contentsOf: original), SHA256.hash(data: bytes).hexString == digests.archive else { return false }
        // A replaced entry point, manifest, UI or cordis patch may belong to a
        // private integration even when the old tarball is still in place.
        var executable = SHA256()
        for path in ["cordis.patch.yml", "lib/client.js", "lib/index.js", "lib/ResearchContext.js", "lib/ResearchSessionIndex.js", "package.json"] {
            guard let data = try? Data(contentsOf: installed.appendingPathComponent(path)) else { return false }
            executable.update(data: data)
            executable.update(data: Data([0]))
        }
        return executable.finalize().hexString == digests.installed
    }

    enum Failure: LocalizedError {
        case detail(String)
        var errorDescription: String? {
            switch self { case .detail(let message): return message }
        }
    }

    func verifiedDesktop() throws -> URL {
        guard let desktop, isCompatible else { throw Failure.detail("请先核对 DSH 的桌面版本。") }
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--strict", "--deep", "-R",
                            "=anchor apple generic and identifier \"com.deepseek.dsh\" and certificate leaf[subject.OU] = \"NAN929V4UM\"",
                            desktop.path]
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = FileHandle.nullDevice
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else {
            throw Failure.detail("macOS 未能验证 DSH 签名。已停止操作，请先核对官方安装包和系统验证结果。")
        }
        return desktop
    }

    func verifiedArchive() throws -> Data {
        guard let archive, let archiveDigest,
              archive.resolvingSymlinksInPath().standardizedFileURL == archive.standardizedFileURL,
              let bytes = try? Data(contentsOf: archive), !bytes.isEmpty,
              SHA256.hash(data: bytes).hexString == archiveDigest else {
            throw Failure.detail("随包连接组件缺失或校验失败。请重新取得完整的科研助手安装包。")
        }
        return bytes
    }

    func install() throws {
        guard isCompatible, let cli, let archive,
              Self.isBridgeArchiveName(archive.lastPathComponent),
              FileManager.default.isExecutableFile(atPath: cli.path) else {
            throw Failure.detail("未找到匹配的 DSH 桌面版或随应用分发的科研桥。")
        }
        guard [.absent, .upgradeable].contains(bridgeState()) else { throw Failure.detail("桌面配置已变化。请重新检查科研桥的安装状态。") }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.identifier).contains(where: { !$0.isTerminated }) else {
            throw Failure.detail("请先保存工作并从应用菜单正常退出 DSH，再更新科研桥。")
        }
        _ = try verifiedDesktop()
        let bytes = try verifiedArchive()
        guard let digest = archiveDigest else { throw Failure.detail("缺少连接组件校验值。") }
        let directory = home.appendingPathComponent(".dsh/local-plugins/ResearchCompanion/" + digest)
        let destination = directory.appendingPathComponent(archive.lastPathComponent)
        guard directory.resolvingSymlinksInPath().standardizedFileURL == directory.standardizedFileURL else {
            throw Failure.detail("本地插件目录重定向到了其他位置，安装已停止。")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if FileManager.default.fileExists(atPath: destination.path) {
            guard destination.resolvingSymlinksInPath().standardizedFileURL == destination.standardizedFileURL,
                  try Data(contentsOf: destination) == bytes else { throw Failure.detail("已有同名插件包的内容或位置不匹配。") }
        } else {
            try bytes.write(to: destination, options: .withoutOverwriting)
        }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.identifier).contains(where: { !$0.isTerminated }) else {
            throw Failure.detail("请先保存工作并从应用菜单正常退出 DSH，再更新科研桥。")
        }
        guard [.absent, .upgradeable].contains(bridgeState()) else {
            throw Failure.detail("DSH 的连接设置已改变。请重新检查。")
        }
        let operation = Process()
        operation.executableURL = cli
        operation.arguments = ["plugin", "--profile", "desktop", "add", "--offline", "--ignore-scripts", "file:" + destination.path]
        operation.environment = ["HOME": home.path, "DSH_HOME": home.appendingPathComponent(".dsh").path,
                                 "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory()]
        operation.currentDirectoryURL = directory
        operation.standardInput = FileHandle.nullDevice
        operation.standardOutput = FileHandle.nullDevice
        operation.standardError = FileHandle.nullDevice
        try operation.run()
        operation.waitUntilExit()
        guard operation.terminationStatus == 0, bridgeState() == .selected,
              FileManager.default.fileExists(atPath: profile.appendingPathComponent("node_modules/" + Self.bridgeName + "/lib/index.js").path) else {
            throw Failure.detail("安装未确认。请在 DSH 的插件页检查科研桥，再点「重新检查」。")
        }
    }
}

struct ResearchSetupView: View {
    var recheckBridge: (() -> Void)? = nil
    @State private var environment = ResearchSetup.current()
    @State private var bridge: ResearchSetup.BridgeState = .uninitialized
    @State private var isRunning = false
    @State private var installing = false
    @State private var issue: String?
    private var compatible: Bool { environment.isCompatible }
    private var guidance: String {
        guard let version = environment.version else { return "问答需要 DSH 桌面版。先从开发者网站取得兼容版本。" }
        guard compatible else {
            return "当前 DSH 为 \(version)。已验证的桌面版为 \(ResearchSetup.supportedVersions.joined(separator: "、"))。"
        }
        if [.absent, .upgradeable].contains(bridge), environment.archive == nil {
            return "当前副本缺少可校验的连接组件。请使用带科研桥的完整安装包，文献和草稿无需移除。"
        }
        switch bridge {
        case .uninitialized: return "请先打开 DSH，等待桌面初始化，然后从其应用菜单正常退出。"
        case .absent: return isRunning ? "请先保存工作并正常退出 DSH，待其退出后安装本地科研桥。" : "安装科研桥后，重新打开 DSH 即会创建本账号的科研工作区。"
        case .upgradeable: return isRunning ? "请先保存工作并正常退出 DSH，再更新原公开版科研桥。" : "可将旧版科研桥更新到应用随附版本，保留原科研工作区和会话。"
        case .customPrevious: return "现有科研桥由其他方式维护。请按原安装方式更新文档取证接口，保留原插件和本机定制。"
        case .selected: return isRunning ? "科研桥已登记。等待 DSH 就绪；如仍未连接，请在 DSH 插件页检查加载情况。" : "科研桥已登记。请打开 DSH，然后在会话模型菜单选择已授权模型。"
        case .disabled: return "科研桥已安装但未启用。请在 DSH 的桌面插件页启用原有科研桥。"
        case .invalid: return "DSH 连接配置不完整。请在 DSH 的插件页检查科研桥，暂不覆盖现有配置。"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("连接科研助手").font(.headline)
            Text(guidance).fixedSize(horizontal: false, vertical: true)
            if compatible && [.absent, .upgradeable].contains(bridge) {
                Text("科研桥用当前 DSH 账户访问科研工作区。问答时，相关材料会发给所选模型提供方。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                if environment.version == nil {
                    Link("DSH 官方下载", destination: ResearchSetup.download)
                } else if compatible && [.absent, .upgradeable].contains(bridge) && !isRunning && environment.archive != nil {
                    Button(installing ? "正在安装…" : bridge == .upgradeable ? "更新科研桥" : "安装科研桥") { install() }.disabled(installing)
                } else if compatible && !isRunning && ![.absent, .upgradeable].contains(bridge) {
                    Button("打开 DSH") { openDesktop() }.disabled(installing)
                }
                Button("重新检查") {
                    issue = nil
                    refresh()
                    recheckBridge?()
                }.disabled(installing)
            }
            if let guide = Bundle.main.url(forResource: "SETUP", withExtension: "md") {
                Link("查看完整安装说明", destination: guide)
            }
        }
        .font(.callout).padding(14).frame(width: 320, alignment: .leading)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refresh() }
    }

    private func refresh() {
        environment = .current()
        isRunning = NSRunningApplication.runningApplications(withBundleIdentifier: ResearchSetup.identifier).contains { !$0.isTerminated }
        bridge = environment.bridgeState()
    }

    private func openDesktop() {
        let setup = environment
        installing = true
        issue = nil
        Task {
            defer { installing = false; refresh() }
            do {
                let url = try await Task.detached(priority: .userInitiated) { try setup.verifiedDesktop() }.value
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                recheckBridge?()
            } catch { issue = error.localizedDescription }
        }
    }

    private func install() {
        refresh()
        guard compatible, !isRunning, !installing, [.absent, .upgradeable].contains(bridge) else { return }
        let setup = environment
        installing = true
        issue = nil
        Task {
            do { try await Task.detached(priority: .userInitiated) { try setup.install() }.value }
            catch { issue = error.localizedDescription }
            installing = false
            refresh()
        }
    }
}
