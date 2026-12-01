import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/hostkey/hostkey_ed25519.dart';
import 'package:dartssh2/src/hostkey/hostkey_rsa.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';

// Distinct values for tests that exercise pins without a real SSH handshake.
const testEd25519Key1Fingerprint =
    'SHA256:p8PMQFB3BqtPKNcI8JKRZhkiHMlUsmcpDrFgXOtfpHA';
const testEd25519Key2Fingerprint =
    'SHA256:WIuONKp/wVZTXrij9QtucqUeR09k1bWjY2PUdX4LZS0';

// RFC 3526 Group 14 2048-bit prime.
final BigInt _dh14Prime = BigInt.parse(
  'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1'
  '29024E088A67CC74020BBEA63B139B22514A08798E3404DD'
  'EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245'
  'E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED'
  'EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D'
  'C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F'
  '83655D23DCA3AD961C62F356208552BB9ED529077096966D'
  '670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B'
  'E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9'
  'DE2BCBF6955817183995497CEA956AE515D2261898FA0510'
  '15728E5A8AACAA68FFFFFFFFFFFFFFFF',
  radix: 16,
);

typedef MockExecHandler = Future<void> Function(
  String command,
  Stream<Uint8List> stdin,
  void Function(Uint8List data) sendStdout,
  void Function(Uint8List data) sendStderr,
  void Function(int exitCode) sendExitAndClose,
);

/// Clean-room in-process mock SSH server supporting RFC 4252/4253/4254/4256.
final class MockSshServer {
  MockSshServer({
    this.hostKey,
    this.bindPort = 0,
    this.rejectNoneAuth = false,
    this.authMethods = const ['none'],
    this.password,
    List<List<SSHUserInfoPrompt>>? keyboardInteractiveRounds,
    this.passwordChangeRequired = false,
    this.partialSuccessMethod,
    this.authorizedKey,
    this.holdUserauthBanner,
    this.userauthDelay,
    this.onExec,
  }) : keyboardInteractiveRounds =
           keyboardInteractiveRounds ??
           [
             [SSHUserInfoPrompt('Password:', false)],
           ];

  static final _defaultHostKey = const SshKeyCryptoService().generateEd25519();

  ParsedSshKey? hostKey;
  String get hostKeyFingerprint => hostKey!.fingerprintSha256;
  final int bindPort;
  bool rejectNoneAuth;
  final List<String> authMethods;
  final String? password;
  final List<List<SSHUserInfoPrompt>> keyboardInteractiveRounds;
  final bool passwordChangeRequired;
  final String? partialSuccessMethod;
  SSHHostKey? authorizedKey;
  String? holdUserauthBanner;
  Duration? userauthDelay;
  MockExecHandler? onExec;

  late final ServerSocket _server;
  final _connections = <_MockSshConnection>{};
  int get port => _server.port;

  final List<String> authMethodsReceived = [];
  final Set<String> usernamesReceived = {};
  final List<int> keyboardInteractiveResponseCounts = [];
  int verifiedPublicKeySignatures = 0;
  int connectionsAccepted = 0;
  String? succeededAuthMethod;
  int globalKeepaliveCount = 0;

  Future<void> start() async {
    hostKey ??= await _defaultHostKey;
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, bindPort);
    _server.listen((socket) {
      connectionsAccepted++;
      final connection = _MockSshConnection(this, socket);
      _connections.add(connection);
      connection.start();
    });
  }

  void dropConnections() {
    for (final connection in _connections.toList()) {
      connection._close();
    }
  }

  Future<void> close() async {
    await _server.close();
    dropConnections();
  }
}

final class _MockSshConnection {
  _MockSshConnection(this.server, this.socket);

  final MockSshServer server;
  final Socket socket;

  static const _serverIdent = 'SSH-2.0-MockTailscaleSSH_1.0';
  final _rxBuffer = BytesBuilder(copy: false);
  String? _clientIdent;
  Uint8List? _clientKexInit;
  late Uint8List _serverKexInit;
  Uint8List? _sessionId;

  bool _encryptedIn = false;
  bool _encryptedOut = false;
  dynamic _decCipher;
  dynamic _encCipher;
  dynamic _decMac;
  dynamic _encMac;
  int _rxSeq = 0;
  int _txSeq = 0;
  final _pendingEncryptedHeader = <int>[];
  int? _expectedPacketLen;
  bool _closed = false;

