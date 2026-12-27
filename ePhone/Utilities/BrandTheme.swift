//
//  BrandTheme.swift
//  ePhone
//
//  Colours and gradients derived from the brand palette.
//

import SwiftUI
import UIKit

extension Color {
    /// Creates a colour from "RRGGBB" or "AARRGGBB".
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)

        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double

        switch cleaned.count {
        case 8:
            alpha = Double((value & 0xFF000000) >> 24) / 255.0
            red = Double((value & 0x00FF0000) >> 16) / 255.0
            green = Double((value & 0x0000FF00) >> 8) / 255.0
            blue = Double(value & 0x000000FF) / 255.0
        default:
            alpha = 1.0
            red = Double((value & 0xFF0000) >> 16) / 255.0
            green = Double((value & 0x00FF00) >> 8) / 255.0
            blue = Double(value & 0x0000FF) / 255.0
        }

        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

extension Color {
    /// Background of the custom ePhone screens: near-black in Dark, light
    /// grey in Light.
    static let appBackground = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 7.0 / 255.0, green: 9.0 / 255.0, blue: 12.0 / 255.0, alpha: 1)
            : UIColor(red: 242.0 / 255.0, green: 243.0 / 255.0, blue: 247.0 / 255.0, alpha: 1)
    })

    /// Card fill: 4% white in Dark, white in Light.
    static let appCard = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.04)
            : UIColor.white
    })

    /// Card outline: 7% white in Dark, 8% black in Light.
    static let appStroke = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.07)
            : UIColor.black.withAlphaComponent(0.08)
    })

    /// Text on app backgrounds: white in Dark, near-black in Light.
    static let appText = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white
            : UIColor(red: 13.0 / 255.0, green: 16.0 / 255.0, blue: 23.0 / 255.0, alpha: 1)
    })

    /// Link text: bright cyan in Dark, deep blue in Light.
    static let appLink = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.0, green: 0.85, blue: 1.0, alpha: 0.9)
            : UIColor(red: 0.0, green: 0.36, blue: 0.72, alpha: 1)
    })

    /// Soft fill for chips, fields and pills.
    static func appFill(_ alpha: Double) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(CGFloat(alpha))
                : UIColor.black.withAlphaComponent(CGFloat(min(alpha * 1.2, 0.12)))
        })
    }
}

enum BrandTheme {
    static func accent(_ brand: PhoneBrand) -> Color {
        Color(hex: brand.accentHex)
    }

    /// Wallpaper shown on the virtual screen before a guest frame arrives.
    static func wallpaper(_ brand: PhoneBrand) -> LinearGradient {
        LinearGradient(colors: [
            Color(hex: brand.wallpaperTopHex),
            Color(hex: brand.wallpaperBottomHex)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Housing gradient for the physical phone frame.
    static func housing(_ brand: PhoneBrand) -> LinearGradient {
        switch brand {
        case .iphone:
            return LinearGradient(colors: [
                Color(white: 0.16),
                Color(white: 0.06),
                Color(white: 0.12)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .windowsPhone:
            return LinearGradient(colors: [
                Color(hex: "1C1C1E"),
                Color(hex: "0B0B0C"),
                Color(hex: "202022")
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .quantumOS:
            return LinearGradient(colors: [
                Color(hex: "2A1F5C"),
                Color(hex: "0B0820"),
                Color(hex: "1A1238")
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            return LinearGradient(colors: [
                Color(white: 0.13),
                Color(white: 0.04),
                Color(white: 0.1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// Subtle accent glow used behind device previews.
    static func glow(_ brand: PhoneBrand) -> RadialGradient {
        RadialGradient(colors: [
            accent(brand).opacity(0.45),
            accent(brand).opacity(0.0)
        ], center: .center, startRadius: 4, endRadius: 180)
    }

    /// Wall clock style wallpaper line drawn as a SwiftUI decoration.
    static func wallpaperSymbol(_ brand: PhoneBrand) -> String {
        switch brand {
        case .quantumOS: return "atom"
        case .iphone: return "applelogo"
        case .android: return "android"
        case .linux: return "phone.fill"
        case .xiaomi: return "circle.hexagongrid.fill"
        case .samsung: return "s.circle.fill"
        case .huawei: return "h.circle.fill"
        case .amazon: return "a.circle.fill"
        case .oneplus: return "plus.circle.fill"
        case .palm: return "hand.raised.fill"
        case .oppo: return "circle.lefthalf.filled"
        case .tecno: return "camera.fill"
        case .infinix: return "bolt.fill"
        case .alcatel: return "flame.fill"
        case .blackberry: return "circle.grid.cross.fill"
        case .windowsPhone: return "square.grid.2x2.fill"
        }
    }
}

/// Reusable pressable bezel button that reports the press and the release.
struct BezelPressButton<Label: View>: View {
    let actionDown: () -> Void
    let actionUp: () -> Void
    let label: () -> Label

    @State private var isPressed = false

    init(actionDown: @escaping () -> Void,
         actionUp: @escaping () -> Void,
         @ViewBuilder label: @escaping () -> Label) {
        self.actionDown = actionDown
        self.actionUp = actionUp
        self.label = label
    }

    var body: some View {
        label()
            .contentShape(Rectangle())
            .scaleEffect(isPressed ? 0.96 : 1.0)
            .overlay(
                BezelPressCapture(
                    onDown: {
                        isPressed = true
                        actionDown()
                    },
                    onUp: {
                        isPressed = false
                        actionUp()
                    }
                )
            )
            .onDisappear {
                // The view can leave the screen while the button is held.
                // Send a release so the guest key cannot stay down.
                if isPressed {
                    isPressed = false
                    actionUp()
                }
            }
    }
}

/// A transparent UIKit control that reports the exact press start and every
/// press end, including a touch that the system cancels (Control Center, a
/// call banner or a competing system gesture). A SwiftUI DragGesture skips
/// onEnded in those cases, which left guest keys held down.
private struct BezelPressCapture: UIViewRepresentable {
    let onDown: () -> Void
    let onUp: () -> Void

    func makeUIView(context: Context) -> BezelPressControl {
        let control = BezelPressControl()
        control.backgroundColor = .clear
        control.isOpaque = false
        control.isUserInteractionEnabled = true
        control.onDown = onDown
        control.onUp = onUp
        return control
    }

    func updateUIView(_ uiView: BezelPressControl, context: Context) {
        uiView.onDown = onDown
        uiView.onUp = onUp
    }
}

private final class BezelPressControl: UIControl {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?
    private var isDown = false

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if !isDown {
            isDown = true
            onDown?()
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        release()
    }

    override func cancelTracking(with event: UIEvent?) {
        release()
    }

    private func release() {
        if isDown {
            isDown = false
            onUp?()
        }
    }

    deinit {
        if isDown { onUp?() }
    }
}
