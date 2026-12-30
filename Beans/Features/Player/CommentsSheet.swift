import SwiftUI
import UIKit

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

private func formatCompactCount(_ count: Int) -> String {
    if count >= 100_000 {
        return "\(count / 10_000)万"
    }
    if count >= 10_000 {
        let value = Double(count) / 10_000.0
        return String(format: "%.1f万", value)
    }
    return "\(count)"
}

struct CommentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let song: Song

    @State private var sort: QQMusicAPI.QQCommentSort = .hot
    @State private var comments: [SongComment] = []
    @State private var total = 0
    @State private var pageNum = 0
    @State private var nextCursor: String?
    @State private var loading = true
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var loadMoreError: String?
    @State private var loadGeneration = 0

    private let pageSize = 25

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                VStack(spacing: 0) {
                    headerBar
                    Divider()
                        .overlay(Color.beansComment.opacity(0.18))
                    contentBody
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
        .task(id: "\(song.identityKey)-\(sort.rawValue)") {
            await load(reset: true)
        }
    }

    private var headerBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                CoverImage(url: song.coverURL, size: 42, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.name)
                        .font(BeansFont.appFont(14, .semibold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(1)
                    Text(song.artists)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if total > 0 {
                    Text("\(formatCompactCount(total)) 条\(sort == .hot ? "热评" : "评论")")
                        .font(BeansFont.appFont(11, .medium))
                        .foregroundStyle(Color.beansComment)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.beansGlassFill, in: Capsule())
                }
            }

            HStack(spacing: 8) {
                ForEach(QQMusicAPI.QQCommentSort.allCases) { option in
                    let selected = (sort == option)
                    Button {
                        guard sort != option else { return }
                        BeansHaptics.select()
                        sort = option
                    } label: {
                        Text(option.title)
                            .font(BeansFont.appFont(13, selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.white : Color.beansComment)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background {
                                if selected {
                                    Capsule().fill(LinearGradient.beansAccent)
                                } else {
                                    Capsule().fill(Color.beansGlassFill)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var contentBody: some View {
        if loading {
            LoadingStateView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ErrorStateView(message: errorMessage) {
                Task { await load(reset: true) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if comments.isEmpty {
            VStack(spacing: 12) {
                EmptyStateView(icon: "bubble.left", text: sort == .hot ? "暂无热门评论" : "暂无评论")
                if sort == .hot {
                    Button {
                        BeansHaptics.select()
                        sort = .newest
                    } label: {
                        Text("查看最新评论")
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.beansGlassFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(comments) { comment in
                        CommentRow(comment: comment, showHotBadge: sort == .hot && comment.isHot)
                    }
                    footerView
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .refreshable {
                await load(reset: true, preserveList: true)
            }
        }
    }

    @ViewBuilder
    private var footerView: some View {
        if hasMore {
            Group {
                if isLoadingMore {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在加载更多...")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                } else if loadMoreError != nil {
                    Button {
                        Task { await load(reset: false) }
                    } label: {
                        Text("加载失败，点此重试")
                            .font(BeansFont.appFont(13, .semibold))
                            .foregroundStyle(Color.beansAmber)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                } else {
                    Color.clear
                        .frame(height: 24)
                        .onAppear {
                            Task { await load(reset: false) }
                        }
                }
            }
        } else if !comments.isEmpty {
            Text("— 没有更多评论了 —")
                .font(BeansFont.appFont(11))
                .foregroundStyle(Color.beansComment.opacity(0.7))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
    }

    @MainActor
    private func load(reset: Bool, preserveList: Bool = false) async {
        let generation: Int
        let activeSort = sort
        let clearsVisibleList = reset && !preserveList
        if reset {
            loadGeneration += 1
            generation = loadGeneration
            if clearsVisibleList {
                comments = []
                total = 0
                pageNum = 0
                nextCursor = nil
                hasMore = true
                loading = true
            }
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
        let targetCursor = reset ? nil : nextCursor
        defer {
            if generation == loadGeneration {
                if clearsVisibleList {
                    loading = false
                } else if !reset {
                    isLoadingMore = false
                }
            }
        }
        do {
            var targetSongID = song.id
            if targetSongID <= 0 {
                targetSongID = await QQMusicAPI.shared.resolveNumericSongID(for: song, qqAuth: QQMusicAuth.shared)
            }
            guard !Task.isCancelled, generation == loadGeneration, song.identityKey == expectedIdentity, sort == activeSort else { return }
            guard targetSongID > 0 else {
                comments = []
                total = 0
                hasMore = false
                return
            }
            let result = try await QQMusicAPI.shared.comments(
                songID: targetSongID,
                limit: pageSize,
                pagenum: targetPage,
                sort: activeSort,
                cursor: targetCursor
            )
            guard !Task.isCancelled, generation == loadGeneration, song.identityKey == expectedIdentity, sort == activeSort else { return }
            let appendedCount: Int
            if reset {
                comments = result.comments
                appendedCount = result.comments.count
            } else {
                var existingIDs = Set(comments.map(\.id))
                let uniqueNew = result.comments.filter { existingIDs.insert($0.id).inserted }
                comments.append(contentsOf: uniqueNew)
                appendedCount = uniqueNew.count
            }
            pageNum = targetPage
            total = result.total
            nextCursor = result.nextCursor
            if appendedCount == 0 {
                hasMore = false
            } else {
                hasMore = result.hasMore
            }
        } catch {
            guard !Task.isCancelled, generation == loadGeneration, song.identityKey == expectedIdentity, sort == activeSort else { return }
            if reset {
                if preserveList {
                    ToastCenter.shared.show("刷新失败：\(error.localizedDescription)")
                } else {
                    errorMessage = error.localizedDescription
                }
            } else {
                loadMoreError = error.localizedDescription
            }
        }
    }
}

struct CommentRow: View {
    let comment: SongComment
    let showHotBadge: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Group {
                if let url = comment.avatarURL {
                    CoverImage(url: url, size: 34, cornerRadius: 17)
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 34, height: 34)
                        .background(Color.beansGlassFill, in: Circle())
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(comment.nickname)
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansLabel.opacity(0.88))
                        .lineLimit(1)
                    if showHotBadge {
                        Text("热")
                            .font(BeansFont.appFont(9, .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(LinearGradient.beansAccent, in: Capsule())
                    }
                    Spacer(minLength: 8)
                    if comment.likedCount > 0 {
                        HStack(spacing: 3) {
                            Text(formatCompactCount(comment.likedCount))
                                .font(BeansFont.appFont(11, .medium))
                            Image(systemName: "hand.thumbsup")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(Color.beansComment)
                    }
                }

                Text(comment.content)
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(Color.beansLabel)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                Text(beansRelativeTime(comment.time))
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment.opacity(0.75))
            }
        }
        .padding(12)
        .background(Color.beansGlassFill.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.beansComment.opacity(0.18), lineWidth: 0.6)
        )
        .contextMenu {
            Button {
                UIPasteboard.general.string = comment.content
                BeansHaptics.tap()
                ToastCenter.shared.show("已复制评论")
            } label: {
                Label("复制评论", systemImage: "doc.on.doc")
            }
        }
    }
}