  int _nextServerChannelId = 0;
  final _channels = <int, _MockChannel>{};
  bool _sentBanner = false;
  int? _keyboardInteractiveRound;

  void start() {
    socket.done.catchError((Object _) {});
    socket.add(utf8.encode('$_serverIdent\r\n'));
    socket.listen(
      _onData,
      onError: (_) => _close(),
      onDone: _close,
      cancelOnError: true,
    );
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    server._connections.remove(this);
    for (final ch in _channels.values) {
      unawaited(ch.stdinController.close());
    }
    _channels.clear();
    socket.destroy();
  }

  void _onData(Uint8List data) {
    if (_closed) return;
    _rxBuffer.add(data);
    if (_clientIdent == null) {
      final bytes = _rxBuffer.toBytes();
      final lf = bytes.indexOf(0x0A);
      if (lf == -1) return;
      var end = lf;
      if (end > 0 && bytes[end - 1] == 0x0D) end--;
      _clientIdent = utf8.decode(bytes.sublist(0, end));
      _rxBuffer.clear();
      if (lf + 1 < bytes.length) {
        _rxBuffer.add(bytes.sublist(lf + 1));
      }
      _sendServerKexInit();
    }
    _drainPackets();
  }

  void _sendServerKexInit() {
    final w = _Writer()
      ..writeByte(20)
      ..writeRaw(Uint8List(16))
      ..writeNameList(['diffie-hellman-group14-sha256'])
      ..writeNameList(['ssh-ed25519'])
      ..writeNameList(['aes256-ctr'])
      ..writeNameList(['aes256-ctr'])
      ..writeNameList(['hmac-sha2-256'])
      ..writeNameList(['hmac-sha2-256'])
      ..writeNameList(['none'])
      ..writeNameList(['none'])
      ..writeNameList([])
      ..writeNameList([])
      ..writeBool(false)
      ..writeUint32(0);
    _serverKexInit = w.toBytes();
    _sendPacket(_serverKexInit);
  }

  void _drainPackets() {
    while (!_closed) {
      final available = _rxBuffer.length;
      if (!_encryptedIn) {
        if (available < 4) return;
        final bytes = _rxBuffer.toBytes();
        final packetLen = ByteData.sublistView(bytes, 0, 4).getUint32(0);
        if (bytes.length < 4 + packetLen) return;
        final padLen = bytes[4];
        final payload = Uint8List.sublistView(bytes, 5, 4 + packetLen - padLen);
        _rxBuffer.clear();
        if (bytes.length > 4 + packetLen) {
          _rxBuffer.add(bytes.sublist(4 + packetLen));
        }
        _rxSeq++;
        _handlePacket(payload);
      } else {
        const blockSize = 16;
        const macSize = 32;
        if (_expectedPacketLen == null) {
          if (_rxBuffer.length < blockSize) return;
          final bytes = _rxBuffer.toBytes();
          final firstBlock = _decryptBlocks(bytes.sublist(0, blockSize));
          _pendingEncryptedHeader
            ..clear()
            ..addAll(firstBlock);
          _expectedPacketLen = ByteData.sublistView(
            Uint8List.fromList(firstBlock),
            0,
            4,
          ).getUint32(0);
          _rxBuffer.clear();
          if (bytes.length > blockSize) {
            _rxBuffer.add(bytes.sublist(blockSize));
          }
        }
        final totalRemaining = 4 + _expectedPacketLen! - blockSize + macSize;
        if (_rxBuffer.length < totalRemaining) return;
        final bytes = _rxBuffer.toBytes();
        final encRestLen = 4 + _expectedPacketLen! - blockSize;
        final decRest = encRestLen > 0
            ? _decryptBlocks(bytes.sublist(0, encRestLen))
            : Uint8List(0);
        final fullPacket = Uint8List(4 + _expectedPacketLen!);
        fullPacket.setAll(0, _pendingEncryptedHeader);
        fullPacket.setAll(blockSize, decRest);
        final macActual = bytes.sublist(encRestLen, encRestLen + macSize);
        final macExpected = _computeMac(_decMac, _rxSeq, fullPacket);
        for (var i = 0; i < macSize; i++) {
          if (macActual[i] != macExpected[i]) {
            _close();
            return;
          }
        }
        _rxBuffer.clear();
        if (bytes.length > encRestLen + macSize) {
          _rxBuffer.add(bytes.sublist(encRestLen + macSize));
        }
        _expectedPacketLen = null;
        _rxSeq++;
        final padLen = fullPacket[4];
        final payload = Uint8List.sublistView(
          fullPacket,
          5,
          fullPacket.length - padLen,
        );
        _handlePacket(payload);
      }
    }
  }

