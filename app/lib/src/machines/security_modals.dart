/// Non-dismissible TOFU, Tailscale SSH Check Mode, and confirmation modals
/// per `SSH.md` §5, §6, and §7.3.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'machine_formatting.dart';
import 'machine_shell_controller.dart';

/// Shows a non-dismissible confirmation dialog returning `true` iff confirmed.
Future<bool> showHerdrConfirmModal({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
  HerdrTone? badgeTone,
  String? badgeLabel,
  String? secondaryDetail,
  bool isDanger = true,
}) async {
  final result = await HerdrModalDialog.show<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      final tokens = ctx.herdrTheme;
      return HerdrModalDialog(
        title: title,
        badgeTone: badgeTone,
        badgeLabel: badgeLabel,
        dismissible: false,
        actions: [
          HerdrSecondaryButton(
            label: cancelLabel,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          if (isDanger)
            HerdrDangerButton(
              label: confirmLabel,
              onPressed: () => Navigator.of(ctx).pop(true),
            )
          else
            HerdrPrimaryButton(
              label: confirmLabel,
              onPressed: () => Navigator.of(ctx).pop(true),
            ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              style: TextStyle(color: tokens.muted, fontSize: 13, height: 1.45),
            ),
            if (secondaryDetail != null) ...[
              const SizedBox(height: HerdrSpacing.space10),
              Text(
                secondaryDetail,
                style: tokens.monoBody.copyWith(color: tokens.muted),
              ),
            ],
          ],
        ),
      );
    },
  );
  return result ?? false;
}

/// Shows `FORGET-KEY-CONFIRM` listing any saved profiles sharing [hostPortKey].
Future<bool> showForgetKeyConfirmModal({
  required BuildContext context,
  required String hostPortKey,
  required List<MachineProfile> affectedProfiles,
}) {
  final affectedNames = affectedProfiles.map((m) => m.name).join(', ');
  return showHerdrConfirmModal(
    context: context,
    title: 'Forget Host Key for "$hostPortKey"?',
    message:
        'This removes the pinned SHA-256 host key and immediately disconnects all active sessions on this host until you manually reconnect and re-verify TOFU.',
    secondaryDetail: affectedProfiles.isEmpty
        ? null
        : 'Affected saved profiles: $affectedNames',
    confirmLabel: 'Forget & Disconnect',
  );
}

/// Opens the reactive non-dismissible security/auth modal for a saved [machine].
Future<void> showMachineSecurityModal({
  required BuildContext context,
  required MachineShellController controller,
  required MachineProfile machine,
  required bool openedFromMismatchError,
}) {
  return HerdrModalDialog.show<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _MachineSecurityModalDialog(
      controller: controller,
      machine: machine,
      openedFromMismatchError: openedFromMismatchError,
    ),
  );
}

/// Opens a non-dismissible TOFU modal for an in-flight `TestConnection` probe.
Future<void> showProbeTofuModal({
  required BuildContext context,
  required MachineShellController controller,
  required MachineProfile candidateProfile,
  required HostKeyChallenge challenge,
  required Future<TestConnectionResult> probeFuture,
}) {
  final affected = controller.profilesSharingHostPortKey(
    challenge.hostPortKey,
    excludeMachineId: candidateProfile.id,
  );
  return HerdrModalDialog.show<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _ProbeTofuDialog(
      controller: controller,
      machineName: candidateProfile.name,
      challenge: challenge,
      affectedProfiles: affected,
      probeFuture: probeFuture,
    ),
  );
}

/// Opens a non-dismissible `AUTH-CHECK` / `AUTH-CHECK-VERIFYING` modal for an
/// in-flight `TestConnection` probe.
Future<void> showProbeAuthCheckModal({
  required BuildContext context,
  required MachineShellController controller,
  required String host,
  required AuthCheckRequired initialChallenge,
  required Future<TestConnectionResult> probeFuture,
  required VoidCallback onCancelProbe,
}) {
  return HerdrModalDialog.show<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _ProbeAuthCheckDialog(
      controller: controller,
      host: host,
      initialChallenge: initialChallenge,
      probeFuture: probeFuture,
      onCancelProbe: onCancelProbe,
    ),
  );
}

class _MachineSecurityModalDialog extends StatefulWidget {
  const _MachineSecurityModalDialog({
    required this.controller,
    required this.machine,
    required this.openedFromMismatchError,
  });

