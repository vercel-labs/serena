import Serena

/// The curves cross each lens so the viewer can follow the same line through the bevel.
struct LiquidGlassScene: View {
  @Namespace private var glass
  @State private var joined = false
  @State private var expanded = true
  @State private var alternate = false
  @Environment(\.viewportSize) private var viewport
  @Environment(\.theme) private var theme
  @Environment(\.reduceTransparency) private var reduceTransparency

  var body: some View {
    let inset = min(viewport.x * 0.065, 80)
    ZStack {
      LightBands(alternate: alternate)
      VStack(alignment: .center, spacing: 12) {
        HStack(spacing: 16) {
          Text("Liquid Glass")
            .font(.system(size: viewport.x < 650 ? 28 : 44, weight: .bold))
            .foregroundStyle(.white)
            .accessibilityRole(.heading)
          Spacer()
          Button("Shift light") { alternate.toggle() }
            .buttonStyle(.glass(.clear))
            .foregroundStyle(reduceTransparency ? theme.palette.foreground : .white)
            .id("shift-light")
        }
        .fillCrossAxis()
        Spacer()
        lenses
        Spacer()
        controls
      }
      .padding(horizontal: inset, vertical: min(60, viewport.y * 0.075))
      .frame(width: .percent(1), height: .percent(1))
    }
    .frame(width: .percent(1), height: .percent(1))
  }

  @AppActor
  private var lenses: some View {
    let size = max(60, min(184, min(viewport.x * 0.22, viewport.y * 0.27)))
    let tint = Color.srgb(red: 0.22, green: 0.18, blue: 0.94)
    let ink = reduceTransparency ? theme.palette.foreground : Color.black.opacity(0.84)
    return HStack(spacing: min(88, viewport.x * 0.065)) {
      sample("Regular", symbol: "layers", size: size, color: theme.palette.foreground)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: size * 0.28))
      sample("Clear", symbol: "sparkles", size: size, color: ink)
        .glassEffect(.clear.interactive(), in: .circle)
      sample("Tinted", symbol: "star", size: size, color: .white)
        .glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: size * 0.28))
    }
  }

  @AppActor
  private func sample(_ name: String, symbol: String, size: Float, color: Color) -> some View {
    VStack(alignment: .center, spacing: size * 0.06, contentAlignment: .center) {
      Image(systemName: symbol, size: size * 0.22)
        .foregroundStyle(color)
      Text(name)
        .font(.system(size: max(12, size * 0.11), weight: .semiBold))
        .foregroundStyle(color)
    }
    .frame(width: size, height: size)
  }

  @AppActor
  private var controls: some View {
    VStack(alignment: .center, spacing: 24) {
      GlassEffectContainer(spacing: 18) {
        HStack(spacing: 10) {
          tool("sun")
          if expanded {
            tool("cloud")
            tool("moon").glassEffectTransition(.materialize)
          }
        }
      }
      HStack(spacing: 12) {
        Button(joined ? "Blend" : "Unite") { joined.toggle() }
          .buttonStyle(.glass)
          .disabled(!expanded)
          .id("toggle-union")
        Button(expanded ? "Collapse" : "Expand") {
          withAnimation(.snappy(duration: 0.48)) { expanded.toggle() }
        }
        .buttonStyle(.glassProminent)
        .tint(.indigo)
        .id("toggle-tools")
      }
    }
  }

  @AppActor
  private func tool(_ symbol: String) -> some View {
    Image(systemName: symbol, size: 22)
      .foregroundStyle(theme.palette.foreground)
      .padding(17)
      .glassEffect(.regular.interactive(), in: .capsule)
      .glassEffectUnion(id: joined ? "sky" : nil, namespace: glass)
      .glassEffectID(symbol, in: glass)
  }
}

private struct LightBands: View {
  let alternate: Bool

  var body: some View {
    let night = Color.srgb(red: 0.035, green: 0.065, blue: 0.17)
    let blue = Color.srgb(red: 0.11, green: 0.24, blue: 0.83)
    let rose = Color.srgb(red: 0.97, green: 0.12, blue: 0.39)
    let aqua = Color.srgb(red: 0.03, green: 0.81, blue: 0.93)
    let colors: [Color] = alternate ? [rose, .orange, .purple] : [blue, aqua, rose]
    return Canvas { context, size in
      context.fillRect(.zero, size: size, color: night)
      let width = size.x
      let height = size.y
      func band(_ t: Float) -> Path {
        let shift: Float = alternate ? 0.12 : 0
        var path = Path()
        path.move(to: [0, height * (0.24 + t * 0.53)])
        path.addCurve(
          to: [width, height * (0.38 + shift + t * 0.43)],
          control1: [width * 0.39, height * (0.9 - shift + t * 0.34)],
          control2: [width * 0.63, height * (0.06 + shift + t * 0.66)])
        return path
      }
      for i in 0..<3 {
        var path = band(Float(i) * 0.41 - 0.25)
        path.addLine(to: size)
        path.addLine(to: [0, height])
        path.closeSubpath()
        let gradient = Gradient(colors: [colors[i], colors[(i + 1) % 3], night])
        let start: SIMD2<Float> = [i == 1 ? width : 0, height * 0.2]
        let end: SIMD2<Float> = [i == 1 ? 0 : width, height * 0.8]
        context.fill(path, with: .linearGradient(gradient, startPoint: start, endPoint: end))
      }
      for i in 0...22 {
        let ink = Color.white.opacity(i.isMultiple(of: 5) ? 0.46 : 0.14)
        context.stroke(band(Float(i) / 30 - 0.17), with: .color(ink), lineWidth: 1)
      }
    }
    .frame(width: .percent(1), height: .percent(1))
    .accessibilityHidden(true)
  }
}