  Uint8List _decryptBlocks(Uint8List input) {
    final out = Uint8List(input.length);
    for (var offset = 0; offset < input.length; offset += 16) {
      _decCipher.processBlock(input, offset, out, offset);
    }
    return out;
  }

  Uint8List _encryptBlocks(Uint8List input) {
    final out = Uint8List(input.length);
    for (var offset = 0; offset < input.length; offset += 16) {
      _encCipher.processBlock(input, offset, out, offset);
    }
    return out;
  }

  Uint8List _computeMac(dynamic mac, int seq, Uint8List packet) {
    mac.reset();
    final seqBytes = Uint8List(4);
    ByteData.sublistView(seqBytes).setUint32(0, seq);
    mac.update(seqBytes, 0, 4);
    mac.update(packet, 0, packet.length);
    final out = Uint8List(mac.macSize as int);
    mac.doFinal(out, 0);
    return out;
  }

  void _sendPacket(Uint8List payload) {
    if (_closed) return;
    final blockSize = _encryptedOut ? 16 : 8;
    var padLen = blockSize - ((5 + payload.length) % blockSize);
    if (padLen < 4) padLen += blockSize;
    final packetLen = 1 + payload.length + padLen;
    final packet = Uint8List(4 + packetLen);
    ByteData.sublistView(packet).setUint32(0, packetLen);
    packet[4] = padLen;
    packet.setAll(5, payload);
    try {
      if (_encryptedOut) {
        final mac = _computeMac(_encMac, _txSeq, packet);
        final enc = _encryptBlocks(packet);
        socket.add(enc);
        socket.add(mac);
      } else {
        socket.add(packet);
      }
      _txSeq++;
    } catch (_) {
      _close();
    }
  }

  void _handlePacket(Uint8List payload) {
    if (payload.isEmpty) return;
    switch (payload[0]) {
      case 20:
        _clientKexInit = Uint8List.fromList(payload);
      case 30:
        _handleKexDhInit(payload);
      case 21:
        _encryptedIn = true;
      case 5:
        final r = _Reader(payload, 1);
        final svc = r.readString();
        _sendPacket(
          (_Writer()
                ..writeByte(6)
                ..writeString(svc))
              .toBytes(),
        );
      case 50:
        _handleUserauthRequest(payload);
      case 61:
        _handleKeyboardInteractiveResponse(payload);
      case 80:
        final r = _Reader(payload, 1);
        final name = r.readString();
        final wantReply = r.readBool();
        if (name == 'keepalive@openssh.com') {
          server.globalKeepaliveCount++;
        }
        if (wantReply) {
          _sendPacket(Uint8List.fromList([81]));
        }
      case 90:
        _handleChannelOpen(payload);
      case 98:
        _handleChannelRequest(payload);
      case 94:
        final r = _Reader(payload, 1);
        final chId = r.readUint32();
        final data = r.readBytes();
        _channels[chId]?.stdinController.add(data);
      case 96:
        final r = _Reader(payload, 1);
        final chId = r.readUint32();
        unawaited(_channels[chId]?.stdinController.close());
      case 97:
        final r = _Reader(payload, 1);
        final chId = r.readUint32();
        final ch = _channels.remove(chId);
        if (ch != null) {
          unawaited(ch.stdinController.close());
          if (!ch.closeSent) {
            ch.closeSent = true;
            _sendPacket(
              (_Writer()
                    ..writeByte(97)
                    ..writeUint32(ch.remoteId))
                  .toBytes(),
            );
          }
        }
    }
  }

