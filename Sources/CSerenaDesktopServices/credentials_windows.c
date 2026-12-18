#if defined(_WIN32)
#include "include/desktop_services.h"
#include <windows.h>
#include <wincred.h>

uint32_t serena_credential_limit(void) {
  return CRED_MAX_CREDENTIAL_BLOB_SIZE;
}

uint32_t serena_credential_read(const uint16_t *target, uint8_t *bytes, uint32_t *size) {
  if (!target || !bytes || !size) return ERROR_INVALID_PARAMETER;
  PCREDENTIALW item = NULL;
  if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &item)) return GetLastError();
  DWORD status = ERROR_SUCCESS;
  if (!item || item->CredentialBlobSize > *size ||
      (item->CredentialBlobSize && !item->CredentialBlob)) {
    status = ERROR_INVALID_DATA;
  } else {
    *size = item->CredentialBlobSize;
    if (*size) memcpy(bytes, item->CredentialBlob, *size);
  }
  if (item) {
    if (item->CredentialBlob) SecureZeroMemory(item->CredentialBlob, item->CredentialBlobSize);
    CredFree(item);
  }
  return status;
}

uint32_t serena_credential_write(const uint16_t *target, const uint8_t *bytes, uint32_t size) {
  if (!target || size > CRED_MAX_CREDENTIAL_BLOB_SIZE || (size && !bytes)) {
    return ERROR_INVALID_PARAMETER;
  }
  CREDENTIALW item = {0};
  item.Type = CRED_TYPE_GENERIC;
  item.TargetName = (LPWSTR)target;
  item.Persist = CRED_PERSIST_LOCAL_MACHINE;
  item.CredentialBlob = (LPBYTE)bytes;
  item.CredentialBlobSize = size;
  return CredWriteW(&item, 0) ? ERROR_SUCCESS : GetLastError();
}

uint32_t serena_credential_delete(const uint16_t *target) {
  if (!target) return ERROR_INVALID_PARAMETER;
  return CredDeleteW(target, CRED_TYPE_GENERIC, 0) ? ERROR_SUCCESS : GetLastError();
}
#endif
