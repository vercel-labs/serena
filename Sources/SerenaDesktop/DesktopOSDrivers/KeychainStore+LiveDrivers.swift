private import SerenaCore
public import SerenaHostSPI

#if canImport(Subprocess)
  private import Subprocess
#endif

#if os(Windows)
  private import SerenaHost
#endif

#if os(macOS)
  internal import SerenaMacShell
#endif

/// Factory creating the default platform-appropriate `SecureCredentialStore`.
public enum SecureCredentialStoreFactory {
  public static func makeDefault(
    policy: CredentialStorePolicy = .init()
  ) -> any SecureCredentialStore {
    #if os(macOS)
      return MacKeychainStore(
        accessibility: policy.accessibility, allowUserInteraction: policy.allowUserInteraction,
        useDataProtectionKeychain: policy.useDataProtectionKeychain
      )
    #elseif os(Windows)
      return WindowsCredentialStore()
    #elseif os(Linux)
      return LinuxSecretStore()
    #else
      return UnsupportedCredentialStore()
    #endif
  }
}

/// Linux Secret Service credential store backed by `Subprocess` invoking `secret-tool`, streaming
/// secrets exclusively via stdin so credentials never appear in argv / `/proc/<pid>/cmdline`.
package final class LinuxSecretStore: SecureCredentialStore, Sendable {
  package static let maxSecretBytes: Int = 1_048_576

  package init() {}

  package static func buildStoreArguments(service: String, account: String) -> [String] {
    ["store", "--label=\(service):\(account)", "--", "service", service, "account", account]
  }

  package static func buildLookupArguments(service: String, account: String) -> [String] {
    ["lookup", "--", "service", service, "account", account]
  }

  package static func buildClearArguments(service: String, account: String) -> [String] {
    ["clear", "--", "service", service, "account", account]
  }

  package func setSecret(
    _ secret: [UInt8],
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    guard secret.count <= Self.maxSecretBytes else {
      throw .platformFailure("Secret exceeds 1 MiB size cap")
    }
    #if canImport(Subprocess)
      let args = Self.buildStoreArguments(service: service, account: account)
      do {
        let result = try await Subprocess.run(
          Executable.name("secret-tool"),
          arguments: Arguments(args),
          input: .inputWriter,
          output: .discarded,
          error: .string(limit: 16_384)
        ) { execution in
          if !secret.isEmpty {
            _ = try await execution.standardInputWriter.write(secret)
          }
          try? await execution.standardInputWriter.finish()
        }
        guard result.terminationStatus.isSuccess else {
          throw CredentialStoreError.platformFailure(result.standardError.trimmingASCIIWhitespace())
        }
      } catch let err as CredentialStoreError {
        throw err
      } catch {
        throw .unavailable("secret-tool unavailable: \(error)")
      }
    #else
      throw .unavailable("secret-tool unavailable on this platform")
    #endif
  }

  package func getSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) -> [UInt8]? {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    #if canImport(Subprocess)
      let args = Self.buildLookupArguments(service: service, account: account)
      do {
        let result = try await Subprocess.run(
          Executable.name("secret-tool"),
          arguments: Arguments(args),
          output: .bytes(limit: Self.maxSecretBytes),
          error: .string(limit: 16_384)
        )
        guard result.terminationStatus.isSuccess else {
          return nil
        }
        return Array(result.standardOutput)
      } catch {
        throw .unavailable("secret-tool unavailable: \(error)")
      }
    #else
      throw .unavailable("secret-tool unavailable on this platform")
    #endif
  }

  package func deleteSecret(
    service: String,
    account: String
  ) async throws(CredentialStoreError) {
    guard Self.isValidIdentifier(service) && Self.isValidIdentifier(account) else {
      throw .invalidIdentifier
    }
    #if canImport(Subprocess)
      let args = Self.buildClearArguments(service: service, account: account)
      do {
        let result = try await Subprocess.run(
          Executable.name("secret-tool"),
          arguments: Arguments(args),
          output: .discarded,
          error: .string(limit: 16_384)
        )
        guard result.terminationStatus.isSuccess else {
          throw CredentialStoreError.platformFailure(result.standardError.trimmingASCIIWhitespace())
        }
      } catch let err as CredentialStoreError {
        throw err
      } catch {
        throw .unavailable("secret-tool unavailable: \(error)")
      }
    #else
      throw .unavailable("secret-tool unavailable on this platform")
    #endif
  }
}
