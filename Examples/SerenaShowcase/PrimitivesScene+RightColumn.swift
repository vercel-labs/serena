import Serena

struct PrimitivesShapesCard: View {
  let theme: Theme
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    let palette = theme.palette
    let compact = viewport.x < 320
    VStack(alignment: .leading, spacing: 6) {
      Text("Shapes")
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(palette.foreground)
        .accessibilityRole(.heading)
        .frame(height: 20)
      GridView(columns: Array(repeating: .fr(1), count: 5), rows: [.fr(1)]) {
        sample("Rect") {
          Rectangle().fill(palette.accent).frame(width: 38, height: 26)
        }
        sample(compact ? "Round" : "Rounded") {
          RoundedRectangle(cornerRadius: 6)
            .fill(palette.success)
            .frame(width: 38, height: 26)
        }
        sample("Squircle") {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(palette.warning)
            .frame(width: 30, height: 26)
        }
        sample("Circle") {
          Circle().fill(palette.danger).frame(width: 26, height: 26)
        }
        sample(compact ? "Pill" : "Capsule") {
          Capsule().fill(palette.accentHover).frame(width: 46, height: 26)
        }
      }
      .fillCrossAxis()
      .frame(height: 48)
    }
    .padding(10)
    .background(palette.surface)
    .border(palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-shapes-card")
  }

  @AppActor
  private func sample(_ name: String, @ViewBuilder shape: () -> some View) -> some View {
    VStack(alignment: .center, spacing: 4) {
      shape()
      Text(name)
        .lineLimit(1)
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.foregroundMuted)
    }
  }
}

struct PrimitivesCanvasCard: View {
  let model: PrimitivesSceneModel
  let theme: Theme
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    let palette = theme.palette
    let values = model.samples
    let style = model.chartStyle
    let peak = values.indices.max { values[$0] < values[$1] }
    let peakValue = peak.map { values[$0] } ?? 0
    let peakLabel = "Peak \(Int((peakValue * 100).rounded()))%"
    let highlighted = model.highlightPeak && peakValue > 0 ? peak : nil
    let height = min(210, max(110, 110 + ((viewport.y - 600) * 0.25).rounded()))
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center) {
        Text("Signal")
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(palette.foreground)
          .accessibilityRole(.heading)
        Spacer()
        if model.highlightPeak {
          Label(spacing: 6) {
            Text(peakLabel)
              .font(theme.typography.caption)
              .foregroundStyle(palette.foregroundMuted)
          } icon: {
            ProgressView(value: peakValue)
              .progressViewStyle(.circular)
              .controlSize(.mini)
          }
          .id("primitives-peak")
        }
      }
      .fillCrossAxis()
      .frame(height: 20)
      Canvas { context, size in
        Self.draw(
          &context, size: size, values: values, style: style, peak: highlighted, palette: palette
        )
      }
      .frame(width: .percent(1), height: .points(height))
      .accessibilityLabel("Signal, \(values.count) samples, \(peakLabel)")
      .id("primitives-canvas")
    }
    .padding(10)
    .background(palette.surface)
    .border(palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-canvas-card")
  }

  private static func draw(
    _ context: inout GraphicsContext,
    size: SIMD2<Float>,
    values: [Float],
    style: PrimitivesSceneModel.ChartStyle,
    peak: Int?,
    palette: Palette
  ) {
    guard size.x > 32 && size.y > 32 && !values.isEmpty else { return }
    let baseline = size.y - 7
    let height = size.y - 14
    let spacing = size.x / Float(values.count)
    let width = min(48, spacing * 0.62)
    for step in 0...4 {
      let y = baseline - height * Float(step) / 4
      context.fillRect(
        [0, y], size: [size.x, 1], color: palette.border.scaledOpacity(by: 0.55))
    }

    let points = values.enumerated().map { index, value in
      SIMD2((Float(index) + 0.5) * spacing, baseline - height * value)
    }
    if style != .line {
      let bar = palette.accent.scaledOpacity(by: style == .bars ? 0.54 : 0.28)
      for (index, point) in points.enumerated() where point.y < baseline {
        let barHeight = baseline - point.y
        context.fillRect(
          [point.x - width * 0.5, point.y],
          size: [width, barHeight],
          color: index == peak ? palette.accent : bar,
          cornerRadius: min(3, barHeight * 0.5)
        )
      }
    }
    if style != .bars {
      for index in 1..<points.count {
        context.strokeLine(
          from: points[index - 1], to: points[index], width: 2, color: palette.accent)
      }
      for (index, point) in points.enumerated() {
        let radius: Float = index == peak ? 5 : 3
        context.fillCircle(center: point, radius: radius + 1, color: palette.surface)
        context.fillCircle(center: point, radius: radius, color: palette.accent)
        if index == peak {
          context.fillCircle(center: point, radius: 2, color: palette.surface)
        }
      }
    }
  }
}

