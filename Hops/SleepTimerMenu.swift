import SwiftUI

/// Now Playing's sleep timer: a moon that opens the choices (Off, 15 to 60 minutes, End of
/// song), with the time left beside it while a timer runs. The countdown sits outside the
/// menu's label, so its ticking never redraws the menu while it is open.
struct SleepTimerMenu: View {
    @EnvironmentObject var player: PlayerService

    private static let minuteChoices: [Int] = [15, 30, 45, 60]

    private var active: Bool { player.sleepDeadline != nil || player.sleepAtEnd }

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                Button { player.cancelSleepTimer() } label: { choiceLabel("Off", selected: !active) }
                ForEach(Self.minuteChoices, id: \.self) { minutes in
                    Button { player.setSleepTimer(minutes: minutes) } label: { choiceLabel("\(minutes) minutes", selected: false) }
                }
                Button { player.setSleepAtEndOfSong() } label: { choiceLabel("End of song", selected: player.sleepAtEnd) }
            } label: {
                Image(systemName: active ? "moon.zzz.fill" : "moon.zzz")
                    .foregroundColor(active ? .accentColor : .white.opacity(0.8))
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Sleep timer")
            .accessibilityValue(accessibilityValue)
            remainingLabel
        }
    }

    @ViewBuilder private var remainingLabel: some View {
        if let deadline = player.sleepDeadline {
            TimelineView(.periodic(from: Date(), by: 1)) { context in
                Text(formatTime(max(0, deadline.timeIntervalSince(context.date))))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(.accentColor)
            }
            .accessibilityHidden(true)
        } else if player.sleepAtEnd {
            Text("End of song")
                .font(.caption.weight(.semibold))
                .foregroundColor(.accentColor)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func choiceLabel(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private var accessibilityValue: String {
        if let deadline = player.sleepDeadline {
            let minutes = Int((max(0, deadline.timeIntervalSinceNow) / 60).rounded(.up))
            return "\(minutes) minutes left"
        }
        return player.sleepAtEnd ? "End of song" : "Off"
    }
}
