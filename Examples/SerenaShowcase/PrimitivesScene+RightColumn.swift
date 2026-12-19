import Serena

struct PrimitivesShapesCard: View {
  let theme: Theme

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 6) {
        Text("GPU Vector Shapes")
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(theme.palette.foreground)
          .accessibilityRole(.heading)
        Spacer()
        Text("5 Analytic SDFs")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      .fillCrossAxis()
      PrimitivesShapesRow(theme: theme)
        .fillCrossAxis()
    }
    .padding(10)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-shapes-card")
  }
}

private struct PrimitivesShapesRow: View {
  let theme: Theme

  var body: some View {
    let rim = theme.palette.borderStrong
    HStack(minimumSpacing: 6) {
      VStack(alignment: .center, spacing: 3) {
        Rectangle()
          .fill(theme.palette.accent)
          .stroke(rim, lineWidth: 1)
          .frame(width: 44, height: 26)
        Text("Rect").font(theme.typography.caption).foregroundStyle(theme.palette.foregroundMuted)
      }
      VStack(alignment: .center, spacing: 3) {
        RoundedRectangle(cornerRadius: 8)
          .fill(theme.palette.success)
          .stroke(rim, lineWidth: 1)
          .frame(width: 44, height: 26)
        Text("Round").font(theme.typography.caption).foregroundStyle(theme.palette.foregroundMuted)
      }
      VStack(alignment: .center, spacing: 3) {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(theme.palette.warning)
          .stroke(rim, lineWidth: 1)
          .frame(width: 44, height: 26)
        Text("Squircle")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      VStack(alignment: .center, spacing: 3) {
        Circle()
          .fill(theme.palette.danger)
          .stroke(rim, lineWidth: 1.5)
          .frame(width: 28, height: 28)
        Text("Circle").font(theme.typography.caption).foregroundStyle(theme.palette.foregroundMuted)
      }
      VStack(alignment: .center, spacing: 3) {
        Capsule()
          .fill(theme.palette.accentHover)
          .stroke(rim, lineWidth: 1)
          .frame(width: 54, height: 24)
        Text("Capsule")
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
    }
  }
}

struct PrimitivesCanvasCard: View {
  let model: PrimitivesSceneModel
  let theme: Theme

  var body: some View {
    let exposureScale = Float(min(max(model.exposure / 100.0, 0.35), 1.0))
    let palette = theme.palette

    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 6) {
        Text("Canvas Telemetry")
          .font(theme.typography.callout)
          .fontWeight(.semiBold)
          .foregroundStyle(palette.foreground)
          .accessibilityRole(.heading)
        Spacer()
        Text("Bars • Sparkline • Peak")
          .font(theme.typography.caption)
          .foregroundStyle(palette.foregroundMuted)
      }
      .fillCrossAxis()
      Canvas { ctx, size in
        Self.drawTelemetryChart(ctx: &ctx, size: size, scale: exposureScale, palette: palette)
      }
      .frame(width: .percent(1.0), height: .points(112))
      .id("primitives-canvas")
    }
    .padding(10)
    .background(palette.surface)
    .border(palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .id("primitives-canvas-card")
  }

  private static func drawTelemetryChart(
    ctx: inout GraphicsContext,
    size: SIMD2<Float>,
    scale: Float,
    palette: Palette
  ) {
    let w = size.x
    let h = size.y
    guard w > 32 && h > 32 else { return }

    ctx.fillRect(.zero, size: size, color: palette.surfaceSubtle, cornerRadius: 6)
    ctx.strokeRect(.zero, size: size, color: palette.border, lineWidth: 1, cornerRadius: 6)

    let padX: Float = 14
    let padTop: Float = 20
    let padBottom: Float = 12
    let chartW = w - padX * 2
    let chartH = h - padTop - padBottom
    let baselineY = h - padBottom

    let gridColor = palette.border.scaledOpacity(by: 0.55)
    for step in 1...3 {
      let y = baselineY - chartH * (Float(step) / 4.0)
      ctx.strokeLine(from: SIMD2(padX, y), to: SIMD2(w - padX, y), width: 1, color: gridColor)
    }

    let rawSamples: [Float] = [0.34, 0.52, 0.44, 0.68, 0.58, 0.86, 0.96, 0.74, 0.62, 0.81]
    let count = rawSamples.count
    let slotW = chartW / Float(count)
    let barW = max(slotW * 0.56, 8)
    let peakIndex = 6
    var points: [SIMD2<Float>] = []
    points.reserveCapacity(count)

    for (idx, sample) in rawSamples.enumerated() {
      let norm = min(max(sample * (0.65 + 0.35 * scale), 0.12), 0.96)
      let barH = chartH * norm
      let x = padX + Float(idx) * slotW + (slotW - barW) * 0.5
      let y = baselineY - barH
      let barColor = idx == peakIndex ? palette.success : palette.accent.scaledOpacity(by: 0.78)
      ctx.fillRect(SIMD2(x, y), size: SIMD2(barW, barH), color: barColor, cornerRadius: 3)
      points.append(SIMD2(x + barW * 0.5, max(padTop * 0.75, y - 5)))
    }

    for idx in 1..<points.count {
      ctx.strokeLine(from: points[idx - 1], to: points[idx], width: 2.0, color: palette.warning)
    }
    for (idx, pt) in points.enumerated() {
      let dotColor = idx == peakIndex ? palette.danger : palette.warning
      ctx.fillCircle(center: pt, radius: idx == peakIndex ? 3.5 : 2.5, color: dotColor)
    }

    let peak = points[peakIndex]
    let tipY = max(5.0, peak.y - 5.0)
    ctx.fillTriangle(
      SIMD2(peak.x, tipY),
      SIMD2(peak.x - 5.5, max(2.0, tipY - 8.0)),
      SIMD2(peak.x + 5.5, max(2.0, tipY - 8.0)),
      color: palette.danger
    )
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
      // Align the list clip and the pinned header to a whole point below the canvas.
      .frame(height: 20.5)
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
