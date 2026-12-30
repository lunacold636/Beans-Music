import SwiftUI

struct ArtistPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let artists: [String]
    var managesPresentationDetents: Bool = true
    let onSelect: (String) -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(artists, id: \.self) { name in
                            Button {
                                BeansHaptics.tap()
                                onSelect(name)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "person.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(Color.beansAmber)
                                    Text(name)
                                        .font(BeansFont.appFont(16, .medium))
                                        .foregroundStyle(Color.beansLabel)
                                        .lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.beansComment.opacity(0.6))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .background {
                                    BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(GlassPressButtonStyle(scale: 0.98))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("选择歌手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .modifier(OptionalDetentModifier(
            enabled: managesPresentationDetents,
            detents: [.height(min(CGFloat(120 + artists.count * 64), 380))]
        ))
    }
}

private struct OptionalDetentModifier: ViewModifier {
    let enabled: Bool
    let detents: Set<PresentationDetent>

    func body(content: Content) -> some View {
        if enabled {
            content
                .presentationDetents(detents)
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

// MARK: - 播放器设置（仅保留对当前播放页生效的真实设置项）

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    private let onDismiss: (() -> Void)?

    @AppStorage(AppSettings.Key.autoSkipOnFailure) private var autoSkipOnFailure = true
    @AppStorage(AppSettings.Key.mixesWithOthers) private var mixesWithOthers = false
    @AppStorage(AppSettings.Key.lyricTranslation) private var lyricTranslation = true
    @AppStorage(AppSettings.Key.lyricOffset) private var lyricOffset = 0.0

    private let rateOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private func closeSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private var lyricOffsetText: String {
        if abs(lyricOffset) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", lyricOffset)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 16) {
                        playbackCard
                        lyricsCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("播放器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        BeansHaptics.tap()
                        closeSheet()
                    }
                }
            }
            .beansToastOverlay()
        }
    }

    private func formattedRate(_ value: Double) -> String {
        String(format: "%.3gx", value)
    }

    private var playbackCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("播放控制")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("播放倍速")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(formattedRate(player.rate))
                        .font(BeansFont.appFont(13, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(rateOptions, id: \.self) { option in
                            let selected = abs(player.rate - option) < 0.01
                            Button {
                                player.setRate(option)
                                BeansHaptics.select()
                            } label: {
                                Text(formattedRate(option))
                                    .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background {
                                        Capsule()
                                            .fill(selected ? Color.beansAmber.opacity(0.14) : Color.beansLabel.opacity(0.055))
                                    }
                                    .overlay {
                                        Capsule()
                                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansLabel.opacity(0.08), lineWidth: 0.8)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().overlay(Color.beansComment.opacity(0.15))

            Toggle("播放失败自动切下一首", isOn: $autoSkipOnFailure)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Toggle("与其他音频同时播放", isOn: $mixesWithOthers)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)
                .onChange(of: mixesWithOthers) { _, value in
                    PlayerManager.applyAudioMixPreference(value)
                }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }

    private var lyricsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("歌词")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansComment)

            Toggle("显示歌词翻译", isOn: $lyricTranslation)
                .font(BeansFont.appFont(15))
                .tint(Color.beansAmber)

            Divider().overlay(Color.beansComment.opacity(0.15))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词时间偏移")
                        .font(BeansFont.appFont(15))
                        .foregroundStyle(Color.beansLabel)
                    Spacer()
                    Text(lyricOffsetText)
                        .font(BeansFont.appFont(13, .semibold, .monospaced))
                        .foregroundStyle(Color.beansAmber)
                    if abs(lyricOffset) >= 0.05 {
                        Button("重置") {
                            lyricOffset = 0
                            BeansHaptics.select()
                        }
                        .font(BeansFont.appFont(12, .medium))
                        .foregroundStyle(Color.beansAmber)
                        .buttonStyle(.plain)
                    }
                }
                Slider(value: $lyricOffset, in: -5.0...5.0, step: 0.1)
                    .tint(Color.beansAmber)
                Text("正数提前，负数延后，用于微调不同步歌词")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
            }
        }
        .padding(16)
        .background { BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)) }
    }
}
