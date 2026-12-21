import SwiftUI

struct SleepTimerSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var timerState: SleepTimerState
    @Environment(\.dismiss) private var dismiss

    private let options = [5, 15, 30, 45, 60, 90]
    /// 自定义定时分钟数
    @State private var customMinutesText = "30"
    @FocusState private var customFieldFocused: Bool

    init(timerState: SleepTimerState) {
        self._timerState = ObservedObject(wrappedValue: timerState)
    }

    private var parsedCustomMinutes: Int? {
        let trimmed = customMinutesText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), value > 0 else { return nil }
        return min(value, 720)
    }

    var body: some View {
        let _ = theme.accent
        NavigationStack {
            List {
                if timerState.remaining > 0 {
                    Section("当前定时") {
                        Label {
                            Text(String(format: NSLocalizedString("剩余 %@", comment: ""), timerState.formatted ?? "0:00"))
                        } icon: {
                            Image(systemName: "moon.zzz.fill")
                                .foregroundStyle(Color.beansAmber)
                        }
                    }
                }
                Section("定时关闭播放") {
                    ForEach(options, id: \.self) { minutes in
                        Button {
                            player.startSleepTimer(minutes: minutes)
                            dismiss()
                        } label: {
                            HStack {
                                Text(String(format: NSLocalizedString("%d 分钟后关闭", comment: ""), minutes))
                                    .foregroundStyle(Color.beansLabel)
                                Spacer()
                                if isActive(minutes) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.beansAmber)
                                }
                            }
                        }
                    }
                    Button(role: .destructive) {
                        player.stopSleepTimer()
                        dismiss()
                    } label: {
                        Label("关闭定时", systemImage: "xmark.circle")
                    }
                }
                Section("自定义时长") {
                    HStack {
                        Text("分钟")
                        Spacer()
                        TextField("1-720", text: $customMinutesText)
                            .keyboardType(.numberPad)
                            .focused($customFieldFocused)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .textFieldStyle(.roundedBorder)
                    }
                    Button {
                        guard let minutes = parsedCustomMinutes else { return }
                        customFieldFocused = false
                        player.startSleepTimer(minutes: minutes)
                        dismiss()
                    } label: {
                        Label("开始自定义定时", systemImage: "timer")
                            .foregroundStyle(parsedCustomMinutes == nil ? Color.beansComment : Color.beansLabel)
                    }
                    .disabled(parsedCustomMinutes == nil)
                }
            }
            .navigationTitle("睡眠定时")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        customFieldFocused = false
                    }
                }
            }
        }
    }

    private func isActive(_ minutes: Int) -> Bool {
        timerState.remaining > 0 && timerState.selectedMinutes == minutes
    }
}
