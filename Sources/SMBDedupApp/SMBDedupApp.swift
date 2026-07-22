import SwiftUI
import UniformTypeIdentifiers
import SMBDedupCore
import AppKit

// MARK: - App entry

@main
struct SMBDedupApp: App {
    var body: some Scene {
        WindowGroup {
            AppRootView()
                .frame(minWidth: 760, minHeight: 560)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 840, height: 620)
    }
}

// MARK: - Root navigation controller

struct AppRootView: View {
    @StateObject private var vm = ScanViewModel()

    var body: some View {
        Group {
            switch vm.currentPage {
            case .home:
                HomePage(vm: vm) {
                    vm.currentPage = .scanning
                    vm.startScan()
                }
            case .scanning:
                ScanningPage(vm: vm) {
                    vm.currentPage = .home
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: vm.currentPage)
        .background(Color(nsColor: .windowBackgroundColor))
        .fileImporter(
            isPresented: $vm.showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): urls.forEach { vm.addDirectory($0) }
            case .failure(let err): vm.errorMessage = err.localizedDescription
            }
        }
        .alert("出错了", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }
}

// MARK: - View model

final class ScanViewModel: ObservableObject {

    // ── Inputs ──────────────────────────────────────────────
    @Published var localPaths: [URL] = []
    @Published var minFileSize: Int = 0
    @Published var extFilter: String = ""
    @Published var includeHidden: Bool = false
    @Published var useHashCache: Bool = true
    @Published var keepStrategy: KeepStrategy = .first

    // ── State ───────────────────────────────────────────────
    @Published var phase: Phase = .idle
    @Published var progressText: String = ""
    @Published var progressHashed: Int = 0
    @Published var progressTotal: Int = 0
    @Published var errorMessage: String?
    @Published var actionLog: [String] = []

    // Streaming results – accumulates during scan, shown immediately.
    @Published var liveGroups: [DuplicateGroup] = []

    // UI helpers
    @Published var showFolderPicker: Bool = false
    @Published var showActionConfirm: Bool = false
    @Published var pendingAction: Action = .delete
    @Published var resultSearchText: String = ""

    // Page navigation state.
    @Published var currentPage: AppPage = .home

    enum AppPage { case home, scanning }

    enum Phase: String { case idle, scanning, paused, done }
    private var scanTask: Task<Void, Never>?
    private var connection: SMBConnection?

    var isScanning: Bool { phase == .scanning || phase == .paused }
    var hasResults: Bool { !liveGroups.isEmpty }

    /// Computed stats from liveGroups (works during scan and after).
    var totalWastedBytes: Int64 {
        liveGroups.reduce(0) { $0 + $1.wastedBytes }
    }
    var totalDuplicateFiles: Int {
        liveGroups.reduce(0) { $0 + $1.duplicates.count }
    }

    /// Total selected items across ALL groups.
    var totalSelectedCount: Int {
        groupSelection.reduce(0) { $0 + $1.count }
    }

    // Per-group expansion & selection state.
    @Published var groupExpanded: [Bool] = []
    @Published var groupSelection: [Set<Int>] = []

    // ── Actions ─────────────────────────────────────────────

