import SwiftUI

/// A floating dock with one moving selection lens. System glass is used when
/// both the SDK and runtime support it; no private APIs or version spoofing.
struct FloatingGlassNavigation: View {
    @Binding var selection: Int
    @Namespace private var lens
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let labels = ["今日", "记录", "日历", "我的"]
    private let icons = ["house", "chart.bar.xaxis", "calendar", "person.crop.circle"]
    private let tint = Color(red: 0.02, green: 0.65, blue: 0.45)

    var body: some View {
        HStack(spacing: 2) {
            ForEach(labels.indices, id: \.self) { index in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.77)) { selection = index }
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: icons[index])
                            .font(.system(size: 23, weight: selection == index ? .semibold : .regular))
                            .frame(height: 27)
                        Text(labels[index]).font(.system(size: 11, weight: selection == index ? .semibold : .medium))
                    }
                    .foregroundStyle(selection == index ? tint : Color.primary.opacity(0.85))
                    .frame(maxWidth: .infinity).frame(height: 61)
                    .contentShape(Capsule())
                    .background {
                        if selection == index {
                            Capsule(style: .continuous)
                                .fill(scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.055))
                                .overlay(Capsule().strokeBorder(.white.opacity(scheme == .dark ? 0.1 : 0.5), lineWidth: 0.7))
                                .matchedGeometryEffect(id: "selection-lens", in: lens)
                        }
                    }
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(labels[index])
                .accessibilityAddTraits(selection == index ? [.isSelected] : [])
            }
        }
        .padding(6)
        .frame(maxWidth: 500)
        .modifier(DockGlassSurface(opaque: reduceTransparency))
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.32 : 0.95), .white.opacity(0.08), .white.opacity(scheme == .dark ? 0.18 : 0.7)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.09), radius: 20, x: 0, y: 9)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}
private struct DockGlassSurface: ViewModifier {
    let opaque: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if opaque {
            content.background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        } else {
#if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content.background(.ultraThinMaterial, in: Capsule())
            }
#else
            content.background(.ultraThinMaterial, in: Capsule())
#endif
        }
    }
}
