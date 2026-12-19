private import SerenaA11y
internal import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

extension Picker {
  @AppActor
  internal func makeStyleConfiguration(
    options: [ResolvedPickerOption<SelectionValue>],
    disabled: Bool
  ) -> PickerStyleConfiguration {
    let current = selection.wrappedValue
    let sel = selection
    let configOptions = options.map { opt in
      let optDisabled = disabled || opt.isDisabled
      return PickerStyleConfiguration.Option(
        label: opt.labelView ?? AnyView(Text(opt.textLabel)),
        textLabel: opt.textLabel,
        isSelected: opt.value == current,
        isDisabled: optDisabled,
        select: { if !optDisabled { sel.wrappedValue = opt.value } }
      )
    }
    return PickerStyleConfiguration(
      title: title,
      label: AnyView(labelView),
      options: configOptions
    )
  }

  @AppActor
  internal func tabsView(
    options: [ResolvedPickerOption<SelectionValue>],
    disabled: Bool,
    theme: Theme
  ) -> some View {
    let current = selection.wrappedValue
    let sel = selection
    let navOpts = Self.navigationOptions(from: options)
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      ForEach(Array(options.enumerated()), id: \.offset) { pair in
        let opt = pair.element
        let off = disabled || opt.isDisabled
        let on = opt.value == current
        let fg =
          off
          ? theme.palette.foregroundSubtle
          : (on ? theme.palette.accent : theme.palette.foregroundMuted)
        VStack(alignment: .center, spacing: 4) {
          optionLabelView(
            opt,
            foreground: fg,
            weight: on ? .semiBold : .medium,
            font: theme.typography.callout
          )
          .padding(horizontal: 10, vertical: 4)
          Box()
            .frame(height: 2)
            .fillCrossAxis()
            .background(on ? (off ? theme.palette.foregroundSubtle : theme.palette.accent) : .clear)
            .cornerRadius(1)
        }
        .optionSemantics(
          role: .tab,
          label: opt.textLabel,
          selected: on,
          disabled: off,
          index: pair.offset,
          count: options.count,
          onPress: { sel.wrappedValue = opt.value },
          onKeyDown: { k in
            RadioGroup<SelectionValue>.handleNavigationKey(
              k,
              fallbackIndex: pair.offset,
              options: navOpts,
              selection: sel
            )
          }
        )
      }
    }
    .controlSemantics(role: .tabList, label: title, disabled: disabled)
  }

  @AppActor
  internal func inlineView(
    options: [ResolvedPickerOption<SelectionValue>],
    disabled: Bool,
    theme: Theme
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      optionListContent(
        options: options,
        disabled: disabled,
        onSelect: nil,
        onEscape: nil,
        theme: theme
      )
    }
    .padding(4)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .controlSemantics(role: .list, label: title, disabled: disabled)
  }

  @AppActor
  internal func optionLabelView(
    _ opt: ResolvedPickerOption<SelectionValue>,
    foreground: Color,
    weight: FontWeight?,
    font: TextStyle?
  ) -> AnyView {
    if let custom = opt.labelView {
      var view: AnyView = AnyView(custom.foregroundStyle(foreground))
      if let font { view = AnyView(view.font(font)) }
      if let weight { view = AnyView(view.fontWeight(weight)) }
      return view
    }
    var text = Text(opt.textLabel)
    if let font { text = text.font(font) }
    if let weight { text = text.fontWeight(weight) }
    return AnyView(text.foregroundStyle(foreground))
  }

  internal static func navigationOptions(
    from options: [ResolvedPickerOption<SelectionValue>]
  ) -> [RadioOption<SelectionValue>] {
    options.map { RadioOption(value: $0.value, label: $0.textLabel, isDisabled: $0.isDisabled) }
  }
}