    func startScan() {
        guard phase == .idle || phase == .done else { return }
        guard !localPaths.isEmpty else {
            errorMessage = "请先添加至少一个扫描目录"
            return
        }

        phase = .scanning
        liveGroups = []
        groupExpanded = []
        groupSelection = []
        actionLog = []
        errorMessage = nil
        progressText = "准备中…"
        progressHashed = 0
        progressTotal = 0

        let paths = localPaths.map { $0.path }
        let minSize = Int64(minFileSize)
        let hidden = includeHidden
        let keep = keepStrategy
        let exts = parseExts(extFilter)

        scanTask = Task {
            do {
                var allEntries: [FileEntry] = []
                for (idx, root) in paths.enumerated() {
                    guard !Task.isCancelled else { throw CancellationError() }
                    await MainActor.run {
                        self.progressText = "扫描目录 \(idx + 1)/\(paths.count)：\(root)"
                    }
                    let entries = try FileScanner.scan(root, minSize: minSize, includeHidden: hidden)
                    if !exts.isEmpty {
                        allEntries += entries.filter { e in
                            exts.contains((e.path as NSString).pathExtension.lowercased())
                        }
                    } else {
                        allEntries += entries
                    }
                }
                guard !Task.isCancelled else { throw CancellationError() }

                var bySize: [Int64: [FileEntry]] = [:]
                for e in allEntries {
                    bySize[e.size, default: []].append(e)
                }
                let candidateCount = bySize.values.filter { $0.count > 1 }.reduce(0) { $0 + $1.count }
                await MainActor.run {
                    self.progressTotal = candidateCount
                    self.progressText = "已收集 \(allEntries.count) 个文件，开始哈希计算（\(candidateCount) 个候选）…"
                }

                let rep = DedupEngine.findDuplicates(
                    allEntries,
                    keep: keep,
                    progress: { hashed, total in
                        DispatchQueue.main.async { [weak self] in
                            self?.progressHashed = hashed
                            if total > 0 { self?.progressTotal = total }
                            self?.progressText = "扫描中… \(hashed) / \(total)"
                        }
                    },
                    onGroupFound: { group in
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            // Defensive: never append a duplicate hash — the results
                            // ForEach is keyed by hash, so a duplicate id would crash.
                            guard !self.liveGroups.contains(where: { $0.hash == group.hash }) else { return }
                            self.liveGroups.append(group)
                            self.groupExpanded.append(true)
                            self.groupSelection.append(Set<Int>())
                        }
                    }
                )

                guard !Task.isCancelled else { throw CancellationError() }

                await MainActor.run {
                    if !rep.groups.isEmpty {
                        self.liveGroups = rep.groups
                        self.groupExpanded = Array(repeating: true, count: rep.groups.count)
                        self.groupSelection = Array(repeating: Set<Int>(), count: rep.groups.count)
                    }
                    self.phase = .done
                    self.progressText = "完成"
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.phase = .idle
                    self.progressText = "已取消"
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.phase = .idle
                    self.progressText = ""
                }
            }
        }
    }

