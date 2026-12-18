internal import CWebGPU
internal import SerenaRender
import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

internal struct ErrorScopePayload: Sendable {
  var status: WGPUPopErrorScopeStatus = WGPUPopErrorScopeStatus_Error
  var errorType: WGPUErrorType = WGPUErrorType_NoError
  var message: String = ""
  var done: Bool = false
}

internal struct BufferMapPayload: Sendable {
  var status: WGPUMapAsyncStatus = WGPUMapAsyncStatus_Error
  var message: String = ""
  var done: Bool = false
}

@safe
internal final class CallbackMutexBox<Payload: Sendable>: Sendable {
  private let mutex: Mutex<Payload>

  init(_ initial: Payload) {
    self.mutex = Mutex(initial)
  }

  func update(_ body: (inout Payload) -> Void) {
    mutex.withLock { body(&$0) }
  }

  func snapshot() -> Payload {
    mutex.withLock { $0 }
  }
}

@safe
internal final class DeviceErrorSink: Sendable {
  private let errors = Mutex<[String]>([])

  func append(_ message: String) {
    errors.withLock { $0.append(message) }
  }

  func drain() -> [String] {
    errors.withLock { list in
      guard !list.isEmpty else { return [] }
      var drained: [String] = []
      swap(&drained, &list)
      return drained
    }
  }
}

/// `@safe` owner of live `wgpu-native` Instance, Adapter, Device, and Queue handles.
///
/// Retains `WebGPUProvider` so all WGPU handles are deterministically released before `dlclose`.
@safe
internal final class WebGPUContext: Sendable {
  internal static let maxPollIterations = 5_000

  let procs: WebGPUProvider
  let instance: InstanceHandle
  let adapter: AdapterHandle
  let device: DeviceHandle
  let queue: QueueHandle
  let adapterInfo: WebGPUAdapterInfo
  let isD3D12Backend: Bool
  let maxTextureDimension2D: Int
  let supportsDualSourceBlending: Bool
  let supportsTimestampQueries: Bool
  let errorSink: DeviceErrorSink

  init(provider procs: WebGPUProvider) throws(SerenaGPUError) {
    self.procs = procs
    self.errorSink = DeviceErrorSink()

    if let setLog = procs.setLogLevel {
      withExtendedLifetime(procs) { setLog(WGPULogLevel_Error) }
    }
    let handles = try Self.bootstrapHandles(procs: procs, errorSink: errorSink)
    self.instance = handles.instance
    self.adapter = handles.adapter
    self.device = handles.device
    self.queue = handles.queue

    let queriedAdapter = Self.queryAdapterInfo(
      procs: procs, adapter: handles.adapter,
      fallback: procs.kind == .dawn ? "Google Dawn" : "wgpu-native"
    )
    let maxDim = Self.queryMaxTextureDimension2D(
      procs: procs, device: handles.device, adapter: handles.adapter
    )
    let timestampQueries = Self.querySupportsTimestampQueries(
      procs: procs, adapter: handles.adapter
    )
    self.isD3D12Backend = queriedAdapter.isD3D12
    self.maxTextureDimension2D = maxDim
    self.supportsDualSourceBlending = withExtendedLifetime(procs) {
      unsafe procs.deviceHasFeature(handles.device.opaque, WGPUFeatureName_DualSourceBlending) != 0
    }
    self.supportsTimestampQueries = timestampQueries
    self.adapterInfo = WebGPUAdapterInfo(
      backendKind: procs.kind,
      name: queriedAdapter.name,
      libraryPath: procs.path,
      supportsDualSourceBlending: self.supportsDualSourceBlending,
      supportsUnifiedMemoryDirectWrite: WebGPUDynamicLoader.isUnifiedMemoryHost,
      maxTextureDimension2D: maxDim,
      supportsTimestampQueries: timestampQueries
    )
  }

  deinit {
    withExtendedLifetime(procs) {
      withExtendedLifetime(errorSink) {
        _ = unsafe procs.devicePoll(device.opaque, wgpuTrue, nil)
        unsafe procs.queueRelease(queue.opaque)
        unsafe procs.deviceRelease(device.opaque)
        unsafe procs.adapterRelease(adapter.opaque)
        unsafe procs.instanceRelease(instance.opaque)
      }
    }
  }

