import SerenaCore
internal import SerenaRender

private protocol LiveWakeSource: AnyObject, Sendable {
  func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken
  func removeWakeObserver(_ token: LiveWakeToken)
}

extension Live: LiveWakeSource {}
extension LiveUniforms: LiveWakeSource {}
extension LiveBars: LiveWakeSource {}

extension EffectUniforms: LiveWakeSource {
  fileprivate func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken {
    wake.add(handler)
  }

  fileprivate func removeWakeObserver(_ token: LiveWakeToken) { wake.remove(token) }
}

extension ExternalTexture: LiveWakeSource {
  fileprivate func addWakeObserver(_ handler: @escaping @Sendable () -> Void) -> LiveWakeToken {
    wake.add(handler)
  }

  fileprivate func removeWakeObserver(_ token: LiveWakeToken) { wake.remove(token) }
}

/// A payload retains its ordinary sources directly. Texture IDs remain valid keys even
/// when a producer unregisters between the payload's installation and removal.
private enum WakeReference {
  case binding(any LiveWakeSource)
  case texture(ExternalTextureID)

  enum Key: Hashable {
    case binding(ObjectIdentifier)
    case texture(ExternalTextureID)
  }

  var key: Key {
    switch self {
    case .binding(let source): .binding(ObjectIdentifier(source))
    case .texture(let id): .texture(id)
    }
  }

  var source: (any LiveWakeSource)? {
    switch self {
    case .binding(let source): source
    case .texture(let id): ExternalTextureRegistry.shared.texture(id)
    }
  }
}

extension PresentedNodePayload {
  /// Visit every occurrence, including repeated references in the same node. Installation
  /// and removal use exactly the same traversal, independent of producer availability.
  fileprivate func visitWakeReferences(_ visit: (WakeReference) -> Void) {
    for background in sharedTextInstances.backgrounds {
      if let hover = background.hover { visit(.binding(hover.target)) }
    }
    if let media = cold.value {
      if let id = media.resolvedImage?.externalTextureID { visit(.texture(id)) }
      for image in media.canvasResolvedImages.values {
        if let id = image.externalTextureID { visit(.texture(id)) }
      }
      for image in media.clipShapeResolvedImages.values {
        if let id = image.externalTextureID { visit(.texture(id)) }
      }
    }
    guard let style = visual.cold.value else { return }
    if let source = style.live.background { visit(.binding(source)) }
    if let source = style.live.opacity { visit(.binding(source)) }
    if let source = style.live.rotation { visit(.binding(source)) }
    if let source = style.live.blur { visit(.binding(source)) }
    if let source = style.live.offset { visit(.binding(source)) }
    if let source = style.live.scale { visit(.binding(source)) }
    if let source = style.live.cornerRadii { visit(.binding(source)) }
    guard let effect = style.effectSpec else { return }
    if let source = effect.liveUniforms { visit(.binding(source)) }
    if let source = effect.uniforms { visit(.binding(source)) }
    if let source = effect.liveBars { visit(.binding(source)) }
    if let id = effect.auxiliary0 { visit(.texture(id)) }
    if let id = effect.auxiliary1 { visit(.texture(id)) }
  }
}

/// One observer per source per scene. Only the source invokes the Sendable handler from
/// other threads. Membership and reference counts belong to the render actor.
@RenderActor
internal struct LiveWakeRegistry: ~Copyable {
  private struct Registration {
    weak let source: (any LiveWakeSource)?
    let token: LiveWakeToken?
    var references: UInt64 = 0

    init(_ source: (any LiveWakeSource)?, handler: @escaping @Sendable () -> Void) {
      self.source = source
      token = source?.addWakeObserver(handler)
    }

    func cancel() {
      if let token { source?.removeWakeObserver(token) }
    }
  }

  private let handler: @Sendable () -> Void
  private var registrations: [WakeReference.Key: Registration] = [:]

  internal init(handler: @escaping @Sendable () -> Void) {
    self.handler = handler
  }

  deinit {
    for entry in registrations.values { entry.cancel() }
  }

  /// Count incoming references first so a source moving between nodes stays subscribed
  /// throughout a commit, regardless of node order. Only the first use resolves a texture.
  internal mutating func retain(_ payloads: Span<PresentedNodePayload>) {
    let handler = self.handler
    for i in payloads.indices {
      payloads[i].visitWakeReferences { reference in
        registrations[reference.key, default: Registration(reference.source, handler: handler)]
          .references += 1
      }
    }
  }

  internal mutating func release(_ payload: borrowing PresentedNodePayload) {
    payload.visitWakeReferences { reference in
      guard let index = registrations.index(forKey: reference.key) else {
        preconditionFailure("Unbalanced retained payload wake reference")
      }
      if registrations.values[index].references == 1 {
        registrations.remove(at: index).value.cancel()
      } else {
        registrations.values[index].references -= 1
      }
    }
  }
}
