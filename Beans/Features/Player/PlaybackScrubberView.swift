import SwiftUI

struct ReferenceScrubber: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var clock: PlaybackClock
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let rawDuration = max(clock.duration, player.currentSong?.duration ?? 0)
                let canScrub = player.currentSong != nil && rawDuration.isFinite && rawDuration > 0
                let total = max(rawDuration.isFinite ? rawDuration : 1, 1)
                let displayProgress = scrubbing ? scrubValue : clock.progress
                let progress = canScrub ? min(max(displayProgress / total, 0), 1) : 0
                let width = geometry.size.width

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.18))
                        .frame(height: 4)
                    Capsule()
                        .fill(.white.opacity(0.88))
                        .frame(width: width * progress, height: 4)
                    Circle()
                        .fill(.white)
                        .frame(width: scrubbing ? 18 : 12, height: scrubbing ? 18 : 12)
                        .shadow(color: .white.opacity(scrubbing ? 0.55 : 0.28), radius: scrubbing ? 10 : 3)
                        .offset(x: max(0, min(width - (scrubbing ? 18 : 12), width * progress - (scrubbing ? 9 : 6))))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard canScrub else { return }
                            if !scrubbing {
                                BeansHaptics.medium()
                            }
                            scrubbing = true
                            scrubValue = min(max(value.location.x / max(width, 1), 0), 1) * total
                        }
                        .onEnded { _ in
                            guard canScrub, scrubbing else {
                                scrubbing = false
                                return
                            }
                            player.seek(to: scrubValue)
                            scrubbing = false
                            BeansHaptics.tap()
                        }
                )
                .overlay(alignment: .topLeading) {
                    if scrubbing {
                        Text(beansTimeString(scrubValue))
                            .font(BeansFont.appFont(11, .semibold, .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.44), in: Capsule())
                            .offset(x: max(0, min(width - 62, width * progress - 31)), y: -28)
                            .transition(.scale(scale: 0.92).combined(with: .opacity))
                    }
                }
            }
            .frame(height: 30)

            let rawTotal = max(clock.duration, player.currentSong?.duration ?? 0)
            let total = rawTotal.isFinite && rawTotal > 0 ? rawTotal : 0
            let displayedProgress = scrubbing ? scrubValue : clock.progress
            HStack {
                Text(beansTimeString(displayedProgress))
                Spacer()
                Text(beansTimeString(total))
            }
            .font(BeansFont.appFont(11, .regular, .monospaced))
            .foregroundStyle(.white.opacity(0.52))
        }
        .frame(maxWidth: 420)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(beansTimeString(scrubbing ? scrubValue : clock.progress)) / \(beansTimeString(max(clock.duration, player.currentSong?.duration ?? 0)))")
        .accessibilityAdjustableAction { direction in
            let total = max(clock.duration, player.currentSong?.duration ?? 0)
            guard player.currentSong != nil, total.isFinite, total > 0 else { return }
            let delta: Double = direction == .increment ? 10 : -10
            let target = min(max(clock.progress + delta, 0), total)
            player.seek(to: target)
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: scrubbing)
        .onChange(of: player.currentSong?.identityKey) { _ in
            scrubbing = false
        }
    }
}