struct PrimitivesMillionListCard: View {
  let model: PrimitivesSceneModel
  let theme: Theme

  var body: some View {
    let palette = theme.palette
    let sections = model.stickyHeaders ? model.sections : []
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .center, spacing: 6) {
        Text("Variable-Height List")
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(palette.foreground)
          .accessibilityRole(.heading)
        Spacer()
        Text("1,000,000 rows")
          .font(theme.typography.mono)
          .fontSize(11)
          .foregroundStyle(palette.foregroundMuted)
      }
      .fillCrossAxis()
      .frame(height: 21)
      List(
        count: PrimitivesSceneModel.totalRows,
        controller: model.listController,
        sections: sections,
        autoMeasureRowHeights: true,
        sectionHeader: { PrimitivesStickyHeaderView(section: $0, theme: theme) },
        rowContent: { index in
          let row = PrimitivesVariableRowView(index: index, theme: theme)
          if let section = sections.first(where: { $0.startIndex == index }) {
            // The section overlay starts at the top of its first measured row.
            VStack(spacing: 0) { row.fillCrossAxis() }
              .padding(.top, Float(section.headerHeight))
          } else {
            row
          }
        }
      )
      .fillCrossAxis()
      .flexGrow(1)
      .id("primitives-million-list")
      .accessibilityLabel("1,000,000 Row Variable List")
    }
    .padding(10)
    .flexGrow(1)
    .background(palette.surface)
    .border(palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-list-card")
  }
}

private struct PrimitivesStickyHeaderView: View {
  let section: ListSectionDescriptor
  let theme: Theme

  var body: some View {
    let info = PrimitivesSceneModel.sectionTitle(for: section.id)
    let palette = theme.palette
    HStack(alignment: .center, spacing: 8) {
      Text(info.title)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontSize(12)
        .fontWeight(.semiBold)
        .foregroundStyle(palette.foreground)
        .flexGrow(1)
      Text(info.range)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(palette.foregroundMuted)
        .flexShrink(0)
    }
    .padding(top: 0, leading: 8, trailing: 20)
    .background(palette.surfaceInteractive)
    .id("sticky-header-\(section.id)")
  }
}

private struct PrimitivesVariableRowView: View {
  let index: Int
  let theme: Theme

  var body: some View {
    let meta = PrimitivesSceneModel.rowMetadata(at: index)
    let expanded = PrimitivesSceneModel.isExpandedRow(index)
    let palette = theme.palette
    let height =
      expanded ? PrimitivesSceneModel.expandedRowHeight : PrimitivesSceneModel.compactRowHeight
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text("#\(index)")
        .lineLimit(1)
        .font(theme.typography.mono)
        .fontSize(11)
        .foregroundStyle(palette.foregroundMuted)
        .frame(width: 50)
        .flexShrink(0)
      Text(meta.tag)
        .lineLimit(1)
        .font(theme.typography.caption)
        .fontWeight(.semiBold)
        .foregroundStyle(palette.accent)
        .frame(width: 24)
        .flexShrink(0)
      VStack(alignment: .leading, spacing: 1) {
        Text(meta.title)
          .lineLimit(1)
          .font(theme.typography.caption)
          .fontSize(12)
          .foregroundStyle(palette.foreground)
        if expanded {
          Text(meta.detail)
            .lineLimit(1)
            .font(theme.typography.caption)
            .foregroundStyle(palette.foregroundMuted)
        }
      }
      .flexGrow(1)
    }
    .padding(top: 6, leading: 8, trailing: 20)
    .frame(height: height)
    .background(index.isMultiple(of: 2) ? palette.surface : palette.canvas)
    .id("p11-row-\(index)")
  }
}
