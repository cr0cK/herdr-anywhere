import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/machines/machine_formatting.dart';

void main() {
  test('shortFingerprint keeps SHA256 prefix, 6 chars and the last 4', () {
    expect(
      shortFingerprint('SHA256:8nK4pL2vR7wT9zX1cB3dF5gH6jM8nP0qS2uV4yW6mQ9x'),
      'SHA256:8nK4pL…mQ9x',
    );
    expect(shortFingerprint('SHA256:abc'), 'SHA256:abc');
  });

  test('formatKeyCreated renders YYYY-MM-DD HH:MM UTC', () {
    expect(
      formatKeyCreated(DateTime.utc(2026, 11, 30, 14, 5, 59)),
      '2026-11-30 14:05 UTC',
    );
    expect(
      formatKeyCreated(DateTime.parse('2026-01-02T03:04:00+02:00')),
      '2026-01-02 01:04 UTC',
    );
  });
}
