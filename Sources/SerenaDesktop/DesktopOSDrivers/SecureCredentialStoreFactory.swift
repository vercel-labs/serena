public import SerenaHostSPI

#if os(macOS)
  private import SerenaMacShell
#elseif os(Windows) || os(Linux)
  private import SerenaDesktopServices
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
