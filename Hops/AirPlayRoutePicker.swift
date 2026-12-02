import AVKit
import SwiftUI

/// The system's AirPlay speaker picker, as a button.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = .systemRed
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Opens the system's speaker list from somewhere a route picker can't be put, such as a
/// menu item. An invisible `AirPlayRouteAnchor` holds a real `AVRoutePickerView` (the list
/// opens from where it sits); `present()` presses its button. When that button can't be
/// found (a future iOS may build the picker differently) it returns false, and the caller
/// shows a sheet with a visible picker instead.
@MainActor
final class AirPlayRouteController: ObservableObject {
    fileprivate weak var picker: AVRoutePickerView?

    func present() -> Bool {
        guard let picker, picker.window != nil, let button = Self.button(in: picker) else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }

    private static func button(in view: UIView) -> UIButton? {
        for sub in view.subviews {
            if let b = sub as? UIButton { return b }
            if let b = button(in: sub) { return b }
        }
        return nil
    }
}

/// The invisible picker `AirPlayRouteController` presses. Place it where the list should
/// open from (on iPad it is a popover pointing at it).
struct AirPlayRouteAnchor: UIViewRepresentable {
    let controller: AirPlayRouteController

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        v.tintColor = .clear
        v.activeTintColor = .clear
        v.isAccessibilityElement = false
        v.accessibilityElementsHidden = true
        controller.picker = v
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        controller.picker = uiView
    }
}

/// The fallback: a small sheet with a visible picker.
struct AirPlaySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Text("Play on")
                .font(.headline)
            AirPlayButton()
                .frame(width: 64, height: 64)
                .accessibilityLabel("AirPlay")
                .accessibilityHint("Chooses where the audio plays")
            Text("Choose a speaker, AirPlay device or headphones.")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.6))
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .font(.body.weight(.semibold))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
        .background(Color.black.opacity(0.35).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
