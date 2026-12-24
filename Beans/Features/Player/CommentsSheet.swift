import SwiftUI

private let beansRelativeDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}()

func beansRelativeTime(_ date: Date) -> String {
    let interval = Date().timeIntervalSince(date)
    if interval < 60 { return NSLocalizedString("刚刚", comment: "") }
    if interval < 3600 { return String(format: NSLocalizedString("%d 分钟前", comment: ""), Int(interval / 60)) }
    if interval < 86400 { return String(format: NSLocalizedString("%d 小时前", comment: ""), Int(interval / 3600)) }
    if interval < 86400 * 30 { return String(format: NSLocalizedString("%d 天前", comment: ""), Int(interval / 86400)) }
    return beansRelativeDateFormatter.string(from: date)
}

struct CommentsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    let song: Song

    @State private var comments: [SongComment] = []
    @State private var total = 0
    @State private var pageNum = 0
    @State private var loading = true
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var loadMoreError: String?
    @State private var loadGeneration = 0

    private let pageSize = 25

    var body: some View {
        let _ = theme.accent
        NavigationStack {
            ZStack {
                GlassBackdrop()
                Group {
                    if loading {
                        LoadingStateView()
                    } else if let errorMessage {
                        ErrorStateView(message: errorMessage) {
                            Task { await load(reset: true) }
                        }
                    } else if comments.isEmpty {
                        EmptyStateView(icon: "bubble.left", text: "暂无评论")
                    } else {
                        List {
                            Section {
                                Text("《\(song.name)》 · 共 \(total > 0 ? total : comments.count) 条评论")
                                    .font(BeansFont.appFont(12))
                                    .foregroundStyle(Color.beansComment)
                            }
                            .listRowBackground(Color.clear)
                            Section("评论") {
                                ForEach(comments) { comment in
                                    CommentRow(comment: comment)
                                        .listRowBackground(Color.clear)
                                }
                            }
                            if hasMore {
                                Section {
                                    if isLoadingMore {
                                        HStack {
                                            Spacer()
                                            ProgressView()
                                            Spacer()
                                        }
                                    } else {
                                        Button {
                                            Task { await load(reset: false) }
                                        } label: {
                                            Text(loadMoreError == nil ? "加载更多" : "加载失败，点此重试")
                                                .font(BeansFont.appFont(14, .semibold))
                                                .foregroundStyle(Color.beansAmber)
                                                .frame(maxWidth: .infinity)
                                        }
                                    }
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .navigationTitle("评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .beansToastOverlay()
        }
        .task(id: song.identityKey) { await load(reset: true) }
    }

    @MainActor
    private func load(reset: Bool) async {
        let generation: Int
        if reset {
            loadGeneration += 1
            generation = loadGeneration
            comments = []
            total = 0
            pageNum = 0
            hasMore = true
            loading = true
            isLoadingMore = false
            errorMessage = nil
            loadMoreError = nil
        } else {
            guard !isLoadingMore, hasMore else { return }
            generation = loadGeneration
            isLoadingMore = true
            loadMoreError = nil
        }
        let expectedIdentity = song.identityKey
        let targetPage = reset ? 0 : (pageNum + 1)
        defer {
            if generation == loadGeneration {
                if reset {
                    loading = false
                } else {
                    isLoadingMore = false
                }
            }
        }
        do {
            var targetSongID = song.id
            if targetSongID <= 0 {
                targetSongID = await QQMusicAPI.shared.resolveNumericSongID(for: song, qqAuth: QQMusicAuth.shared)
            }
            guard !Task.isCancelled, generation == loadGeneration, song.identityKey == expectedIdentity else { return }
            guard targetSongID > 0 else {
                comments = []
                total = 0
                hasMore = false
                return
            }
            let result = try await QQMusicAPI.shared.comments(songID: targetSongID, limit: pageSize, pagenum: targetPage)
            guard !Task.isCancelled, generation == loadGeneration, song.identityKey == expectedIdentity else { return }
            if reset {
                comments = result.comments
            } else {
                var existingIDs = Set(comments.map(\.id))
                let uniqueNew = result.comments.filter { existingIDs.insert($0.id).inserted }
                comments.append(contentsOf: uniqueNew)
            }
            pageNum = targetPage
            total = result.total
            if result.comments.isEmpty {
                hasMore = false
            } else if result.total > 0 {
                hasMore = comments.count < result.total
            } else {
                hasMore = result.comments.count >= pageSize
            }
        } catch {
            guard !Task.isCancelled, generation == loadGeneration, song.identityKey == expectedIdentity else { return }
            if reset {
                errorMessage = error.localizedDescription
            } else {
                loadMoreError = error.localizedDescription
            }
        }
    }
}

struct CommentRow: View {
    @EnvironmentObject private var theme: ThemeStore
    let comment: SongComment

    var body: some View {
        let _ = theme.accent
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let url = comment.avatarURL {
                    CoverImage(url: url, size: 36, cornerRadius: 18)
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 36, height: 36)
                        .background(Color.beansGlassFill, in: Circle())
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(comment.nickname)
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                    if comment.isHot {
                        Text("热评")
                            .font(BeansFont.appFont(9, .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(LinearGradient.beansAccent, in: Capsule())
                    }
                    Spacer()
                    Text(beansRelativeTime(comment.time))
                        .font(BeansFont.appFont(11))
                        .foregroundStyle(Color.beansComment.opacity(0.8))
                }
                Text(comment.content)
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(Color.beansLabel)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Label("\(comment.likedCount)", systemImage: "heart")
                        .font(BeansFont.appFont(11, .medium))
                        .foregroundStyle(Color.beansComment)
                        .labelStyle(.trailingIcon)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }
}

extension LabelStyle where Self == TrailingIconLabelStyle {
    static var trailingIcon: TrailingIconLabelStyle { TrailingIconLabelStyle() }
}

struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}
