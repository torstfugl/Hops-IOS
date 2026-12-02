import SwiftUI

/// The sleep timer's choices (Off, 15 to 60 minutes, End of song), for a menu: Now Playing's
/// playback options submenu and the countdown chip's own menu.
struct SleepTimerMenuItems: View {
    @EnvironmentObject var player: PlayerService

    private static let minuteChoices: [Int] = [15, 30, 45, 60]

    private var active: Bool { player.sleepDeadline != nil || player.sleepAtEnd }

    var body: some View {
        Button {
            player.cancelSleepTimer()
            Haptics.selection()
        } label: {
            choiceLabel("Off", selected: !active)
        }
        ForEach(Self.minuteChoices, id: \.self) { minutes in
            Button {
                player.setSleepTimer(minutes: minutes)
                Haptics.selection()
            } label: {
                choiceLabel("\(minutes) minutes", selected: false)
            }
        }
        Button {
            player.setSleepAtEndOfSong()
            Haptics.selection()
        } label: {
            choiceLabel("End of song", selected: player.sleepAtEnd)
        }
    }

    @ViewBuilder private func choiceLabel(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }
}

/// The time left on a running sleep timer, as a small chip that opens the timer's choices.
/// It shows nothing while no timer runs. The countdown sits outside the menu's label, so its
/// ticking never redraws the menu while it is open.
struct SleepTimerChip: View {
    @EnvironmentObject var player: PlayerService

    private var active: Bool { player.sleepDeadline != nil || player.sleepAtEnd }

    var body: some View {
        if active {
            HStack(spacing: 4) {
                Menu {
                    SleepTimerMenuItems()
                } label: {
                    Image(systemName: "moon.zzz.fill")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Sleep timer")
                .accessibilityValue(SleepTimerText.accessibilityValue(player))
                remainingLabel
            }
            .foregroundColor(.accentColor)
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .background(Capsule().fill(Color.white.opacity(0.12)))
            .transition(.opacity.combined(with: .scale(scale: 0.85)))
        }
    }

    @ViewBuilder private var remainingLabel: some View {
        if let deadline = player.sleepDeadline {
            TimelineView(.periodic(from: Date(), by: 1)) { context in
                Text(formatTime(max(0, deadline.timeIntervalSince(context.date))))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
            .accessibilityHidden(true)
        } else if player.sleepAtEnd {
            Text("End of song")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
    }
}

enum SleepTimerText {
    @MainActor static func accessibilityValue(_ player: PlayerService) -> String {
        if let deadline = player.sleepDeadline {
            let minutes = Int((max(0, deadline.timeIntervalSinceNow) / 60).rounded(.up))
            return "\(minutes) minutes left"
        }
        return player.sleepAtEnd ? "End of song" : "Off"
    }
}
