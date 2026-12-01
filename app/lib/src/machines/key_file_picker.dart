import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../crypto/ssh_key_crypto_service.dart';

typedef PickedKeyFile = ({String name, Uint8List bytes});

abstract interface class KeyFilePicker {
  Future<PickedKeyFile?> pick();
}

final class KeyFilePickerException implements Exception {
  const KeyFilePickerException(this.message);

  final String message;
}

final class FileSelectorKeyFilePicker implements KeyFilePicker {
  const FileSelectorKeyFilePicker();

  @override
  Future<PickedKeyFile?> pick() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'SSH private keys',
          mimeTypes: ['*/*'],
          uniformTypeIdentifiers: ['public.item', 'public.data', 'public.text'],
        ),
      ],
    );
    if (file == null) return null;
    // The mobile plugin returns a copy in the app cache on Android and uses
    // UIDocumentPicker in copy mode on iOS. Remove the plaintext copy.
    return readSelectedFile(
      file,
      removeTemporaryCopy: Platform.isAndroid || Platform.isIOS,
    );
  }

  @visibleForTesting
  static Future<PickedKeyFile> readSelectedFile(
    XFile file, {
    required bool removeTemporaryCopy,
  }) async {
    var hadPrimaryError = false;
    try {
      if (await file.length() > SshKeyCryptoService.maxPemBytes) {
        throw const KeyFilePickerException('Private key exceeds 64 KiB limit.');
      }
      return (name: file.name, bytes: await file.readAsBytes());
    } catch (_) {
      hadPrimaryError = true;
      rethrow;
    } finally {
      if (removeTemporaryCopy && file.path.isNotEmpty) {
        try {
          await File(file.path).delete();
        } on PathNotFoundException {
          // The operating system already removed the temporary file.
        } on FileSystemException {
          if (!hadPrimaryError) {
            throw const KeyFilePickerException(
              'Could not remove the temporary copy of the selected key file.',
            );
          }
        }
      }
    }
  }
}
