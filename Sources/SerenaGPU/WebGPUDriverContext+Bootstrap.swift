internal import CWebGPU
internal import SerenaRender
private import Synchronization

/// A callback owns one retain until delivery. The caller owns another through the last
/// native call, including instance teardown on timeout. Only the caller transfers a
/// successful handle. Unclaimed handles are released outside the callback and the lock.
@safe
internal final class WebGPUBootstrapRequest<Handle: Sendable>: Sendable {
  private struct Response: Sendable {
    let handle: Handle?
    let failure: String?
  }

  private let response = Mutex<Response?>(nil)
  private let release: @Sendable (Handle) -> Void

  init(release: @escaping @Sendable (Handle) -> Void) {
    self.release = release
  }

  func complete(_ handle: Handle?, succeeded: Bool, failure: @autoclosure () -> String) {
    let error = succeeded && handle != nil ? nil : failure()
    response.withLock { $0 = Response(handle: handle, failure: error) }
  }

  var done: Bool { response.withLock { $0 != nil } }
  var failed: Bool { response.withLock { $0?.failure != nil } }

  func take(_ operation: String, onFailure: () -> Void) throws(SerenaGPUError) -> Handle {
    let result = response.withLock { response in
      defer { response = nil }
      return response
    }
    if let result, let handle = result.handle {
      if result.failure == nil { return handle }
      release(handle)
    }
    // AllowProcessEvents confines delivery to native calls on this instance. Releasing the
    // instance can synchronously deliver a callback for an operation that timed out.
    withExtendedLifetime(self, onFailure)
    let reason = result?.failure ?? "callback did not complete"
    throw .hardwareUnavailable("\(operation) failed: \(reason)")
  }

  deinit {
    if let unclaimed = response.withLock({ $0?.handle }) {
      release(unclaimed)
    }
  }
}

extension WebGPUContext {
  internal static func bootstrapHandles(
    procs: WebGPUProvider,
    errorSink: DeviceErrorSink
  ) throws(SerenaGPUError) -> (
    instance: InstanceHandle, adapter: AdapterHandle, device: DeviceHandle, queue: QueueHandle
  ) {
    let instance: InstanceHandle? = withExtendedLifetime(procs) {
      guard let raw = unsafe procs.createInstance(nil) else { return nil }
      return unsafe InstanceHandle(raw)
    }
    guard let instance else {
      throw .hardwareUnavailable("wgpuCreateInstance returned null")
    }
    var adapterRequest = requestAdapter(procs: procs, instance: instance, forceFallback: false)
    if adapterRequest.failed {
      adapterRequest = requestAdapter(procs: procs, instance: instance, forceFallback: true)
    }
    let adapter = try adapterRequest.take("wgpuInstanceRequestAdapter") {
      withExtendedLifetime(procs) { unsafe procs.instanceRelease(instance.opaque) }
    }
    let dualSource = withExtendedLifetime(procs) {
      unsafe procs.adapterHasFeature(adapter.opaque, WGPUFeatureName_DualSourceBlending) != 0
    }
    let deviceRequest = requestDevice(
      procs: procs, instance: instance, adapter: adapter,
      enableDualSource: dualSource, errorSink: errorSink
    )
    let device = try deviceRequest.take("wgpuAdapterRequestDevice") {
      withExtendedLifetime(procs) {
        withExtendedLifetime(errorSink) {
          unsafe procs.adapterRelease(adapter.opaque)
          unsafe procs.instanceRelease(instance.opaque)
        }
      }
    }
    let queue: QueueHandle? = withExtendedLifetime(procs) {
      guard let raw = unsafe procs.deviceGetQueue(device.opaque) else { return nil }
      return unsafe QueueHandle(raw)
    }
    guard let queue else {
      withExtendedLifetime(procs) {
        withExtendedLifetime(errorSink) {
          unsafe procs.deviceRelease(device.opaque)
          unsafe procs.adapterRelease(adapter.opaque)
          unsafe procs.instanceRelease(instance.opaque)
        }
      }
      throw .hardwareUnavailable("wgpuDeviceGetQueue returned null")
    }
    return (instance, adapter, device, queue)
  }