  void _handleKexDhInit(Uint8List payload) {
    final r = _Reader(payload, 1);
    final eBytes = r.readBytes();
    final e = _decodePositiveBigInt(eBytes);

    final rng = Random.secure();
    final yBytes = Uint8List.fromList(
      List.generate(32, (_) => rng.nextInt(256)),
    );
    final y = _decodePositiveBigInt(yBytes);
    final f = BigInt.from(2).modPow(y, _dh14Prime);
    final k = e.modPow(y, _dh14Prime);

    final keyPair = server.hostKey!.keyPair;
    final hostKeyBlob = keyPair.toPublicKey().encode();
    final fMpint = _encodeMpint(f);
    final kMpint = _encodeMpint(k);

    final hw = _Writer()
      ..writeString(_clientIdent!)
      ..writeString(_serverIdent)
      ..writeBytes(_clientKexInit!)
      ..writeBytes(_serverKexInit)
      ..writeBytes(hostKeyBlob)
      ..writeBytes(eBytes)
      ..writeRaw(fMpint)
      ..writeRaw(kMpint);
    final h = SSHKexType.dh14Sha256.createDigest().process(hw.toBytes());
    _sessionId ??= h;

    final sig = keyPair.sign(h).encode();
    final reply = _Writer()
      ..writeByte(31)
      ..writeBytes(hostKeyBlob)
      ..writeRaw(fMpint)
      ..writeBytes(sig);
    _sendPacket(reply.toBytes());
    _sendPacket(Uint8List.fromList([21]));

    Uint8List derive(String letter, int needed) {
      final out = BytesBuilder(copy: false);
      Uint8List? prev;
      while (out.length < needed) {
        final dw = _Writer()
          ..writeRaw(kMpint)
          ..writeRaw(h);
        if (prev == null) {
          dw.writeRaw(Uint8List.fromList(utf8.encode(letter)));
          dw.writeRaw(_sessionId!);
        } else {
          dw.writeRaw(prev);
        }
        prev = SSHKexType.dh14Sha256.createDigest().process(dw.toBytes());
        out.add(prev);
      }
      return out.toBytes().sublist(0, needed);
    }

    _decCipher = SSHCipherType.aes256ctr.createCipher(
      derive('C', 32),
      derive('A', 16),
      forEncryption: false,
    );
    _encCipher = SSHCipherType.aes256ctr.createCipher(
      derive('D', 32),
      derive('B', 16),
      forEncryption: true,
    );
    _decMac = SSHMacType.hmacSha256.createMac(derive('E', 32));
    _encMac = SSHMacType.hmacSha256.createMac(derive('F', 32));
    _encryptedOut = true;
  }

  void _handleUserauthRequest(Uint8List payload) {
    final r = _Reader(payload, 1);
    final username = r.readString();
    final service = r.readString();
    final method = r.readString();
    _keyboardInteractiveRound = null;
    server.authMethodsReceived.add(method);
    server.usernamesReceived.add(username);

    if (!_sentBanner && server.holdUserauthBanner != null) {
      _sentBanner = true;
      final banner = _Writer()
        ..writeByte(53)
        ..writeString(server.holdUserauthBanner!)
        ..writeString('en');
      _sendPacket(banner.toBytes());
    }

    if (!_authMethods.contains(method)) {
      _rejectAuth();
      return;
    }
    switch (method) {
      case 'none':
        _finishAuth(method);
      case 'password':
        final changingPassword = r.readBool();
        final password = r.readString();
        if (changingPassword || password != server.password) {
          _rejectAuth();
        } else if (server.passwordChangeRequired) {
          _sendPacket(
            (_Writer()
                  ..writeByte(60)
                  ..writeString('Password expired')
                  ..writeString('en'))
                .toBytes(),
          );
        } else {
          _finishAuth(method);
        }
      case 'keyboard-interactive':
        _sendKeyboardInteractiveRound(0);
      case 'publickey':
        _handlePublicKey(r, username, service);
      default:
        _rejectAuth();
    }
  }

  List<String> get _authMethods => server.rejectNoneAuth
      ? server.authMethods.where((method) => method != 'none').toList()
      : server.authMethods;

  void _rejectAuth({bool partialSuccess = false}) {
    _sendPacket(
      (_Writer()
            ..writeByte(51)
            ..writeNameList(_authMethods)
            ..writeBool(partialSuccess))
          .toBytes(),
    );
  }