    func togglePause() {
        guard phase == .scanning || phase == .paused else { return }
        if phase == .scanning {
            phase = .paused
            progressText = "已暂停"
        } else {
            phase = .scanning
            progressText = "继续扫描…"
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        if let conn = connection {
            try? SMBConnector.unmount(conn.mountPoint)
            connection = nil
        }
        phase = .idle
        progressText = "正在取消…"
    }

    func addDirectory(_ url: URL) {
        guard !localPaths.contains(where: { $0.path == url.path }) else { return }
        localPaths.append(url)
    }

    func removeDirectory(at offsets: IndexSet) {
        localPaths.remove(atOffsets: offsets)
    }

    // MARK: - Selection helpers

    func toggleGroupSelection(groupIdx: Int, dupIdx: Int) {
        guard groupIdx < groupSelection.count else { return }
        if groupSelection[groupIdx].contains(dupIdx) {
            groupSelection[groupIdx].remove(dupIdx)
        } else {
            groupSelection[groupIdx].insert(dupIdx)
        }
    }

    /// Apply a GlobalSelectStrategy to ALL groups at once.
    func applyGlobalStrategy(_ strategy: GlobalSelectStrategy) {
        for idx in liveGroups.indices {
            applyStrategyToGroup(strategy, groupIndex: idx)
        }
    }

    /// Apply a strategy to a single group.
    private func applyStrategyToGroup(_ strategy: GlobalSelectStrategy, groupIndex idx: Int) {
        guard idx < liveGroups.count else { return }
        let g = liveGroups[idx]
        let allFiles = [g.kept] + g.duplicates  // index 0 = kept, 1..N = duplicates
        var sel = Set<Int>()

        switch strategy {
        case .smart:
            // Smart: detect copy/副本/(1)/_1 etc suffixes → select those as duplicates
            let patterns: [String] = [
                "(?i)\\s*\\(\\d+\\)$",
                "(?i)[_-]\\d+\\.?$",
                "(?i)\\s*(copy|副本|复本|备份|duplicate|拷贝)\\s*\\(\\d+\\)?$",
                "(?i)^.*\\s+(copy|副本|复本|备份|duplicate|拷贝)(\\s*\\(\\d+\\))?$",
                "(?i)-[\\w]+\\.(\\w+)$",
            ]
            for dIdx in 0..<g.duplicates.count {
                let name = URL(fileURLWithPath: g.duplicates[dIdx]).lastPathComponent.lowercased()
                let isCopyLike = patterns.contains { pattern in
                    guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
                    return regex.firstMatch(in: name, range: NSRange(location: 0, length: name.utf16.count)) != nil
                }
                if isCopyLike {
                    sel.insert(dIdx)
                }
            }
            // If smart didn't match anything, fall back to newest
            if sel.isEmpty {
                sel = Set(0..<g.duplicates.count)
            }

        case .longestPath:
            // Keep shortest path, select rest (including longest-named duplicates)
            var longestDupIdx = -1
            var longestLen = 0
            for (dIdx, dupPath) in g.duplicates.enumerated() {
                if dupPath.count > longestLen { longestLen = dupPath.count; longestDupIdx = dIdx }
            }
            for dIdx in 0..<g.duplicates.count where dIdx != longestDupIdx {
                sel.insert(dIdx)
            }
            // If only one duplicate and it's not the longest, select it
            if g.duplicates.count == 1 && longestDupIdx == 0 {} else if g.duplicates.count == 1 { sel = Set(0...0) }

        case .shortestPath:
            // Keep shortest path, select rest
            var shortestDupIdx = 0
            var shortestLen = Int.max
            for (dIdx, dupPath) in g.duplicates.enumerated() {
                if dupPath.count < shortestLen { shortestLen = dupPath.count; shortestDupIdx = dIdx }
            }
            for dIdx in 0..<g.duplicates.count where dIdx != shortestDupIdx {
                sel.insert(dIdx)
            }

        case .oldest:
            // Keep oldest file (could be kept or a duplicate), select rest of duplicates
            var dates: [(Int, Date)] = []  // (indexInAllFiles, date)
            for (i, path) in allFiles.enumerated() {
                if let attr = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date {
                    dates.append((i, attr))
                }
            }
            if let oldest = dates.min(by: { $0.1 < $1.1 }) {
                let oldestFileIdx = oldest.0  // 0=kept, >=1=duplicate
                for dIdx in 0..<g.duplicates.count {
                    let allIdx = dIdx + 1  // because allFiles[0]=kept
                    if allIdx != oldestFileIdx { sel.insert(dIdx) }
                }
            } else {
                sel = Set(0..<g.duplicates.count)
            }

        case .newest:
            // Keep newest file, select rest of duplicates
            var dates: [(Int, Date)] = []
            for (i, path) in allFiles.enumerated() {
                if let attr = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date {
                    dates.append((i, attr))
                }
            }
            if let newest = dates.max(by: { $0.1 < $1.1 }) {
                let newestFileIdx = newest.0
                for dIdx in 0..<g.duplicates.count {
                    let allIdx = dIdx + 1
                    if allIdx != newestFileIdx { sel.insert(dIdx) }
                }
            } else {
                sel = Set(0..<g.duplicates.count)
            }
        }

        groupSelection[idx] = sel
    }

    /// Invert selection across ALL groups (global).
    func invertSelectionAll() {
        for idx in liveGroups.indices {
            guard idx < groupSelection.count else { continue }
            let g = liveGroups[idx]
            let allDupIndices = Set(0..<g.duplicates.count)
            groupSelection[idx] = allDupIndices.symmetricDifference(groupSelection[idx])
        }
    }

    /// Clear selection across ALL groups (global).
    func clearSelectionAll() {
        for idx in groupSelection.indices {
            groupSelection[idx] = []
        }
    }

    /// Delete selected items across ALL groups (global). Returns number deleted.
    @discardableResult
    func deleteSelectedAll() -> Int {
        var deletedCount = 0
        let fm = FileManager.default
        var log: [String] = []
        // Iterate from the end so removing a group doesn't shift unprocessed indices.
        for idx in (0..<liveGroups.count).reversed() {
            guard idx < groupSelection.count else { continue }
            let sel = groupSelection[idx]
            guard !sel.isEmpty else { continue }
            let g = liveGroups[idx]
            for dIdx in sel.sorted().reversed() {
                let path = g.duplicates[dIdx]
                do {
                    try fm.removeItem(atPath: path)
                    deletedCount += 1
                    log.append("已删除：\(path)")
                } catch {
                    log.append("删除失败 \(path)：\(error.localizedDescription)")
                }
            }
            var newDups = g.duplicates
            for dIdx in sel.sorted().reversed() { newDups.remove(at: dIdx) }
            if newDups.isEmpty {
                liveGroups.remove(at: idx)
                groupExpanded.remove(at: idx)
                groupSelection.remove(at: idx)
            } else {
                liveGroups[idx] = g.replacingDuplicates(newDups)
                groupSelection[idx] = []
            }
        }
        actionLog += log
        return deletedCount
    }

    // MARK: - Post-scan actions

    func runAction(_ action: Action, dryRun: Bool) {
        let report = DedupReport.init(
            scannedFiles: 0, groups: liveGroups,
            totalDuplicates: totalDuplicateFiles,
            totalWastedBytes: totalWastedBytes, scannedAt: Date()
        )
        Task {
            let log = DedupEngine.applyActions(report, action: action, dryRun: dryRun)
            await MainActor.run { self.actionLog = log }
        }
    }

    func confirmAction(_ action: Action) {
        pendingAction = action
        showActionConfirm = true
    }

    // ── Helpers ─────────────────────────────────────────────

    private func parseExts(_ raw: String) -> Set<String> {
        Set(raw.split(separator: ",")
                 .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                 .filter { !$0.isEmpty })
    }
}

// MARK: - Selection strategies (global, applied to ALL groups)

enum GlobalSelectStrategy: String, CaseIterable, Identifiable {
    case smart         = "智能选择"
    case longestPath   = "选择路径最长"
    case shortestPath  = "选择路径最短"
    case oldest        = "选择时间最旧"
    case newest        = "选择时间最新"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .smart:         return "sparkles"
        case .longestPath:   return "text.alignright"
        case .shortestPath:  return "text.alignleft"
        case .oldest:        return "clock.arrow.circlepath"
        case .newest:        return "clock.badge.checkmark"
        }
    }
}

