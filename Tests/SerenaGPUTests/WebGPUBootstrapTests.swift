import SerenaRender
import Testing

@testable import SerenaGPU

@Suite("WebGPU bootstrap ownership")
struct WebGPUBootstrapTests {
  @Test("A completed request transfers its handle exactly once")
  func success() throws {
    let log = DeviceErrorSink()
    do {
      let request = WebGPUBootstrapRequest<Int> { log.append("release \($0)") }
      request.complete(7, succeeded: true, failure: "")
      #expect(request.done)
      #expect(!request.failed)
      let handle = try request.take("adapter") { log.append("instance teardown") }
      #expect(handle == 7)
      #expect(!request.done)
    }
    #expect(log.drain().isEmpty)
  }

  @Test("A failed request releases a stale handle before teardown", arguments: [false, true])
  func failure(staleHandle: Bool) {
    let log = DeviceErrorSink()
    do {
      let request = WebGPUBootstrapRequest<Int> { log.append("release \($0)") }
      request.complete(staleHandle ? 7 : nil, succeeded: false, failure: "unavailable")
      #expect(request.done)
      #expect(request.failed)
      #expect(throws: SerenaGPUError.hardwareUnavailable("device failed: unavailable")) {
        try request.take("device") { log.append("instance teardown") }
      }
    }
    let expected = staleHandle ? ["release 7", "instance teardown"] : ["instance teardown"]
    #expect(log.drain() == expected)
  }

  @Test(
    "A timeout drains inline cancellation or late success after instance release returns",
    arguments: [false, true])
  func timeout(lateSuccess: Bool) {
    let log = DeviceErrorSink()
    weak var owner: DeviceErrorSink?
    func makeRequest() -> WebGPUBootstrapRequest<Int> {
      let sink = DeviceErrorSink()
      owner = sink
      return WebGPUBootstrapRequest { handle in
        withExtendedLifetime(sink) { log.append("release \(handle)") }
      }
    }

    do {
      let request = makeRequest()
      let callback = unsafe Unmanaged.passRetained(request)
      #expect(!request.done)
      #expect(!request.failed)
      #expect(
        throws: SerenaGPUError.hardwareUnavailable("device failed: callback did not complete")
      ) {
        try request.take("device") {
          log.append("enter instance release")
          unsafe callback.takeRetainedValue().complete(
            lateSuccess ? 7 : nil, succeeded: lateSuccess, failure: "cancelled")
          #expect(owner != nil)
          log.append("leave instance release")
        }
      }
    }
    var expected = ["enter instance release", "leave instance release"]
    if lateSuccess { expected.append("release 7") }
    #expect(log.drain() == expected)
    #expect(owner == nil)
  }

  @Test("A callback racing its consumer transfers or releases every handle exactly once")
  func consumptionRace() async {
    let log = DeviceErrorSink()
    let handles = 0..<64
    await withTaskGroup(of: Void.self) { tasks in
      for handle in handles {
        let request = WebGPUBootstrapRequest<Int> { log.append(String($0)) }
        tasks.addTask {
          request.complete(handle, succeeded: true, failure: "")
        }
        tasks.addTask {
          if let claimed = try? request.take("adapter", onFailure: {}) {
            log.append(String(claimed))
          }
        }
      }
    }
    #expect(log.drain().sorted() == handles.map(String.init).sorted())
  }
}