  void _finishAuth(String method) {
    if (server.partialSuccessMethod == method) {
      _rejectAuth(partialSuccess: true);
      return;
    }
    if (server.userauthDelay != null) {
      Timer(server.userauthDelay!, () {
        if (!_closed) _succeedAuth(method);
      });
    } else {
      _succeedAuth(method);
    }
  }

  void _succeedAuth(String method) {
    server.succeededAuthMethod = method;
    _sendPacket(Uint8List.fromList([52]));
  }

  void _sendKeyboardInteractiveRound(int round) {
    if (round == server.keyboardInteractiveRounds.length) {
      _keyboardInteractiveRound = null;
      _finishAuth('keyboard-interactive');
      return;
    }
    _keyboardInteractiveRound = round;
    final prompts = server.keyboardInteractiveRounds[round];
    final packet = _Writer()
      ..writeByte(60)
      ..writeString('PAM')
      ..writeString(prompts.isEmpty ? 'Authorized users only.' : '')
      ..writeString('')
      ..writeUint32(prompts.length);
    for (final prompt in prompts) {
      packet
        ..writeString(prompt.promptText)
        ..writeBool(prompt.echo);
    }
    _sendPacket(packet.toBytes());
  }

  void _handleKeyboardInteractiveResponse(Uint8List payload) {
    final round = _keyboardInteractiveRound;
    if (round == null) {
      _rejectAuth();
      return;
    }
    final r = _Reader(payload, 1);
    final count = r.readUint32();
    server.keyboardInteractiveResponseCounts.add(count);
    if (count != server.keyboardInteractiveRounds[round].length) {
      _rejectAuth();
      return;
    }
    for (var i = 0; i < count; i++) {
      if (r.readString() != server.password) {
        _rejectAuth();
        return;
      }
    }
    _sendKeyboardInteractiveRound(round + 1);
  }

  void _handlePublicKey(_Reader r, String username, String service) {
    final signed = r.readBool();
    final algorithm = r.readString();
    final key = r.readBytes();
    final authorizedKey = server.authorizedKey;
    if (authorizedKey == null || !_sameBytes(authorizedKey.encode(), key)) {
      _rejectAuth();
      return;
    }
    if (!signed) {
      _sendPacket(
        (_Writer()
              ..writeByte(60)
              ..writeString(algorithm)
              ..writeBytes(key))
            .toBytes(),
      );
      return;
    }
    final signature = r.readBytes();
    final challenge =
        (_Writer()
              ..writeBytes(_sessionId!)
              ..writeByte(50)
              ..writeString(username)
              ..writeString(service)
              ..writeString('publickey')
              ..writeBool(true)
              ..writeString(algorithm)
              ..writeBytes(key))
            .toBytes();
    final verified =
        SSHSignature.getType(signature) == algorithm &&
        switch ((SSHHostKey.getType(key), algorithm)) {
          ('ssh-ed25519', 'ssh-ed25519') => SSHEd25519PublicKey.decode(
            key,
          ).verify(challenge, SSHEd25519Signature.decode(signature)),
          ('ssh-rsa', 'ssh-rsa' || 'rsa-sha2-256' || 'rsa-sha2-512') =>
            SSHRsaPublicKey.decode(key)
                .verify(challenge, SSHRsaSignature.decode(signature)),
          _ => false,
        };
    if (!verified) {
      _rejectAuth();
      return;
    }
    server.verifiedPublicKeySignatures++;
    _finishAuth('publickey');
  }

  void _handleChannelOpen(Uint8List payload) {
    final r = _Reader(payload, 1);
    r.readString();
    final senderCh = r.readUint32();
    r.readUint32();
    r.readUint32();
    final localId = _nextServerChannelId++;
    _channels[localId] = _MockChannel(remoteId: senderCh);
    final conf = _Writer()
      ..writeByte(91)
      ..writeUint32(senderCh)
      ..writeUint32(localId)
      ..writeUint32(1024 * 1024)
      ..writeUint32(32768);
    _sendPacket(conf.toBytes());
  }