  private static func requestAdapter(
    procs: WebGPUProvider,
    instance: InstanceHandle,
    forceFallback: Bool
  ) -> WebGPUBootstrapRequest<AdapterHandle> {
    let state = WebGPUBootstrapRequest<AdapterHandle> { adapter in
      withExtendedLifetime(procs) { unsafe procs.adapterRelease(adapter.opaque) }
    }
    withExtendedLifetime(procs) {
      let rawBox = unsafe Unmanaged.passRetained(state).toOpaque()
      var options = unsafe WGPURequestAdapterOptions(
        nextInChain: nil,
        featureLevel: WGPUFeatureLevel_Core,
        powerPreference: forceFallback
          ? WGPUPowerPreference_Undefined : WGPUPowerPreference_HighPerformance,
        forceFallbackAdapter: forceFallback ? wgpuTrue : wgpuFalse,
        backendType: WGPUBackendType_Undefined,
        compatibleSurface: nil
      )
      let callbackInfo = unsafe WGPURequestAdapterCallbackInfo(
        nextInChain: nil,
        mode: WGPUCallbackMode_AllowProcessEvents,
        callback: { status, adapter, message, userdata1, _ in
          guard let ptr = unsafe userdata1 else { return }
          let box = unsafe Unmanaged<WebGPUBootstrapRequest<AdapterHandle>>.fromOpaque(ptr)
            .takeRetainedValue()
          let handle = unsafe adapter.map { unsafe AdapterHandle($0) }
          let msg = unsafe WGPUStringBridge.toSwiftString(message)
          box.complete(
            handle, succeeded: status == WGPURequestAdapterStatus_Success,
            failure: msg.isEmpty ? "status=\(status.rawValue)" : msg
          )
        },
        userdata1: rawBox,
        userdata2: nil
      )
      _ = unsafe procs.instanceRequestAdapter(instance.opaque, &options, callbackInfo)
      pollUntilDone(procs: procs, instance: instance, device: nil) {
        state.done
      }
    }
    return state
  }

  private static func makeUncapturedErrorCallback(
    errorSink: DeviceErrorSink
  ) -> WGPUUncapturedErrorCallbackInfo {
    let sinkPtr = unsafe Unmanaged.passUnretained(errorSink).toOpaque()
    return unsafe WGPUUncapturedErrorCallbackInfo(
      nextInChain: nil,
      callback: { _, errorType, message, userdata1, _ in
        guard let ptr = unsafe userdata1 else { return }
        let sink = unsafe Unmanaged<DeviceErrorSink>.fromOpaque(ptr).takeUnretainedValue()
        let text = unsafe WGPUStringBridge.toSwiftString(message)
        sink.append("WGPU uncaptured error (\(errorType.rawValue)): \(text)")
      },
      userdata1: sinkPtr,
      userdata2: nil
    )
  }

