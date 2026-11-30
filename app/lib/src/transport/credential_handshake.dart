part of 'machine_transport_actor.dart';

typedef _SubmittedCredential = ({
  CredentialReply reply,
  RespondCredential decision,
});

/// Attempt-local credential lookups and decisions. IDs are assigned by the UI
/// isolate, while the actor owns the wait and its retirement.
final class _CredentialExchange {
  _CredentialExchange(this.emit);

  final TransportEmitEvent emit;
  int _lookupSeq = 0;
  CredentialRequested? _request;
  Completer<CredentialReply?>? _lookup;
  Completer<RespondCredential?>? _decision;
  CredentialChallenge? challenge;

  Future<CredentialReply?> lookUp({
    required String correlationId,
    required int handshakeId,
    required MachineProfile profile,
    String? retryErrorMessage,
    bool bypassStoredPassphrase = false,
  }) async {
    final request = CredentialRequested(
      correlationId: correlationId,
      handshakeId: handshakeId,
      lookupSeq: ++_lookupSeq,
      profile: profile,
      retryErrorMessage: retryErrorMessage,
      bypassStoredPassphrase: bypassStoredPassphrase,
    );
    final pending = Completer<CredentialReply?>();
    _request = request;
    _lookup = pending;
    emit(request);
    final reply = await pending.future;
    if (reply?.storeError case final error?) throw error;
    return reply;
  }

  void acceptReply(CredentialReply reply) {
    final request = _request;
    if (request == null ||
        request.correlationId != reply.correlationId ||
        request.handshakeId != reply.handshakeId ||
        request.lookupSeq != reply.lookupSeq) {
      return;
    }
    final pending = _lookup;
    _request = null;
    _lookup = null;
    pending?.complete(reply);
  }

  Future<RespondCredential?> prompt(
    CredentialReply reply,
    MachineProfile profile,
    void Function(CredentialChallenge) onPrompt,
  ) {
    final next = CredentialChallenge(
      correlationId: reply.correlationId,
      handshakeId: reply.handshakeId,
      requestId: reply.requestId!,
      kind: profile.authMode == AuthMode.password
          ? CredentialKind.password
          : CredentialKind.keyPassphrase,
      allowRemember: reply.allowRemember,
      keyId: profile.keyId,
      keyName: reply.keyName,
      keyFingerprint: reply.keyFingerprint,
      errorMessage: reply.retryErrorMessage,
    );
    final pending = Completer<RespondCredential?>();
    _decision = pending;
    challenge = next;
    onPrompt(next);
    emit(next);
    return pending.future;
  }

  bool matches(CredentialDecision decision) =>
      challenge?.matches(decision) ?? false;

  void respond(RespondCredential decision) {
    final pending = _decision;
    _decision = null;
    challenge = null;
    pending?.complete(decision);
  }

  void retire({bool keepChallenge = false}) {
    final lookup = _lookup;
    _request = null;
    _lookup = null;
    lookup?.complete(null);

    final decision = _decision;
    _decision = null;
    decision?.complete(null);
    if (!keepChallenge) challenge = null;
  }
}

final class _KeyUnlockFailure implements Exception {
  const _KeyUnlockFailure({this.isWrongStoredPassphrase = false});

  final bool isWrongStoredPassphrase;

  HerdrTransportError get error => HerdrTransportError(
    kind: HerdrTransportErrorKind.keyDecryptFailed,
    message: isWrongStoredPassphrase
        ? 'Saved SSH key passphrase is incorrect. Unlock with a new passphrase.'
        : 'SSH key could not be decrypted. Check the key in the Key Vault.',
    isRetryable: false,
  );
}

Future<({List<SSHKeyPair> identities, _SubmittedCredential? submitted})?>
_unlockKey({
  required Future<CredentialReply?> Function(String? retryError) lookUp,
  required Future<RespondCredential?> Function(CredentialReply) prompt,
  required void Function(CredentialReply) reject,
  required bool Function() isStale,
  String? overridePassphrase,
  bool retryCachedPassphrase = true,
}) async {
  const crypto = SshKeyCryptoService();
  String? retryError;

  while (!isStale()) {
    final reply = await lookUp(retryError);
    if (reply == null || isStale()) return null;

    final pem = reply.privateKeyPem;
    final explicitPassphrase = overridePassphrase?.isNotEmpty ?? false;
    RespondCredential? decision;
    try {
      if (pem == null || crypto.isEncryptedPem(pem) != reply.isEncrypted) {
        throw const _KeyUnlockFailure();
      }
      if (reply.needsPrompt && !explicitPassphrase) {
        decision = await prompt(reply);
        if (decision == null || isStale()) return null;
      }

      // parse runs the KDF and SSHKeyPair.fromPem in its own isolate.
      final parsed = await crypto.parse(
        pem,
        passphrase: explicitPassphrase
            ? overridePassphrase
            : decision?.secret ?? reply.storedPassphrase,
      );
      if (isStale()) return null;

      return (
        identities: [parsed.keyPair],
        submitted: decision == null ? null : (reply: reply, decision: decision),
      );
    } on SshKeyParseException catch (error) {
      if (isStale()) return null;
      // A probe override is independent of the passphrase used by live sessions.
      if (!explicitPassphrase) reject(reply);
      final wrong = error.kind == SshKeyParseErrorKind.wrongPassphrase;
      if (wrong &&
          !explicitPassphrase &&
          !reply.isStoredSecret &&
          (decision != null || retryCachedPassphrase)) {
        retryError = 'Incorrect passphrase — please try again';
        continue;
      }
      throw _KeyUnlockFailure(
        isWrongStoredPassphrase:
            wrong && !explicitPassphrase && reply.isStoredSecret,
      );
    } on _KeyUnlockFailure {
      if (isStale()) return null;
      reject(reply);
      rethrow;
    }
  }
  return null;
}

HerdrTransportError? _classicHandshakeError(AuthMode mode, Object error) {
  if (mode == AuthMode.tailscaleSsh) return null;
  final networkFailure =
      isNetworkSocketError(error) || isDartssh2AuthAbortError(error);
  return HerdrTransportError(
    kind: networkFailure
        ? HerdrTransportErrorKind.networkError
        : HerdrTransportErrorKind.sshError,
    message: networkFailure
        ? 'SSH connection closed before authentication completed.'
        : 'SSH handshake failed.',
    isRetryable: true,
  );
}