// MARK: - ═══ HOME PAGE ═══

struct HomePage: View {
    @ObservedObject var vm: ScanViewModel
    var onStartScan: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            homeTitleBar
            Divider()

            ScrollView {
                VStack(spacing: 14) {
                    directoryCard
                    filtersCard
                }
                .padding(16)
            }
        }
    }

    // MARK: - Home title bar

    private var homeTitleBar: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.blue.opacity(0.12)).frame(width: 36, height: 36)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .semibold)).foregroundColor(.blue)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("FlowFinder Dedupe").font(.headline).fontWeight(.bold)
                Text("BLAKE3 哈希 · 精确去重").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - Directory card (scan button in bottom-right)

    private var directoryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("扫描目录")
                .font(.subheadline.bold()).foregroundColor(.primary)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.25, dash: [6, 4]))
                    .foregroundColor(Color.secondary.opacity(0.35))

                if vm.localPaths.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 26))
                            .foregroundColor(.secondary.opacity(0.3))
                        Text("点击下方按钮添加要扫描的目录\n支持多目录同时扫描")
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary.opacity(0.4))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(vm.localPaths.indices), id: \.self) { i in
                                directoryRow(vm.localPaths[i].path, index: i)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                    }
                }
            }
            .frame(minHeight: 100, maxHeight: 160)

            HStack {
                Button(action: { vm.showFolderPicker = true }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                        Text("添加目录")
                    }
                    .font(.subheadline.bold()).foregroundColor(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Color.blue).cornerRadius(7)
                }.buttonStyle(.plain)

                Spacer()

                if !vm.localPaths.isEmpty {
                    Button(action: { onStartScan() }) {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                            Text("开始扫描")
                        }
                        .font(.subheadline.bold()).foregroundColor(.white)
                        .padding(.horizontal, 18).padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(
                                    LinearGradient(
                                        colors: [Color.blue.opacity(0.85), Color.blue],
                                        startPoint: .leading, endPoint: .trailing
                                    )
                                )
                        )
                        .shadow(color: Color.blue.opacity(0.25), radius: 3, y: 1)
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(cardBg).cornerRadius(14)
        .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
    }

    private func directoryRow(_ path: String, index: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill")
                .font(.system(size: 13)).foregroundColor(.blue)
            Text(path)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button(action: { vm.removeDirectory(at: IndexSet(integer: index)) }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15)).foregroundColor(.secondary.opacity(0.5))
            }.buttonStyle(.plain).help("移除此目录")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Filters card (below directory, full width)

    private var filtersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("过滤与选项")
                .font(.subheadline.bold()).foregroundColor(.primary)

            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("最小文件大小（字节）")
                        .font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 8) {
                        Stepper(value: $vm.minFileSize, in: 0...Int.max, step: 1024) {
                            TextField("0", value: $vm.minFileSize, formatter: NumberFormatter())
                                .textFieldStyle(.roundedBorder).frame(width: 80)
                                .disabled(vm.isScanning)
                        }.disabled(vm.isScanning).controlSize(.small)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("扩展名过滤")
                        .font(.caption).foregroundColor(.secondary)
                    TextField("例如 jpg,png,mp4（留空=全部）", text: $vm.extFilter)
                        .textFieldStyle(.roundedBorder).disabled(vm.isScanning)
                }

                Spacer()
            }

            Divider()

            HStack(spacing: 28) {
                Toggle("包含隐藏文件", isOn: $vm.includeHidden)
                    .toggleStyle(.switch).controlSize(.regular).disabled(vm.isScanning)
                Toggle("使用哈希缓存", isOn: $vm.useHashCache)
                    .toggleStyle(.switch).controlSize(.regular).disabled(vm.isScanning)
                Spacer()
                HStack(spacing: 6) {
                    Text("保留策略")
                        .font(.caption).foregroundColor(.secondary)
                    Picker("", selection: $vm.keepStrategy) {
                        ForEach(KeepStrategy.allCases, id: \.self) { k in
                            switch k {
                            case .first:     Text("首份").tag(k)
                            case .shortest:  Text("路径短").tag(k)
                            case .newest:    Text("最新").tag(k)
                            }
                        }
                    }.pickerStyle(.menu).fixedSize().disabled(vm.isScanning)
                }
            }
        }
        .padding(16)
        .background(cardBg).cornerRadius(14)
        .shadow(color: Color.black.opacity(0.04), radius: 6, y: 2)
    }

    private var cardBg: Color { Color(nsColor: .controlBackgroundColor) }
}

