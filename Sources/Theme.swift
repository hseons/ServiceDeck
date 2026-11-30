import SwiftUI

// MARK: - 配色

/// 全局配色令牌。
///
/// 刻意不用系统 `.orange` / `.yellow` 当按钮底色：macOS 深色模式下
/// `borderedProminent + tint(.orange)` 会得到一块高饱和明黄底，系统再往上面
/// 叠近白色前景，实测对比度低到看不清字。这里全部改用低饱和淡色底 + 同色文字。
enum Palette {
    static let accent  = Color(red: 0.38, green: 0.56, blue: 0.99)
    static let running = Color(red: 0.24, green: 0.78, blue: 0.50)
    static let warning = Color(red: 0.96, green: 0.66, blue: 0.24)
    static let danger  = Color(red: 0.94, green: 0.36, blue: 0.40)
    /// UDP 端口用另一个色相，和 TCP 的 accent 一眼能分开
    static let udp     = Color(red: 0.55, green: 0.45, blue: 0.95)

    static let cardFill   = Color.primary.opacity(0.055)
    static let cardStroke = Color.primary.opacity(0.10)
}

extension ServiceState {
    var tint: Color {
        switch self {
        case .running:   return Palette.running
        case .stopped:   return Color.secondary.opacity(0.40)
        case .disabled:  return Palette.warning
        case .notLoaded: return Color.secondary.opacity(0.24)
        case .error:     return Palette.danger
        case .unknown:   return Color.secondary.opacity(0.55)
        }
    }
}

extension EventKind {
    /// 事件类型配色。详情卡片的时间线、全局事件列表共用一套，
    /// 否则同一个「重启」在两处显示成两种颜色。
    var tint: Color {
        switch self {
        case .error, .exit: return Palette.danger
        case .restart:      return Palette.warning
        case .start:        return Palette.running
        case .stop:         return Color.secondary.opacity(0.7)
        }
    }
}

// MARK: - 按钮

/// 胶囊按钮。`solid == false` 时是「淡底 + 同色字」，这是默认形态：
/// 在任何外观模式下文字都保持与背景足够对比。
struct SoftCapsuleStyle: ButtonStyle {
    var tint: Color
    var solid: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(solid ? Color.white : tint)
            .background {
                Capsule().fill(
                    solid
                    ? tint.opacity(configuration.isPressed ? 0.78 : 1.0)
                    : tint.opacity(configuration.isPressed ? 0.24 : 0.12)
                )
            }
            .overlay {
                Capsule().strokeBorder(tint.opacity(solid ? 0 : 0.45), lineWidth: 0.9)
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.9 : 1)
    }
}

/// 行内图标按钮：静止时无背景，hover 时给一层淡色。
struct RowIconStyle: ButtonStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .bold))
            .frame(width: 22, height: 20)
            .foregroundStyle(tint)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.30 : 0.14))
            }
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: - 卡片

/// 详情面板里的分组卡片：淡底 + 细边，替代原来只有一行小标题的裸分组。
struct CardBox<Content: View>: View {
    let title: String
    var accessory: AnyView?
    @ViewBuilder let content: Content

    init(_ title: String, accessory: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .tracking(0.8)
                Spacer(minLength: 0)
                if let accessory { accessory }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.cardFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 0.8)
        }
    }
}

// MARK: - 小标签

/// 端口胶囊。`conflict` 时整颗变红，标签前带警告符号。
/// `udp` 时在端口后面缀一个 udp 小字，避免和同号 TCP 端口看混。
struct PortChip: View {
    let port: Int
    var conflict: Bool = false
    var dimmed: Bool = false
    var udp: Bool = false

    private var tint: Color {
        if conflict { return Palette.danger }
        if dimmed { return Color.secondary }
        return udp ? Palette.udp : Palette.accent
    }

    var body: some View {
        HStack(spacing: 3) {
            if conflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 8, weight: .bold))
            }
            Text(":\(port)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(tint)
        .background { Capsule().fill(tint.opacity(dimmed ? 0.10 : 0.15)) }
        .overlay { Capsule().strokeBorder(tint.opacity(dimmed ? 0.25 : 0.42), lineWidth: 0.8) }
        .textSelection(.enabled)
    }
}
