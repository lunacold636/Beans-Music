import SwiftUI

func beansRelativeTime(_ date: Date) -> String {
    let interval = Date().timeIntervalSince(date)
    if interval < 60 { return NSLocalizedString("刚刚", comment: "") }
    if interval < 3600 { return String(format: NSLocalizedString("%d 分钟前", comment: ""), Int(interval / 60)) }
    if interval < 86400 { return String(format: NSLocalizedString("%d 小时前", comment: ""), Int(interval / 3600)) }
    if interval < 86400 * 30 { return String(format: NSLocalizedString("%d 天前", comment: ""), Int(interval / 86400)) }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

struct CommentsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    let song: Song

    @State private var comments: [SongComment] = []
    @State private var total = 0
    @State private var pageNum = 0
    @State private var loading = true
    @State private var errorMessage: String?

    private let pageSize = 25

    var body: some View {
        let _ = theme.accent
        ZStack {
            GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            BeansNavigationStack {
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
                            if total <= 0 || comments.count < total {
                                Section {
                                    Button {
                                        pageNum += 1
                                        Task { await load(reset: false) }
                                    } label: {
                                        Text("加载更多")
                                            .font(BeansFont.appFont(14, .semibold))
                                            .foregroundStyle(Color.beansAmber)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                        .beansScrollContentBackgroundHidden()
                    }
                }
                .navigationTitle("评论")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        if reset {
            comments = []
            total = 0
            pageNum = 0
            loading = true
        }
        errorMessage = nil
        do {
            let result = try await QQMusicAPI.shared.comments(songID: song.id, limit: pageSize, pagenum: pageNum)
            if reset {
                comments = result.comments
            } else {
                comments.append(contentsOf: result.comments)
            }
            total = result.total
            loading = false
        } catch {
            errorMessage = error.localizedDescription
            loading = false
        }
    }
}

struct CommentRow: View {
    @EnvironmentObject private var theme: ThemeStore
    let comment: SongComment

    var body: some View {
        let _ = theme.accent
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: comment.avatarURL) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.beansComment)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())
            .background(Color.beansGlassFill, in: Circle())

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