// MARK: - ═══ SCANNING / RESULTS PAGE ═══

struct ScanningPage: View {
    @ObservedObject var vm: ScanViewModel
    var onBackToHome: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            scanningTopBar
            Divider()
            progressStatsBar
            Divider()
            resultsList

            if !vm.actionLog.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(vm.actionLog, id: \.self) { line in
                            Text(line).font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
                        }
                    }.padding(10)
                }.frame(maxHeight: 100)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .alert(
            vm.pendingAction == .delete ? "确认永久删除重复文件？" : "确认用硬链接替换重复文件？",
            isPresented: $vm.showActionConfirm
        ) {
            Button("取消", role: .cancel) {}
            Button(vm.pendingAction == .delete ? "删除" : "硬链接", role: .destructive) {
                vm.runAction(vm.pendingAction, dryRun: false)
            }
        } message: {
            Text(vm.pendingAction == .delete
                 ? "此操作不可撤销，仅保留每组中按策略选定的那一份。"
                 : "重复文件将被替换为指向保留文件的硬链接（需服务器支持）。")
        }
    }

    // MARK: - Scanning top bar

    private var scanningTopBar: some View {
        HStack(spacing: 10) {
            Button(action: {
                if vm.phase == .done || vm.phase == .idle {
                    onBackToHome()
                } else {
                    vm.cancelScan()
                }
            }) {
                HStack(spacing: 4) {
                    Image(systemName: vm.phase == .done || vm.phase == .idle
                          ? "chevron.left" : "xmark.circle.fill")
                    Text(vm.phase == .done || vm.phase == .idle ? "返回首页" : "取消")
                }
                .font(.subheadline).foregroundColor(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2), lineWidth: 0.75))
            }.buttonStyle(.plain)

            Spacer()

            HStack(spacing: 6) {
                ZStack {
                    Circle().fill(Color.blue.opacity(0.12)).frame(width: 28, height: 28)
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(.blue)
                }
                Text("FlowFinder Dedupe")
                    .font(.subheadline.weight(.semibold)).foregroundColor(.primary)
            }

            Spacer()

            if vm.isScanning {
                Button(action: { vm.togglePause() }) {
                    Label(vm.phase == .scanning ? "暂停" : "继续",
                          systemImage: vm.phase == .scanning ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .help(vm.phase == .scanning ? "暂停扫描（可随时继续）" : "继续扫描")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Progress & stats bar (with GLOBAL select button)

    private var progressStatsBar: some View {
        VStack(spacing: 8) {
            if vm.isScanning || vm.phase == .done {
                HStack(spacing: 10) {
                    Text(vm.progressText)
                        .font(.subheadline).foregroundColor(.secondary)
                    Spacer()
                    if vm.phase == .done {
                        Label("\(vm.liveGroups.count) 组完成", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundColor(.green)
                    } else {
                        Text("已发现 \(vm.liveGroups.count) 组")
                            .font(.caption).foregroundColor(.orange)
                    }
                }
                ProgressView(value: vm.progressTotal > 0
                             ? Double(vm.progressHashed) / Double(vm.progressTotal) : 0)
                    .tint(.blue)
            }

            // Stats row: pills | search | GLOBAL select menu | delete selected
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    statPill("\(vm.liveGroups.count) 组", icon: "square.stack.3d.up.filled", color: .blue)
                    statPill("# \(vm.totalDuplicateFiles)", icon: "doc.on.doc", color: .indigo)
                    statPill(formatBytes(vm.totalWastedBytes), icon: "arrow.down.circle.fill", color: .orange)
                }

                Spacer()

                // Search filter
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundColor(.secondary)
                    TextField("过滤…", text: $vm.resultSearchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 140, maxWidth: 180)
                }
                .help("按文件名或路径关键字过滤重复组")

                // ═══ GLOBAL select menu (controls ALL groups) ═══
                Menu(content: {
                    ForEach(GlobalSelectStrategy.allCases) { s in
                        Button(action: { vm.applyGlobalStrategy(s) }) {
                            Label(s.rawValue, systemImage: s.icon)
                        }
                    }
                }, label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checklist.checked")
                        Text("一键选择")
                    }
                    .font(.caption.bold()).foregroundColor(.blue)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.blue.opacity(0.45), lineWidth: 1))
                })
                .help("按策略一键选中所有重复组中的文件：智能识别副本 / 路径最长 / 路径最短 / 时间最旧 / 时间最新")

                // ═══ GLOBAL selection actions (apply to ALL groups) ═══
                if vm.totalSelectedCount > 0 {
                    Button(action: { vm.invertSelectionAll() }) {
                        Label("选择反向", systemImage: "arrow.left.arrow.right")
                            .font(.caption).foregroundColor(.blue)
                    }.buttonStyle(.plain)
                    .help("反转当前所有勾选状态：已选变未选，未选变已选")

                    Button(action: { vm.clearSelectionAll() }) {
                        Label("清除已选", systemImage: "xmark.circle")
                            .font(.caption).foregroundColor(.orange)
                    }.buttonStyle(.plain)
                    .help("清空所有已勾选的文件")

                    Button(action: { vm.deleteSelectedAll() }) {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                            Text("删除已选项 (\(vm.totalSelectedCount))")
                        }
                        .font(.caption.bold()).foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.red).cornerRadius(6)
                    }.buttonStyle(.plain)
                    .help("永久删除所有已勾选的重复文件（此操作不可撤销）")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func statPill(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10)).foregroundColor(color)
            Text(text).font(.caption).foregroundColor(.primary)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.08)).cornerRadius(6)
    }

    // MARK: - Results list (group cards WITHOUT per-group select menu)

    private var resultsList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if vm.hasResults {
                    ForEach(Array(vm.liveGroups.enumerated()), id: \.element.hash) { idx, group in
                        DuplicateGroupCard(
                            group: group,
                            isExpanded: Binding(
                                get: { idx < vm.groupExpanded.count ? vm.groupExpanded[idx] : false },
                                set: { if idx < vm.groupExpanded.count { vm.groupExpanded[idx] = $0 } }
                            ),
                            selection: Binding(
                                get: { idx < vm.groupSelection.count ? vm.groupSelection[idx] : [] },
                                set: { if idx < vm.groupSelection.count { vm.groupSelection[idx] = $0 } }
                            )
                        )
                    }
                } else if vm.isScanning {
                    Spacer().frame(height: 120)
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large).tint(.blue)
                        Text("正在计算 BLAKE3 哈希…\n发现重复后将实时显示在此处")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary.opacity(0.65))
                    }
                    Spacer().frame(height: 120)
                } else {
                    Spacer().frame(height: 100)
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 32)).foregroundColor(.green.opacity(0.5))
                        Text("未发现重复文件")
                            .font(.title3.bold()).foregroundColor(.secondary)
                        Text("所有文件内容均不重复")
                            .font(.callout).foregroundColor(.secondary.opacity(0.5))
                    }
                    Spacer().frame(height: 100)
                }
            }
            .padding(16)
        }
    }
}