  final MachineShellController controller;
  final MachineProfile machine;
  final bool openedFromMismatchError;

  @override
  State<_MachineSecurityModalDialog> createState() =>
      _MachineSecurityModalDialogState();
}

class _MachineSecurityModalDialogState
    extends State<_MachineSecurityModalDialog> {
  bool _busy = false;
  bool _popped = false;
  bool _copiedUrl = false;
  bool _wasInAuthCheck = false;
  bool _userCancelledAuthCheck = false;
  int? _lastAuthHandshakeId;
  String? _launchError;
  String? _lastAuthUrl;

  @override
  void initState() {
    super.initState();
    final initialState = widget.controller.stateFor(widget.machine.id);
    if (initialState.phase == ConnectionPhase.awaitingAuthCheck &&
        initialState.authCheck != null) {
      _wasInAuthCheck = true;
      _lastAuthHandshakeId = initialState.authCheck!.handshakeId;
      _lastAuthUrl = initialState.authCheck!.authUrl;
    }
    widget.controller.addListener(_onStateUpdated);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateUpdated);
    super.dispose();
  }

  void _onStateUpdated() {
    if (!mounted || _popped) return;
    final state = widget.controller.stateFor(widget.machine.id);

    if (state.phase == ConnectionPhase.awaitingAuthCheck &&
        state.authCheck != null) {
      _wasInAuthCheck = true;
      _lastAuthHandshakeId = state.authCheck!.handshakeId;
      if (_lastAuthUrl != state.authCheck!.authUrl) {
        _lastAuthUrl = state.authCheck!.authUrl;
        _launchError = null;
        _copiedUrl = false;
      }
      setState(() {});
      return;
    }

    // §7.3: if held socket dropped and ResumeAuthCheck initiated a fresh
    // handshake (`connecting`), keep modal open in AUTH-CHECK-VERIFYING until
    // a new AuthCheckRequired arrives or connection resolves/errors.
    if (_wasInAuthCheck &&
        !_userCancelledAuthCheck &&
        state.phase == ConnectionPhase.connecting) {
      setState(() {});
      return;
    }

    if (state.phase == ConnectionPhase.awaitingHostKey &&
        state.hostKeyChallenge != null) {
      _wasInAuthCheck = false;
      setState(() {});
      return;
    }

    if (widget.openedFromMismatchError &&
        state.phase == ConnectionPhase.error &&
        state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch &&
        state.mismatchDetails != null) {
      setState(() {});
      return;
    }

    // Resolved (connected, disconnected, or terminal error): close back to caller.
    _popSafely();
  }

  void _popSafely() {
    if (_popped || !mounted) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  Future<void> _handleTofuDecision({
    required int handshakeId,
    required bool trust,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.controller.respondToHostKeyChallenge(
        correlationId: widget.machine.id,
        handshakeId: handshakeId,
        trust: trust,
        keepFocus: trust,
      );
    } finally {
      _popSafely();
    }
  }

  Future<void> _openInBrowser(String authUrl) async {
    final launched = await widget.controller.launchAuthUrl(authUrl);
    if (!mounted) return;
    setState(() {
      _launchError = launched
          ? null
          : 'Could not open browser automatically. Tap Copy URL and open it manually.';
    });
  }

  Future<void> _copyUrl(String authUrl) async {
    await Clipboard.setData(ClipboardData(text: authUrl));
    if (!mounted) return;
    setState(() {
      _copiedUrl = true;
      _launchError = null;
    });
  }

  void _cancelAuthCheck(int handshakeId) {
    _userCancelledAuthCheck = true;
    widget.controller.cancelAuthCheck(
      correlationId: widget.machine.id,
      handshakeId: handshakeId,
    );
    _popSafely();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.stateFor(widget.machine.id);
    if (state.phase == ConnectionPhase.awaitingHostKey &&
        state.hostKeyChallenge != null) {
      final challenge = state.hostKeyChallenge!;
      if (!challenge.isMismatch) {
        return _TofuFirstUseModalView(
          machineName: widget.machine.name,
          hostPortKey: challenge.hostPortKey,
          keyType: challenge.keyType,
          fingerprintSha256: challenge.fingerprintSha256,
          busy: _busy,
          onCancel: () => _handleTofuDecision(
            handshakeId: challenge.handshakeId,
            trust: false,
          ),
          onTrust: () => _handleTofuDecision(
            handshakeId: challenge.handshakeId,
            trust: true,
          ),
        );
      }

      final affected = widget.controller.profilesSharingHostPortKey(
        challenge.hostPortKey,
        excludeMachineId: widget.machine.id,
      );
      return _TofuMismatchModalView(
        hostPortKey: challenge.hostPortKey,
        previousKeyType: challenge.previousPin?.keyType,
        previousFingerprintSha256: challenge.previousPin?.fingerprintSha256,
        previousTrustedAt: challenge.previousPin?.trustedAt,
        presentedKeyType: challenge.keyType,
        presentedFingerprintSha256: challenge.fingerprintSha256,
        affectedProfiles: affected,
        busy: _busy,
        onCancel: () => _handleTofuDecision(
          handshakeId: challenge.handshakeId,
          trust: false,
        ),
        onReplace: () => _handleTofuDecision(
          handshakeId: challenge.handshakeId,
          trust: true,
        ),
      );
    }

    if (state.phase == ConnectionPhase.error &&
        state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch &&
        state.mismatchDetails != null) {
      final md = state.mismatchDetails!;
      final hostPortKey = md.hostPortKey ?? widget.machine.hostPortKey;
      final affected = widget.controller.profilesSharingHostPortKey(
        hostPortKey,
        excludeMachineId: widget.machine.id,
      );
      final handshakeId =
          widget.controller.lastMismatchHandshakeIdFor(widget.machine.id) ?? 0;
      return _TofuMismatchModalView(
        hostPortKey: hostPortKey,
        previousKeyType: md.previousKeyType,
        previousFingerprintSha256: md.previousFingerprintSha256,
        previousTrustedAt: md.previousTrustedAt,
        presentedKeyType: md.keyType,
        presentedFingerprintSha256: md.fingerprintSha256,
        affectedProfiles: affected,
        busy: _busy,
        onCancel: _popSafely,
        onReplace: () =>
            _handleTofuDecision(handshakeId: handshakeId, trust: true),
      );
    }

    if (_wasInAuthCheck &&
        !_userCancelledAuthCheck &&
        state.phase == ConnectionPhase.connecting) {
      final hsId = _lastAuthHandshakeId ?? 0;
      return _AuthCheckVerifyingModalView(
        subStage: state.subStage ?? ConnectionSubStage.sshHandshake,
        onCancel: () => _cancelAuthCheck(hsId),
      );
    }

    if (state.phase == ConnectionPhase.awaitingAuthCheck &&
        state.authCheck != null) {
      final authCheck = state.authCheck!;
      if (state.subStage != null) {
        return _AuthCheckVerifyingModalView(
          subStage: state.subStage!,
          onCancel: () => _cancelAuthCheck(authCheck.handshakeId),
        );
      }
      return _AuthCheckModalView(
        host: widget.machine.host,
        authUrl: authCheck.authUrl,
        stillPendingHint: authCheck.stillPendingHint,
        launchError: _launchError,
        copiedUrl: _copiedUrl,
        onOpenInBrowser: () => _openInBrowser(authCheck.authUrl),
        onCopyUrl: () => _copyUrl(authCheck.authUrl),
        onAuthenticated: () => widget.controller.resumeAuthCheck(
          correlationId: widget.machine.id,
          handshakeId: authCheck.handshakeId,
        ),
        onCancel: () => _cancelAuthCheck(authCheck.handshakeId),
      );
    }

    return const HerdrModalDialog(
      title: 'Updating connection…',
      dismissible: false,
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

class _ProbeTofuDialog extends StatefulWidget {
  const _ProbeTofuDialog({
    required this.controller,
    required this.machineName,
    required this.challenge,
    required this.affectedProfiles,
    required this.probeFuture,
  });

  final MachineShellController controller;
  final String machineName;
  final HostKeyChallenge challenge;
  final List<MachineProfile> affectedProfiles;
  final Future<TestConnectionResult> probeFuture;

  @override
  State<_ProbeTofuDialog> createState() => _ProbeTofuDialogState();
}

class _ProbeTofuDialogState extends State<_ProbeTofuDialog> {
  bool _busy = false;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.probeFuture.then<void>(
        (_) {
          if (mounted && !_popped) _popSafely();
        },
        onError: (Object _, StackTrace _) {
          if (mounted && !_popped) _popSafely();
        },
      ),
    );
  }

  void _popSafely() {
    if (_popped || !mounted) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  Future<void> _respond(bool trust) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.controller.transportPool.respondToHostKeyChallenge(
        correlationId: widget.challenge.correlationId,
        handshakeId: widget.challenge.handshakeId,
        trust: trust,
      );
    } finally {
      _popSafely();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.challenge;
    if (!c.isMismatch) {
      return _TofuFirstUseModalView(
        machineName: widget.machineName,
        hostPortKey: c.hostPortKey,
        keyType: c.keyType,
        fingerprintSha256: c.fingerprintSha256,
        busy: _busy,
        onCancel: () => _respond(false),
        onTrust: () => _respond(true),
      );
    }
    return _TofuMismatchModalView(
      hostPortKey: c.hostPortKey,
      previousKeyType: c.previousPin?.keyType,
      previousFingerprintSha256: c.previousPin?.fingerprintSha256,
      previousTrustedAt: c.previousPin?.trustedAt,
      presentedKeyType: c.keyType,
      presentedFingerprintSha256: c.fingerprintSha256,
      affectedProfiles: widget.affectedProfiles,
      busy: _busy,
      onCancel: () => _respond(false),
      onReplace: () => _respond(true),
    );
  }
}

class _ProbeAuthCheckDialog extends StatefulWidget {
  const _ProbeAuthCheckDialog({
    required this.controller,
    required this.host,
    required this.initialChallenge,
    required this.probeFuture,
    required this.onCancelProbe,
  });

  final MachineShellController controller;
  final String host;
  final AuthCheckRequired initialChallenge;
  final Future<TestConnectionResult> probeFuture;
  final VoidCallback onCancelProbe;

  @override
  State<_ProbeAuthCheckDialog> createState() => _ProbeAuthCheckDialogState();
}

class _ProbeAuthCheckDialogState extends State<_ProbeAuthCheckDialog> {
  late AuthCheckRequired _currentChallenge = widget.initialChallenge;
  StreamSubscription<AuthCheckRequired>? _sub;
  StreamSubscription<TestConnectionSubStageChanged>? _subStageSub;
  bool _verifying = false;
  ConnectionSubStage _verifyingSubStage = ConnectionSubStage.sshHandshake;
  bool _copiedUrl = false;
  String? _launchError;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    _sub = widget.controller.transportPool.authCheckChallenges.listen((event) {
      if (!mounted || _popped) return;
      if (event.correlationId == widget.initialChallenge.correlationId &&
          event.handshakeId == widget.initialChallenge.handshakeId) {
        setState(() {
          _currentChallenge = event;
          _verifying = false;
        });
      }
    });
    _subStageSub = widget.controller.transportPool.probeSubStages.listen((
      event,
    ) {
      if (!mounted || _popped) return;
      if (event.probeId == widget.initialChallenge.correlationId &&
          event.handshakeId == widget.initialChallenge.handshakeId) {
        setState(() {
          _verifying = true;
          _verifyingSubStage = event.subStage;
        });
      }
    });
    unawaited(
      widget.probeFuture.then<void>(
        (_) {
          if (mounted && !_popped) _popSafely();
        },
        onError: (Object _, StackTrace _) {
          if (mounted && !_popped) _popSafely();
        },
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    unawaited(_subStageSub?.cancel());
    super.dispose();
  }

  void _popSafely() {
    if (_popped || !mounted) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  Future<void> _openInBrowser() async {
    final launched = await widget.controller.launchAuthUrl(
      _currentChallenge.authUrl,
    );
    if (!mounted) return;
    setState(() {
      _launchError = launched
          ? null
          : 'Could not open browser automatically. Tap Copy URL and open it manually.';
    });
  }

  Future<void> _copyUrl() async {
    await Clipboard.setData(ClipboardData(text: _currentChallenge.authUrl));
    if (!mounted) return;
    setState(() {
      _copiedUrl = true;
      _launchError = null;
    });
  }

  void _onAuthenticated() {
    setState(() {
      _verifying = true;
    });
    widget.controller.resumeAuthCheck(
      correlationId: _currentChallenge.correlationId,
      handshakeId: _currentChallenge.handshakeId,
    );
  }

  void _onCancel() {
    widget.controller.cancelAuthCheck(
      correlationId: _currentChallenge.correlationId,
      handshakeId: _currentChallenge.handshakeId,
    );
    widget.onCancelProbe();
    _popSafely();
  }

  @override
  Widget build(BuildContext context) {
    if (_verifying) {
      return _AuthCheckVerifyingModalView(
        subStage: _verifyingSubStage,
        onCancel: _onCancel,
      );
    }
    return _AuthCheckModalView(
      host: widget.host,
      authUrl: _currentChallenge.authUrl,
      stillPendingHint: _currentChallenge.stillPendingHint,
      launchError: _launchError,
      copiedUrl: _copiedUrl,
      onOpenInBrowser: _openInBrowser,
      onCopyUrl: _copyUrl,
      onAuthenticated: _onAuthenticated,
      onCancel: _onCancel,
    );
  }
}

class _TofuFirstUseModalView extends StatelessWidget {
  const _TofuFirstUseModalView({
    required this.machineName,
    required this.hostPortKey,
    required this.keyType,
    required this.fingerprintSha256,
    required this.busy,
    required this.onCancel,
    required this.onTrust,
  });

  final String machineName;
  final String hostPortKey;
  final String keyType;
  final String fingerprintSha256;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onTrust;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return HerdrModalDialog(
      badgeTone: HerdrTone.warn,
      badgeLabel: 'New SSH Host Key',
      title: 'Trust "$machineName"?',
      dismissible: false,
      actions: [
        HerdrSecondaryButton(
          label: 'Cancel',
          onPressed: busy ? null : onCancel,
        ),
        HerdrPrimaryButton(
          label: 'Trust & Connect',
          onPressed: busy ? null : onTrust,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'First connection to $hostPortKey. Verify that this fingerprint matches the host before trusting it.',
            style: TextStyle(color: tokens.muted, fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: HerdrSpacing.space12),
          HerdrKeyValueList(
            rows: [
              HerdrKeyValueRow(
                label: 'Key type',
                value: keyType,
                monospaceValue: true,
              ),
            ],
          ),
          const SizedBox(height: HerdrSpacing.space10),
          HerdrMonoBox(text: fingerprintSha256),
        ],
      ),
    );
  }
}

class _TofuMismatchModalView extends StatelessWidget {
  const _TofuMismatchModalView({
    required this.hostPortKey,
    required this.previousKeyType,
    required this.previousFingerprintSha256,
    required this.previousTrustedAt,
    required this.presentedKeyType,
    required this.presentedFingerprintSha256,
    required this.affectedProfiles,
    required this.busy,
    required this.onCancel,
    required this.onReplace,
  });

  final String hostPortKey;
  final String? previousKeyType;
  final String? previousFingerprintSha256;
  final DateTime? previousTrustedAt;
  final String presentedKeyType;
  final String presentedFingerprintSha256;
  final List<MachineProfile> affectedProfiles;
  final bool busy;
  final VoidCallback onCancel;
  final VoidCallback onReplace;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final prevLabel = previousTrustedAt == null
        ? 'Previously trusted'
        : 'Previously trusted (${formatUtcDate(previousTrustedAt!)})';
    final prevValue =
        '${previousKeyType ?? 'unknown'} • ${previousFingerprintSha256 ?? 'unavailable'}';
    final presentedValue = '$presentedKeyType • $presentedFingerprintSha256';
    final affectedNames = affectedProfiles.map((m) => m.name).join(', ');

    return HerdrModalDialog(
      badgeTone: HerdrTone.danger,
      badgeLabel: 'Security Warning • Key Changed',
      title: 'Remote Host Key Changed!',
      dismissible: false,
      actions: [
        HerdrPrimaryButton(
          label: 'Cancel (Keep Existing Pin)',
          onPressed: busy ? null : onCancel,
        ),
        HerdrDangerOutlineButton(
          label: 'Replace & Trust New Key',
          onPressed: busy ? null : onReplace,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'The SSH host key presented by $hostPortKey does not match the pinned key. Connection aborted to protect against tampering.',
            style: TextStyle(color: tokens.muted, fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: HerdrSpacing.space12),
          Text(prevLabel, style: TextStyle(color: tokens.muted, fontSize: 12)),
          const SizedBox(height: HerdrSpacing.space4),
          HerdrMonoBox(text: prevValue),
          const SizedBox(height: HerdrSpacing.space10),
          Text(
            'Presented now',
            style: TextStyle(color: tokens.muted, fontSize: 12),
          ),
          const SizedBox(height: HerdrSpacing.space4),
          HerdrMonoBox(
            text: presentedValue,
            style: tokens.monoBox.copyWith(color: tokens.danger),
          ),
          if (affectedProfiles.isNotEmpty) ...[
            const SizedBox(height: HerdrSpacing.space10),
            Text(
              'Also affects saved profiles: $affectedNames',
              style: tokens.monoBody.copyWith(color: tokens.warn),
            ),
          ],
        ],
      ),
    );
  }
}

class _AuthCheckModalView extends StatelessWidget {
  const _AuthCheckModalView({
    required this.host,
    required this.authUrl,
    required this.stillPendingHint,
    required this.launchError,
    required this.copiedUrl,
    required this.onOpenInBrowser,
    required this.onCopyUrl,
    required this.onAuthenticated,
    required this.onCancel,
  });

  final String host;
  final String authUrl;
  final bool stillPendingHint;
  final String? launchError;
  final bool copiedUrl;
  final VoidCallback onOpenInBrowser;
  final VoidCallback onCopyUrl;
  final VoidCallback onAuthenticated;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return HerdrModalDialog(
      badgeTone: HerdrTone.warn,
      badgeLabel: 'Tailscale SSH Check Mode',
      title: 'Tailnet Re-authentication Required',
      dismissible: false,
      actions: [
        HerdrPrimaryButton(
          label: 'Open in Browser',
          onPressed: onOpenInBrowser,
        ),
        HerdrSecondaryButton(
          label: 'Copy URL',
          onPressed: onCopyUrl,
        ),
        HerdrPrimaryButton(
          label: "I've Authenticated",
          onPressed: onAuthenticated,
        ),
        HerdrSecondaryButton(
          label: 'Cancel',
          onPressed: onCancel,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Your Tailscale ACL requires interactive verification before opening SSH to $host. The pending SSH handshake stays open while you approve in the browser.',
            style: TextStyle(color: tokens.muted, fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: HerdrSpacing.space12),
          HerdrMonoBox(text: authUrl),
          if (stillPendingHint) ...[
            const SizedBox(height: HerdrSpacing.space10),
            const HerdrBanner(
              tone: HerdrTone.warn,
              title: 'Still awaiting Tailscale approval in browser',
              message:
                  'Complete verification in your browser, then tap I\'ve Authenticated.',
            ),
          ],
          if (launchError != null) ...[
            const SizedBox(height: HerdrSpacing.space10),
            HerdrBanner(
              tone: HerdrTone.danger,
              title: 'Unable to open browser',
              message: launchError,
            ),
          ],
          if (copiedUrl) ...[
            const SizedBox(height: HerdrSpacing.space10),
            const HerdrBanner(
              tone: HerdrTone.ok,
              title: 'Verification URL copied to clipboard',
            ),
          ],
        ],
      ),
    );
  }
}

