#if os(Windows)
  private import CSerenaDesktopServices
  private import SerenaCore
  package import SerenaHostSPI

  /// Generic credentials persisted for the current Windows user on this machine.
  @safe
  package struct WindowsCredentialStore: SecureCredentialStore {
    private static let notFound: UInt32 = 1168  // ERROR_NOT_FOUND

    package init() {}

    /// WinCred target matching is case insensitive. Hex encoding the exact UTF-8 bytes also
    /// isolates the delimiter from the two identifier components.
    internal static func target(
      service: String, account: String
    ) throws(CredentialStoreError) -> [UInt16] {
      guard isValidIdentifier(service), isValidIdentifier(account),
        service.utf8.count <= 16_384, account.utf8.count <= 16_384
      else { throw .invalidIdentifier }
      let digits = Array("0123456789ABCDEF".utf16)
      var result = Array("Serena:".utf16)
      for component in [service, account] {
        for byte in component.utf8 {
          result.append(digits[Int(byte >> 4)])
          result.append(digits[Int(byte & 15)])
        }
        result.append(58)
      }
      guard result.count <= 32_767 else { throw .invalidIdentifier }
      result.append(0)
      return result
    }

    @concurrent
    package func setSecret(
      _ secret: [UInt8], service: String, account: String
    ) async throws(CredentialStoreError) {
      let target = try Self.target(service: service, account: account)
      guard secret.count <= Int(serena_credential_limit()) else {
        throw .platformFailure("Secret exceeds the Windows Credential Manager size limit")
      }
      let status = target.withUnsafeBufferPointer { name in
        secret.withUnsafeBufferPointer { bytes in
          unsafe serena_credential_write(name.baseAddress, bytes.baseAddress, UInt32(secret.count))
        }
      }
      try Self.check(status)
    }

    @concurrent
    package func getSecret(
      service: String, account: String
    ) async throws(CredentialStoreError) -> [UInt8]? {
      let target = try Self.target(service: service, account: account)
      var size = serena_credential_limit()
      var bytes = [UInt8](repeating: 0, count: Int(size))
      defer { ProcessMetrics.secureZero(&bytes) }
      let status = target.withUnsafeBufferPointer { name in
        bytes.withUnsafeMutableBufferPointer { storage in
          unsafe serena_credential_read(name.baseAddress, storage.baseAddress, &size)
        }
      }
      guard status != Self.notFound else { return nil }
      try Self.check(status)
      return Array(bytes.prefix(Int(size)))
    }

    @concurrent
    package func deleteSecret(
      service: String, account: String
    ) async throws(CredentialStoreError) {
      let target = try Self.target(service: service, account: account)
      let status = target.withUnsafeBufferPointer { name in
        unsafe serena_credential_delete(name.baseAddress)
      }
      if status != Self.notFound { try Self.check(status) }
    }

    private static func check(_ status: UInt32) throws(CredentialStoreError) {
      if status == 0 { return }
      if status == 5 { throw .authenticationFailed }
      throw .platformFailure("Windows Credential Manager error \(status)")
    }
  }
#endif
