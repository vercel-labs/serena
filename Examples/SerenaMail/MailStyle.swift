import Serena
import SerenaKit

func mailColor(_ rgb: UInt32) -> Color {
  .srgb(
    red: Float(rgb >> 16) / 255, green: Float((rgb >> 8) & 255) / 255,
    blue: Float(rgb & 255) / 255)
}

extension Theme {
  var mailTheme: Theme {
    let dark = colorScheme == .dark
    var p = palette
    p.canvas = mailColor(dark ? 0x202322 : 0xFFFFFF)
    p.surface = mailColor(dark ? 0x1B1E1E : 0xFAFBFA)
    p.surfaceSubtle = mailColor(dark ? 0x151918 : 0xF0F3F0)
    p.surfaceInteractive = mailColor(dark ? 0x2B302F : 0xEDF0EE)
    p.surfaceElevated = p.canvas
    p.foreground = mailColor(dark ? 0xF3F4EF : 0x1F2725)
    p.foregroundMuted = mailColor(dark ? 0xBEC6C2 : 0x495450)
    p.foregroundSubtle = mailColor(dark ? 0xA1ABA6 : 0x626F69)
    p.accent = mailColor(dark ? 0x91D5BF : 0x176352)
    p.foregroundOnAccent = mailColor(dark ? 0x13372E : 0xFFFFFF)
    p.selection = mailColor(dark ? 0x293F39 : 0xDFEEE8)
    p.accentSubtle = p.selection
    p.focusRing = p.accent
    p.border = mailColor(dark ? 0x343A38 : 0xE1E6E3)
    p.warning = mailColor(dark ? 0xE8B45F : 0xB4781C)
    return Theme(colorScheme: colorScheme, palette: p)
  }
}

struct MailIconButton: View {
  let id: String
  let label: String
  let symbol: String
  var tint: Color?
  let action: @AppActor () -> Void
  @Environment(\.theme) private var theme

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol, size: 18)
        .foregroundStyle(tint ?? theme.palette.foregroundMuted)
    }
    .buttonStyle(.plain)
    .frame(width: 32, height: 32)
    .cursor(.pointer)
    .id(id)
    .accessibilityLabel(label)
    .help(label)
  }
}

struct MailAvatar: View {
  let initials: String
  let color: Color
  var size: Float = 34

  var body: some View {
    ZStack(alignment: .center) {
      Circle().fill(color).frame(width: size, height: size)
      Text(initials)
        .font(.system(size: size * 0.35, weight: .semiBold))
        .foregroundStyle(Color.white)
    }
    .frame(width: size, height: size)
    .flexShrink(0)
  }
}

struct MailSendButton: View {
  let id: String
  var title = "Send"
  let action: @AppActor () -> Void

  var body: some View {
    let radius: Float = 8
    Button(action: action) {
      HStack(alignment: .center, spacing: 7) {
        Image(systemName: "paperplane", size: 14)
        Text(title).font(.system(size: 13, weight: .semiBold))
      }
      .padding(horizontal: 15, vertical: 8)
    }
    .buttonStyle(ActionButtonStyle(cornerRadius: radius))
    .cornerRadius(radius)
    .cursor(.pointer)
    .flexShrink(0)
    .id(id)
    .accessibilityLabel(title)
  }
}