class _AuthCheckVerifyingModalView extends StatelessWidget {
  const _AuthCheckVerifyingModalView({
    required this.subStage,
    required this.onCancel,
  });

  final ConnectionSubStage subStage;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final handshakeText = switch (subStage) {
      ConnectionSubStage.sshHandshake => 'Checking…',
      ConnectionSubStage.protocolPing ||
      ConnectionSubStage.eventSubscription => 'Resumed',
    };
    final pingText = switch (subStage) {
      ConnectionSubStage.sshHandshake => 'Pending…',
      ConnectionSubStage.protocolPing => 'Checking…',
      ConnectionSubStage.eventSubscription => 'Verified',
    };
    final streamText = switch (subStage) {
      ConnectionSubStage.sshHandshake ||
      ConnectionSubStage.protocolPing => 'Pending…',
      ConnectionSubStage.eventSubscription => 'Subscribing…',
    };

    return HerdrModalDialog(
      badgeTone: HerdrTone.warn,
      badgeLabel: 'Verifying Connection',
      title: 'Completing Tailscale SSH Check…',
      dismissible: false,
      actions: [
        HerdrSecondaryButton(
          label: 'Cancel',
          onPressed: onCancel,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Waiting for Tailscale approval, Protocol 22 ping, and Channel 2 subscription_started before marking host connected.',
            style: TextStyle(color: tokens.muted, fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: HerdrSpacing.space12),
          HerdrKeyValueList(
            rows: [
              HerdrKeyValueRow(label: 'SSH Handshake', value: handshakeText),
              HerdrKeyValueRow(label: 'Protocol 22', value: pingText),
              HerdrKeyValueRow(label: 'Event Stream', value: streamText),
            ],
          ),
          const SizedBox(height: HerdrSpacing.space12),
          const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}