  private static func requestDevice(
    procs: WebGPUProvider,
    instance: InstanceHandle,
    adapter: AdapterHandle,
    enableDualSource: Bool,
    errorSink: DeviceErrorSink
  ) -> WebGPUBootstrapRequest<DeviceHandle> {
    let state = WebGPUBootstrapRequest<DeviceHandle> { device in
      withExtendedLifetime((procs, errorSink)) { unsafe procs.deviceRelease(device.opaque) }
    }
    var features: [WGPUFeatureName] = []
    if enableDualSource { features.append(WGPUFeatureName_DualSourceBlending) }

    withExtendedLifetime(procs) {
      withExtendedLifetime(errorSink) {
        let rawBox = unsafe Unmanaged.passRetained(state).toOpaque()
        let callbackInfo = unsafe WGPURequestDeviceCallbackInfo(
          nextInChain: nil,
          mode: WGPUCallbackMode_AllowProcessEvents,
          callback: { status, device, message, userdata1, _ in
            guard let ptr = unsafe userdata1 else { return }
            let box = unsafe Unmanaged<WebGPUBootstrapRequest<DeviceHandle>>.fromOpaque(ptr)
              .takeRetainedValue()
            let handle = unsafe device.map { unsafe DeviceHandle($0) }
            let msg = unsafe WGPUStringBridge.toSwiftString(message)
            box.complete(
              handle, succeeded: status == WGPURequestDeviceStatus_Success,
              failure: msg.isEmpty ? "status=\(status.rawValue)" : msg
            )
          },
          userdata1: rawBox,
          userdata2: nil
        )
        let uncapturedInfo = unsafe makeUncapturedErrorCallback(errorSink: errorSink)
        features.withUnsafeBufferPointer { featBuf in
          unsafe WGPUStringBridge.withStringView("serena.device") { devLabel in
            unsafe WGPUStringBridge.withStringView("serena.queue") { queueLabel in
              var desc = unsafe WGPUDeviceDescriptor(
                nextInChain: nil, label: devLabel, requiredFeatureCount: featBuf.count,
                requiredFeatures: featBuf.baseAddress, requiredLimits: nil,
                defaultQueue: WGPUQueueDescriptor(nextInChain: nil, label: queueLabel),
                deviceLostCallbackInfo: WGPUDeviceLostCallbackInfo(
                  nextInChain: nil, mode: WGPUCallbackMode_AllowSpontaneous,
                  callback: nil, userdata1: nil, userdata2: nil
                ),
                uncapturedErrorCallbackInfo: uncapturedInfo
              )
              _ = unsafe procs.adapterRequestDevice(adapter.opaque, &desc, callbackInfo)
            }
          }
        }
        pollUntilDone(procs: procs, instance: instance, device: nil) {
          state.done
        }
      }
    }
    return state
  }

  internal static func queryAdapterInfo(
    procs: WebGPUProvider,
    adapter: AdapterHandle,
    fallback: String
  ) -> (name: String, isD3D12: Bool) {
    withExtendedLifetime(procs) {
      var info = unsafe WGPUAdapterInfo()
      guard unsafe procs.adapterGetInfo(adapter.opaque, &info) == WGPUStatus_Success else {
        return (fallback, false)
      }
      defer { unsafe procs.adapterInfoFreeMembers(info) }
      let backend = unsafe info.backendType
      let isD3D12 = backend == WGPUBackendType_D3D12
      let deviceName = unsafe WGPUStringBridge.toSwiftString(info.device)
      let desc = unsafe WGPUStringBridge.toSwiftString(info.description)
      let backendLabel = Self.backendTypeName(backend)
      if !deviceName.isEmpty { return ("\(deviceName) (\(backendLabel))", isD3D12) }
      if !desc.isEmpty { return ("\(desc) (\(backendLabel))", isD3D12) }
      return ("\(fallback) (\(backendLabel))", isD3D12)
    }
  }

  private static func backendTypeName(_ backend: WGPUBackendType) -> String {
    switch backend {
    case WGPUBackendType_Metal: return "Metal"
    case WGPUBackendType_Vulkan: return "Vulkan"
    case WGPUBackendType_D3D12: return "D3D12"
    case WGPUBackendType_D3D11: return "D3D11"
    case WGPUBackendType_OpenGL: return "OpenGL"
    case WGPUBackendType_OpenGLES: return "OpenGLES"
    default: return "WebGPU"
    }
  }

  internal static func queryMaxTextureDimension2D(
    procs: WebGPUProvider,
    device: DeviceHandle,
    adapter: AdapterHandle
  ) -> Int {
    withExtendedLifetime(procs) {
      var limits = unsafe WGPULimits()
      if unsafe procs.deviceGetLimits(device.opaque, &limits) == WGPUStatus_Success {
        let dim = unsafe limits.maxTextureDimension2D
        if dim > 0 && dim != UInt32.max { return Int(dim) }
      }
      var adapterLimits = unsafe WGPULimits()
      if unsafe procs.adapterGetLimits(adapter.opaque, &adapterLimits) == WGPUStatus_Success {
        let dim = unsafe adapterLimits.maxTextureDimension2D
        if dim > 0 && dim != UInt32.max { return Int(dim) }
      }
      return 8_192
    }
  }

  internal static func querySupportsTimestampQueries(
    procs: WebGPUProvider,
    adapter: AdapterHandle
  ) -> Bool {
    withExtendedLifetime(procs) {
      unsafe procs.adapterHasFeature(adapter.opaque, WGPUFeatureName_TimestampQuery) != 0
    }
  }
}