  /// Pushes a WebGPU validation error scope onto the active device.
  func pushValidationScope() {
    withExtendedLifetime(procs) {
      unsafe procs.devicePushErrorScope(device.opaque, WGPUErrorFilter_Validation)
    }
  }

  /// Pops the current validation error scope and polls the device until complete.
  func popValidationScope() -> String? {
    let state = CallbackMutexBox(ErrorScopePayload())
    withExtendedLifetime(procs) {
      let rawBox = unsafe Unmanaged.passRetained(state).toOpaque()
      let callbackInfo = unsafe WGPUPopErrorScopeCallbackInfo(
        nextInChain: nil,
        mode: WGPUCallbackMode_AllowSpontaneous,
        callback: { status, errorType, message, userdata1, _ in
          guard let ptr = unsafe userdata1 else { return }
          let box = unsafe Unmanaged<CallbackMutexBox<ErrorScopePayload>>.fromOpaque(ptr)
            .takeRetainedValue()
          let msg = unsafe WGPUStringBridge.toSwiftString(message)
          box.update {
            $0.status = status
            $0.errorType = errorType
            $0.message = msg
            $0.done = true
          }
        },
        userdata1: rawBox,
        userdata2: nil
      )
      _ = unsafe procs.devicePopErrorScope(device.opaque, callbackInfo)
      Self.pollUntilDone(procs: procs, instance: instance, device: device) {
        state.snapshot().done
      }
    }
    let snap = state.snapshot()
    if !snap.done { return "wgpuDevicePopErrorScope callback did not complete" }
    if snap.status != WGPUPopErrorScopeStatus_Success {
      return "wgpuDevicePopErrorScope failed (status=\(snap.status.rawValue)): \(snap.message)"
    }
    if snap.errorType != WGPUErrorType_NoError {
      return snap.message.isEmpty ? "WGPUErrorType(\(snap.errorType.rawValue))" : snap.message
    }
    return nil
  }

  /// Polls the device queue (blocking when `wait == true`).
  @discardableResult
  func poll(wait: Bool) -> Bool {
    withExtendedLifetime(procs) {
      let idle = unsafe procs.devicePoll(device.opaque, wait ? wgpuTrue : wgpuFalse, nil)
      unsafe procs.instanceProcessEvents(instance.opaque)
      return idle != 0
    }
  }

  /// Compiles WGSL through Naga inside a validation scope and throws on any validation error.
  func createShaderModule(
    label: String,
    wgsl: String
  ) throws(SerenaGPUError) -> ShaderModuleHandle {
    pushValidationScope()
    let module: ShaderModuleHandle? = withExtendedLifetime(procs) {
      unsafe WGPUStringBridge.withStringView(wgsl) { codeView in
        unsafe WGPUStringBridge.withStringView(label) { labelView in
          var source = unsafe WGPUShaderSourceWGSL(
            chain: WGPUChainedStruct(next: nil, sType: WGPUSType_ShaderSourceWGSL),
            code: codeView
          )
          return withUnsafeMutablePointer(to: &source) { srcPtr in
            let chainPtr = unsafe UnsafeMutableRawPointer(srcPtr).assumingMemoryBound(
              to: WGPUChainedStruct.self)
            var desc = unsafe WGPUShaderModuleDescriptor(nextInChain: chainPtr, label: labelView)
            guard
              let raw = unsafe procs.deviceCreateShaderModule(device.opaque, &desc)
            else { return nil }
            return unsafe ShaderModuleHandle(raw)
          }
        }
      }
    }
    let validationErr = popValidationScope()
    if let validationErr {
      if let module {
        withExtendedLifetime(procs) { unsafe procs.shaderModuleRelease(module.opaque) }
      }
      throw .shaderCompilationFailed(shader: label, message: validationErr)
    }
    guard let module else {
      throw .shaderCompilationFailed(
        shader: label, message: "wgpuDeviceCreateShaderModule returned null")
    }
    return module
  }