// MARK: - Duplicate group card (per-group selection only; global actions live in the top stats bar)

struct DuplicateGroupCard: View {
    let group: DuplicateGroup
    @Binding var isExpanded: Bool
    @Binding var selection: Set<Int>

    var body: some View {
        VStack(spacing: 0) {
            // ── Header ──
            HStack(spacing: 8) {
                // Group-level "select all" toggle (does NOT toggle expand).
                let allCount = group.duplicates.count
                CheckboxView(
                    isChecked: Binding(
                        get: { allCount > 0 && selection.count == allCount },
                        set: { on in
                            if on { selection = Set(0..<allCount) }
                            else { selection = [] }
                        }
                    ),
                    indeterminate: allCount > 0 && selection.count > 0 && selection.count < allCount
                )
                .help("勾选以选中本组全部 \(allCount) 个重复文件；再次点击取消全选")

                Button(action: { isExpanded.toggle() }) {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                            .frame(width: 14)

                        Image(systemName: "doc.text").font(.system(size: 15)).foregroundColor(.orange)

                        Text("\(group.count) 个重复文件")
                            .font(.subheadline.bold())

                        Text("每个 \(formatBytes(group.size))")
                            .font(.caption).foregroundColor(.secondary)

                        Spacer(minLength: 4)

                        Text(String(group.hash.prefix(16)))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.5)).lineLimit(1)

                        Text(formatBytes(group.wastedBytes) + " 浪费")
                            .font(.caption.bold()).foregroundColor(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.orange).cornerRadius(5)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // ── Expanded content ──
            if isExpanded {
                Divider()

                VStack(spacing: 0) {
                    fileRow(path: group.kept, isKept: true, dupIndex: -1, size: group.size)

                    ForEach(Array(group.duplicates.indices), id: \.self) { idx in
                        Divider().padding(.leading, 40)
                        fileRow(path: group.duplicates[idx], isKept: false, dupIndex: idx, size: group.size)
                    }
                }

                Divider()

                // ── Footer: summary only (actions are global, in the top stats bar) ──
                HStack(spacing: 10) {
                    Text("保留 1 个，删除 \(selection.count) 个")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
            }
        }
        .background(cardInnerBg)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5))
    }

    private func fileRow(path: String, isKept: Bool, dupIndex: Int, size: Int64) -> some View {
        let url = URL(fileURLWithPath: path)
        let fileName = url.lastPathComponent
        let dirPath = url.deletingLastPathComponent().path
        let modDate = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)

        return HStack(spacing: 10) {
            ZStack {
                Circle().fill(statusColor(isKept: isKept, dupIndex: dupIndex).opacity(0.12))
                    .frame(width: 22, height: 22)
                Image(systemName: statusIcon(isKept: isKept, dupIndex: dupIndex))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(statusColor(isKept: isKept, dupIndex: dupIndex))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(fileName)
                    .font(.callout.bold()).lineLimit(1)
                HStack(spacing: 3) {
                    Image(systemName: "folder").font(.system(size: 8)).foregroundColor(.secondary.opacity(0.5))
                    Text(dirPath)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary.opacity(0.5))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if let d = modDate {
                Text(d, style: .date).font(.caption).foregroundColor(.secondary)
            }

            Text(formatBytes(size))
                .font(.caption.bold()).foregroundColor(.secondary)
                .frame(width: 60, alignment: .trailing)

            if !isKept {
                CheckboxView(isChecked: Binding(
                    get: { selection.contains(dupIndex) },
                    set: { checked in
                        if checked { selection.insert(dupIndex) }
                        else { selection.remove(dupIndex) }
                    }
                ))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .backgroundColor(rowBg(isKept: isKept, dupIndex: dupIndex))
        .contentShape(Rectangle())
    }

    private func statusIcon(isKept: Bool, dupIndex: Int) -> String {
        if isKept { return "checkmark" }
        if selection.contains(dupIndex) { return "minus" }
        return "exclamationmark"
    }

    private func statusColor(isKept: Bool, dupIndex: Int) -> Color {
        if isKept { return .green }
        if selection.contains(dupIndex) { return .red }
        return .orange
    }

    private func rowBg(isKept: Bool, dupIndex: Int) -> Color {
        if isKept { return Color.green.opacity(0.04) }
        if selection.contains(dupIndex) { return Color.red.opacity(0.04) }
        return Color.clear
    }

    private var cardInnerBg: Color { Color(nsColor: .controlBackgroundColor) }
}

// MARK: - Checkbox

struct CheckboxView: View {
    @Binding var isChecked: Bool
    /// When true, shows a dash (indeterminate / partial selection) instead of a check.
    var indeterminate: Bool = false
    var body: some View {
        Button(action: { isChecked.toggle() }) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(fillColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(strokeColor, lineWidth: 1.5)
                    )
                    .frame(width: 18, height: 18)
                if indeterminate {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.blue)
                        .frame(width: 10, height: 2)
                } else if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                }
            }
        }
        .buttonStyle(.plain)
        .help("勾选此重复文件，将其标记为待删除")
    }

    private var fillColor: Color {
        indeterminate ? Color.blue.opacity(0.45) : (isChecked ? Color.blue : Color.clear)
    }
    private var strokeColor: Color {
        (isChecked || indeterminate) ? Color.blue : Color.secondary.opacity(0.55)
    }
}

// MARK: - Formatter

private func formatBytes(_ n: Int64) -> String {
    let fmt = ByteCountFormatter()
    fmt.allowedUnits = [.useAll]
    fmt.countStyle = .file
    return fmt.string(fromByteCount: n)
}

// MARK: - Extension

extension View {
    func backgroundColor(_ color: Color) -> some View {
        self.background(color)
    }
}