  void _handleChannelRequest(Uint8List payload) {
    final r = _Reader(payload, 1);
    final chId = r.readUint32();
    final reqType = r.readString();
    final wantReply = r.readBool();
    final ch = _channels[chId];
    if (ch == null) return;

    if (reqType == 'exec') {
      final cmd = r.readString();
      if (wantReply) {
        _sendPacket(
          (_Writer()
                ..writeByte(99)
                ..writeUint32(ch.remoteId))
              .toBytes(),
        );
      }
      final handler = server.onExec;
      if (handler != null) {
        unawaited(
          handler(
            cmd,
            ch.stdinController.stream,
            (bytes) {
              if (_closed) return;
              _sendPacket(
                (_Writer()
                      ..writeByte(94)
                      ..writeUint32(ch.remoteId)
                      ..writeBytes(bytes))
                    .toBytes(),
              );
            },
            (bytes) {
              if (_closed) return;
              _sendPacket(
                (_Writer()
                      ..writeByte(95)
                      ..writeUint32(ch.remoteId)
                      ..writeUint32(1)
                      ..writeBytes(bytes))
                    .toBytes(),
              );
            },
            (code) {
              if (_closed || ch.closeSent) return;
              ch.closeSent = true;
              _sendPacket(
                (_Writer()
                      ..writeByte(98)
                      ..writeUint32(ch.remoteId)
                      ..writeString('exit-status')
                      ..writeBool(false)
                      ..writeUint32(code))
                    .toBytes(),
              );
              _sendPacket(
                (_Writer()
                      ..writeByte(96)
                      ..writeUint32(ch.remoteId))
                    .toBytes(),
              );
              _sendPacket(
                (_Writer()
                      ..writeByte(97)
                      ..writeUint32(ch.remoteId))
                    .toBytes(),
              );
            },
          ),
        );
      }
      return;
    }

    if (wantReply) {
      _sendPacket(
        (_Writer()
              ..writeByte(100)
              ..writeUint32(ch.remoteId))
            .toBytes(),
      );
    }
  }
}

final class _MockChannel {
  _MockChannel({required this.remoteId});
  final int remoteId;
  final stdinController = StreamController<Uint8List>();
  bool closeSent = false;

  void close() => unawaited(stdinController.close());
}

final class _Writer {
  final _b = BytesBuilder(copy: false);
  void writeByte(int v) => _b.addByte(v);
  void writeBool(bool v) => _b.addByte(v ? 1 : 0);
  void writeUint32(int v) {
    final d = Uint8List(4);
    ByteData.sublistView(d).setUint32(0, v);
    _b.add(d);
  }

  void writeRaw(Uint8List bytes) => _b.add(bytes);
  void writeBytes(Uint8List bytes) {
    writeUint32(bytes.length);
    _b.add(bytes);
  }

  void writeString(String s) => writeBytes(Uint8List.fromList(utf8.encode(s)));
  void writeNameList(List<String> items) => writeString(items.join(','));
  Uint8List toBytes() => _b.toBytes();
}

final class _Reader {
  _Reader(this.bytes, this.offset);
  final Uint8List bytes;
  int offset;
  bool readBool() => bytes[offset++] != 0;
  int readUint32() {
    final v = ByteData.sublistView(bytes, offset, offset + 4).getUint32(0);
    offset += 4;
    return v;
  }

  Uint8List readBytes() {
    final len = readUint32();
    final sub = Uint8List.sublistView(bytes, offset, offset + len);
    offset += len;
    return sub;
  }

  String readString() => utf8.decode(readBytes());
}

BigInt _decodePositiveBigInt(Uint8List bytes) {
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b);
  }
  return result;
}

bool _sameBytes(Uint8List first, Uint8List second) {
  if (first.length != second.length) return false;
  for (var i = 0; i < first.length; i++) {
    if (first[i] != second[i]) return false;
  }
  return true;
}

Uint8List _encodeMpint(BigInt v) {
  if (v == BigInt.zero) return Uint8List(4);
  final hex = v.toRadixString(16);
  final paddedHex = hex.length.isOdd ? '0$hex' : hex;
  final raw = <int>[];
  for (var i = 0; i < paddedHex.length; i += 2) {
    raw.add(int.parse(paddedHex.substring(i, i + 2), radix: 16));
  }
  if (raw.first >= 0x80) raw.insert(0, 0);
  return (_Writer()..writeBytes(Uint8List.fromList(raw))).toBytes();
}