  /// Synchronously maps a `MapRead` staging buffer and copies `size` bytes out before unmapping.
  func readMappedBuffer(_ buffer: BufferHandle, size: Int) throws(SerenaGPUError) -> [UInt8] {
    guard size > 0 else { return [] }
    let state = CallbackMutexBox(BufferMapPayload())
    withExtendedLifetime(procs) {
      let rawBox = unsafe Unmanaged.passRetained(state).toOpaque()
      let callbackInfo = unsafe WGPUBufferMapCallbackInfo(
        nextInChain: nil,
        mode: WGPUCallbackMode_AllowSpontaneous,
        callback: { status, message, userdata1, _ in
          guard let ptr = unsafe userdata1 else { return }
          let box = unsafe Unmanaged<CallbackMutexBox<BufferMapPayload>>.fromOpaque(ptr)
            .takeRetainedValue()
          let msg = unsafe WGPUStringBridge.toSwiftString(message)
          box.update {
            $0.status = status
            $0.message = msg
            $0.done = true
          }
        },
        userdata1: rawBox,
        userdata2: nil
      )
      _ = unsafe procs.bufferMapAsync(buffer.opaque, WGPUMapMode_Read, 0, size, callbackInfo)
      Self.pollUntilDone(procs: procs, instance: instance, device: device) {
        state.snapshot().done
      }
    }
    let snap = state.snapshot()
    guard snap.done else {
      throw .deviceError("wgpuBufferMapAsync callback did not complete")
    }
    guard snap.status == WGPUMapAsyncStatus_Success else {
      throw .deviceError("wgpuBufferMapAsync failed (\(snap.status.rawValue)): \(snap.message)")
    }
    let bytes: [UInt8] = withExtendedLifetime(procs) {
      defer { unsafe procs.bufferUnmap(buffer.opaque) }
      guard let mapped = unsafe procs.bufferGetConstMappedRange(buffer.opaque, 0, size) else {
        return []
      }
      let ptr = unsafe mapped.assumingMemoryBound(to: UInt8.self)
      return unsafe Array(UnsafeBufferPointer(start: ptr, count: size))
    }
    guard bytes.count == size else {
      throw .deviceError("wgpuBufferGetConstMappedRange returned null or short readback")
    }
    return bytes
  }

  internal static func backoffNanoseconds(forAttempt attempt: Int) -> Int {
    if attempt < 8 {
      return 50_000
    }
    if attempt < 24 {
      return 200_000
    }
    return 1_000_000
  }

  internal static func sleepNanoseconds(_ nanoseconds: Int) {
    guard nanoseconds > 0 else { return }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let seconds = nanoseconds / 1_000_000_000
      let remNanos = nanoseconds % 1_000_000_000
      var req = timespec(tv_sec: .init(seconds), tv_nsec: .init(remNanos))
      _ = unsafe nanosleep(&req, nil)
    #elseif os(Windows)
      let ms = (nanoseconds - 1) / 1_000_000 + 1
      Sleep(DWORD(clamping: ms))
    #endif
  }

  @discardableResult
  internal static func pollUntilDone(
    maxIterations: Int = maxPollIterations,
    poll: () -> Void,
    sleep: (Int) -> Void = sleepNanoseconds,
    isDone: () -> Bool
  ) -> Bool {
    guard maxIterations > 0 else { return isDone() }
    for attempt in 0..<maxIterations {
      if isDone() { return true }
      poll()
      if isDone() { return true }
      if attempt + 1 < maxIterations {
        sleep(backoffNanoseconds(forAttempt: attempt))
      }
    }
    return isDone()
  }

  internal static func pollUntilDone(
    procs: WebGPUProvider,
    instance: InstanceHandle,
    device: DeviceHandle?,
    isDone: () -> Bool
  ) {
    _ = pollUntilDone(
      maxIterations: maxPollIterations,
      poll: {
        withExtendedLifetime(procs) {
          if let device {
            _ = unsafe procs.devicePoll(device.opaque, wgpuTrue, nil)
          }
          unsafe procs.instanceProcessEvents(instance.opaque)
        }
      },
      sleep: sleepNanoseconds,
      isDone: isDone
    )
  }
}
