import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/machines/key_file_picker.dart';

final class _UnreadableKeyFile extends XFile {
  _UnreadableKeyFile(String path, this.readError)
    : super.fromData(Uint8List(1), path: path);

  final FileSystemException readError;

  @override
  Future<Uint8List> readAsBytes() async => throw readError;
}

void main() {
  late Directory directory;

  setUp(() async {
    // Deleting this path as a File fails on the host without mobile picker IO.
    directory = await Directory.systemTemp.createTemp('key_picker_test_');
  });

  tearDown(() => directory.delete(recursive: true));

  Future<PickedKeyFile> read(XFile file) =>
      FileSelectorKeyFilePicker.readSelectedFile(
        file,
        removeTemporaryCopy: true,
      );

  test('cleanup failure preserves an oversized file error', () async {
    await expectLater(
      read(XFile.fromData(Uint8List(65537), path: directory.path)),
      throwsA(
        isA<KeyFilePickerException>().having(
          (error) => error.message,
          'message',
          'Private key exceeds 64 KiB limit.',
        ),
      ),
    );
  });

  test('cleanup failure preserves the original read error', () async {
    const readError = FileSystemException('Could not read the file.');
    await expectLater(
      read(_UnreadableKeyFile(directory.path, readError)),
      throwsA(same(readError)),
    );
  });

  test('cleanup failure is reported after a successful read', () async {
    await expectLater(
      read(XFile.fromData(Uint8List(1), path: directory.path)),
      throwsA(
        isA<KeyFilePickerException>().having(
          (error) => error.message,
          'message',
          'Could not remove the temporary copy of the selected key file.',
        ),
      ),
    );
  });
}
