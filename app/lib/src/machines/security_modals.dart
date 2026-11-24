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

/// Opens a unified, non-dismissible security/auth modal for an in-flight
/// `TestConnection` probe (handling TOFU, `AUTH-CHECK`, and
/// `AUTH-CHECK-VERIFYING` transitions in place without stacking routes).
Future<void> showProbeSecurityModal({
  required BuildContext context,
  required MachineShellController controller,
  required MachineProfile candidateProfile,
  required String probeId,
  required int handshakeId,
  required Future<TestConnectionResult> probeFuture,
  required VoidCallback onCancelProbe,
  HostKeyChallenge? initialTofu,
  AuthCheckRequired? initialAuth,
}) {
  final affected = controller.profilesSharingHostPortKey(
    candidateProfile.hostPortKey,
    excludeMachineId: candidateProfile.id,
  );
  return HerdrModalDialog.show<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _ProbeSecurityModalDialog(
      controller: controller,
      candidateProfile: candidateProfile,
      probeId: probeId,
      handshakeId: handshakeId,
      affectedProfiles: affected,
      probeFuture: probeFuture,
      onCancelProbe: onCancelProbe,
      initialTofu: initialTofu,
      initialAuth: initialAuth,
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
  ModalRoute<dynamic>? _ownRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ownRoute ??= ModalRoute.of(context);
  }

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
    final route = _ownRoute;
    if (route == null || route.isCurrent) {
      Navigator.of(context).pop();
    } else if (route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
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
    final currentPhase = widget.controller.stateFor(widget.machine.id).phase;
    widget.controller.cancelAuthCheck(
      correlationId: widget.machine.id,
      handshakeId: handshakeId,
    );
    // If held socket dropped and actor already restarted a fresh handshake with
    // a new handshakeId (`connecting`), ensure the restarted attempt also aborts.
    if (_wasInAuthCheck && currentPhase == ConnectionPhase.connecting) {
      widget.controller.disconnectMachine(widget.machine.id);
    }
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

class _ProbeSecurityModalDialog extends StatefulWidget {
  const _ProbeSecurityModalDialog({
    required this.controller,
    required this.candidateProfile,
    required this.probeId,
    required this.handshakeId,
    required this.affectedProfiles,
    required this.probeFuture,
    required this.onCancelProbe,
    this.initialTofu,
    this.initialAuth,
  });

  final MachineShellController controller;
  final MachineProfile candidateProfile;
  final String probeId;
  final int handshakeId;
  final List<MachineProfile> affectedProfiles;
  final Future<TestConnectionResult> probeFuture;
  final VoidCallback onCancelProbe;
  final HostKeyChallenge? initialTofu;
  final AuthCheckRequired? initialAuth;

  @override
  State<_ProbeSecurityModalDialog> createState() =>
      _ProbeSecurityModalDialogState();
}

class _ProbeSecurityModalDialogState extends State<_ProbeSecurityModalDialog> {
  late HostKeyChallenge? _currentTofu = widget.initialTofu;
  late AuthCheckRequired? _currentAuth = widget.initialAuth;
  late String? _lastAuthUrl = widget.initialAuth?.authUrl;
  StreamSubscription<HostKeyChallenge>? _tofuSub;
  StreamSubscription<AuthCheckRequired>? _authSub;
  StreamSubscription<TestConnectionSubStageChanged>? _subStageSub;
  bool _verifying = false;
  ConnectionSubStage _verifyingSubStage = ConnectionSubStage.sshHandshake;
  bool _busy = false;
  bool _copiedUrl = false;
  String? _launchError;
  bool _popped = false;
  ModalRoute<dynamic>? _ownRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ownRoute ??= ModalRoute.of(context);
  }

  @override
  void initState() {
    super.initState();
    _tofuSub = widget.controller.transportPool.hostKeyChallenges.listen((
      event,
    ) {
      if (!mounted || _popped) return;
      if (event.correlationId == widget.probeId &&
          event.handshakeId == widget.handshakeId) {
        setState(() {
          _currentTofu = event;
          _currentAuth = null;
          _verifying = false;
          _busy = false;
        });
      }
    });
    _authSub = widget.controller.transportPool.authCheckChallenges.listen((
      event,
    ) {
      if (!mounted || _popped) return;
      if (event.correlationId == widget.probeId &&
          event.handshakeId == widget.handshakeId) {
        setState(() {
          if (_lastAuthUrl != event.authUrl) {
            _lastAuthUrl = event.authUrl;
            _launchError = null;
            _copiedUrl = false;
          }
          _currentAuth = event;
          _currentTofu = null;
          _verifying = false;
          _busy = false;
        });
      }
    });
    _subStageSub = widget.controller.transportPool.probeSubStages.listen((
      event,
    ) {
      if (!mounted || _popped) return;
      if (event.probeId == widget.probeId &&
          event.handshakeId == widget.handshakeId) {
        setState(() {
          _verifying = true;
          _verifyingSubStage = event.subStage;
          _currentTofu = null;
          _busy = false;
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
    unawaited(_tofuSub?.cancel());
    unawaited(_authSub?.cancel());
    unawaited(_subStageSub?.cancel());
    super.dispose();
  }

  void _popSafely() {
    if (_popped || !mounted) return;
    _popped = true;
    final route = _ownRoute;
    if (route == null || route.isCurrent) {
      Navigator.of(context).pop();
    } else if (route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _respondTofu(bool trust) async {
    final c = _currentTofu;
    if (_busy || c == null) return;
    setState(() => _busy = true);
    var failed = false;
    try {
      await widget.controller.transportPool.respondToHostKeyChallenge(
        correlationId: c.correlationId,
        handshakeId: c.handshakeId,
        trust: trust,
      );
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      if (!trust || failed) {
        _popSafely();
      } else if (mounted && !_popped) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openInBrowser() async {
    final auth = _currentAuth;
    if (auth == null) return;
    final launched = await widget.controller.launchAuthUrl(auth.authUrl);
    if (!mounted) return;
    setState(() {
      _launchError = launched
          ? null
          : 'Could not open browser automatically. Tap Copy URL and open it manually.';
    });
  }

  Future<void> _copyUrl() async {
    final auth = _currentAuth;
    if (auth == null) return;
    await Clipboard.setData(ClipboardData(text: auth.authUrl));
    if (!mounted) return;
    setState(() {
      _copiedUrl = true;
      _launchError = null;
    });
  }

  void _onAuthenticated() {
    final auth = _currentAuth;
    if (auth == null) return;
    setState(() {
      _verifying = true;
    });
    widget.controller.resumeAuthCheck(
      correlationId: auth.correlationId,
      handshakeId: auth.handshakeId,
    );
  }

  void _onCancelAuth() {
    final auth = _currentAuth;
    widget.controller.cancelAuthCheck(
      correlationId: auth?.correlationId ?? widget.probeId,
      handshakeId: auth?.handshakeId ?? widget.handshakeId,
    );
    widget.onCancelProbe();
    _popSafely();
  }

  @override
  Widget build(BuildContext context) {
    if (_verifying) {
      return _AuthCheckVerifyingModalView(
        subStage: _verifyingSubStage,
        onCancel: _onCancelAuth,
      );
    }
    final auth = _currentAuth;
    if (auth != null) {
      return _AuthCheckModalView(
        host: widget.candidateProfile.host,
        authUrl: auth.authUrl,
        stillPendingHint: auth.stillPendingHint,
        launchError: _launchError,
        copiedUrl: _copiedUrl,
        onOpenInBrowser: _openInBrowser,
        onCopyUrl: _copyUrl,
        onAuthenticated: _onAuthenticated,
        onCancel: _onCancelAuth,
      );
    }
    final tofu = _currentTofu;
    if (tofu != null) {
      if (!tofu.isMismatch) {
        return _TofuFirstUseModalView(
          machineName: widget.candidateProfile.name,
          hostPortKey: tofu.hostPortKey,
          keyType: tofu.keyType,
          fingerprintSha256: tofu.fingerprintSha256,
          busy: _busy,
          onCancel: () => _respondTofu(false),
          onTrust: () => _respondTofu(true),
        );
      }
      return _TofuMismatchModalView(
        hostPortKey: tofu.hostPortKey,
        previousKeyType: tofu.previousPin?.keyType,
        previousFingerprintSha256: tofu.previousPin?.fingerprintSha256,
        previousTrustedAt: tofu.previousPin?.trustedAt,
        presentedKeyType: tofu.keyType,
        presentedFingerprintSha256: tofu.fingerprintSha256,
        affectedProfiles: widget.affectedProfiles,
        busy: _busy,
        onCancel: () => _respondTofu(false),
        onReplace: () => _respondTofu(true),
      );
    }
    return const HerdrModalDialog(
      title: 'Updating connection…',
      dismissible: false,
      child: Center(child: CircularProgressIndicator()),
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
