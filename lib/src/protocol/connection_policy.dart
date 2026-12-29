const int maxReconnectAttempts = 5;
const int joinWaitExpiredCloseCode = 4002;

const String unsupportedClientTypeReason = 'unsupported_client_type';
const String unsupportedClientTypeMessage = 'Unsupported client type.';

// Version and capability failures arrive with fatal: false, so the close reason decides.
const Set<String> updateRequiredCloseReasons = {
  'update_required',
  'required_capabilities_missing',
  'invalid_session_info',
  'session_info_mismatch',
  'invalid_capabilities',
  'Opus microphone audio required',
};

const Set<String> updateRequiredMessages = {
  'This client targets an incompatible server release. Update required.',
  'This client must support the current Opus audio protocol.',
  'Client session information is incomplete.',
  'Session information does not match the join request.',
  'Invalid capabilities payload.',
};

const Set<int> noReconnectCloseCodes = {
  4001,
  joinWaitExpiredCloseCode,
  4003,
  4004,
  4005,
  4006,
  4007,
  4008,
};

bool shouldReconnect({
  required int? closeCode,
  required int attempts,
  bool manualClose = false,
  bool fatalError = false,
}) {
  if (manualClose || fatalError || attempts >= maxReconnectAttempts) {
    return false;
  }
  if (closeCode != null && noReconnectCloseCodes.contains(closeCode)) {
    return false;
  }
  return true;
}
