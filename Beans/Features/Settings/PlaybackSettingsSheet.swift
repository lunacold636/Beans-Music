import SwiftUI

struct PlaybackSettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.Key.mixesWithOthers) private var mixesWithOthers = false
    @AppStorage(AppSettings.Key.audioQuality) private var playbackAudioQualityRaw = BeansAudioQuality.hires.rawValue
    @AppStorage(BeansHaptics.enabledKey) private var hapticsEnabled = true
    @AppStorage(AppSettings.Key.autoResumeLast) private var autoResumeLastPlayback = false
    @ObservedObject private var audioCache = AudioCacheManager.shared
    @State private var confirmClearAudioCache = false

    private var selectedQuality: BeansAudioQuality {
        BeansAudioQuality(rawValue: playbackAudioQualityRaw) ?? .hires
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                ScrollView {
                    VStack(spacing: 14) {
                        VStack(spacing: 14) {
                            Toggle(isOn: $mixesWithOthers) {
                                HStack(spacing: 12) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(Color.beansAmber)
                                        .frame(width: 28)
                                    Text("与其他音频同时播放")
                                        .font(BeansFont.appFont(15))
                                        .foregroundStyle(Color.beansLabel)
                                }
                            }
                            .toggleStyle(.switch)
                            .tint(Color.beansAmber)
                            .onChange(of: mixesWithOthers) { value in
                                PlayerManager.applyAudioMixPreference(value)
                            }

                            Divider().overlay(Color.beansComment.opacity(0.15))

                            Toggle(isOn: $autoResumeLastPlayback) {
                                HStack(spacing: 12) {
                                    Image(systemName: "play.square.stack.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(Color.beansAmber)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("启动时自动播放上次歌曲")
                                            .font(BeansFont.appFont(15))
                                            .foregroundStyle(Color.beansLabel)
                                        Text("打开软件后自动恢复上次未播放完的歌曲")
                                            .font(BeansFont.appFont(11))
                                            .foregroundStyle(Color.beansComment)
                                    }
                                }
                            }
                            .toggleStyle(.switch)
                            .tint(Color.beansAmber)

                            Divider().overlay(Color.beansComment.opacity(0.15))

                            Toggle(isOn: $hapticsEnabled) {
                                HStack(spacing: 12) {
                                    Image(systemName: "iphone.radiowaves.left.and.right")
                                        .font(.system(size: 14))
                                        .foregroundStyle(Color.beansAmber)
                                        .frame(width: 28)
                                    Text("触感反馈")
                                        .font(BeansFont.appFont(15))
                                        .foregroundStyle(Color.beansLabel)
                                }
                            }
                            .toggleStyle(.switch)
                            .tint(Color.beansAmber)
                        }
                        .padding(16)
                        .background {
                            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 9) {
                                Image(systemName: "waveform")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.beansAmber)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("播放音质")
                                        .font(BeansFont.appFont(14, .semibold))
                                        .foregroundStyle(Color.beansLabel)
                                    Text("按列表选择，无法使用时会由平台自动降级。")
                                        .font(BeansFont.appFont(10))
                                        .foregroundStyle(Color.beansComment)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(BeansAudioQuality.allCases) { quality in
                                        let selected = selectedQuality == quality
                                        Button {
                                            playbackAudioQualityRaw = quality.rawValue
                                            BeansHaptics.select()
                                        } label: {
                                            HStack(spacing: 5) {
                                                Text(quality.displayName)
                                                if selected {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 9, weight: .bold))
                                                }
                                            }
                                            .font(BeansFont.appFont(12, selected ? .semibold : .medium))
                                            .foregroundStyle(selected ? Color.beansAmber : Color.beansLabel)
                                            .padding(.horizontal, 12)
                                            .frame(height: 31)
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
                                .padding(.horizontal, 1)
                            }
                        }
                        .padding(16)
                        .background {
                            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: "internaldrive.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color.beansAmber)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("音频播放缓存")
                                        .font(BeansFont.appFont(14, .semibold))
                                        .foregroundStyle(Color.beansLabel)
                                    Text("已缓存 \(audioCache.cachedCount) 首 · \(audioCache.formattedUsedSize)")
                                        .font(BeansFont.appFont(11))
                                        .foregroundStyle(Color.beansComment)
                                }
                                Spacer()
                                if audioCache.usedBytes > 0 {
                                    Button {
                                        BeansHaptics.tap()
                                        confirmClearAudioCache = true
                                    } label: {
                                        Text("清空")
                                            .font(BeansFont.appFont(12, .medium))
                                            .foregroundStyle(Color.red)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 5)
                                            .background { BeansSurface(shape: Capsule()) }
                                    }
                                    .buttonStyle(GlassPressButtonStyle(scale: 0.95))
                                }
                            }

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(AudioCacheManager.limitOptionsMB, id: \.self) { mb in
                                        let selected = audioCache.maxSizeMB == mb
                                        Button {
                                            audioCache.maxSizeMB = mb
                                            BeansHaptics.select()
                                        } label: {
                                            Text(AudioCacheManager.formatLimitLabel(mb))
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
                                .padding(.horizontal, 1)
                            }

                            Toggle(isOn: Binding(
                                get: { audioCache.wifiOnly },
                                set: { audioCache.wifiOnly = $0 }
                            )) {
                                Text("仅 Wi-Fi 自动缓存")
                                    .font(BeansFont.appFont(13))
                                    .foregroundStyle(Color.beansLabel)
                            }
                            .toggleStyle(.switch)
                            .tint(Color.beansAmber)

                            Text("听过的歌曲会自动按音质缓存在本机，再次播放直接秒播不耗流量，超过上限时自动清理最久未听的歌曲。")
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                        .padding(16)
                        .background {
                            BeansGlass(shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("播放设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .beansToastOverlay()
        }
        .onAppear { audioCache.refreshStats() }
        .confirmationDialog("确定清空全部已缓存的音频文件吗？", isPresented: $confirmClearAudioCache, titleVisibility: .visible) {
            Button("清空缓存", role: .destructive) {
                audioCache.clearAll()
                BeansHaptics.success()
                ToastCenter.shared.show("音频缓存已清空")
            }
            Button("取消", role: .cancel) {}
        }
    }
}
