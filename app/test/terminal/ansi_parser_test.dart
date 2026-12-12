import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart';

const _esc = '\x1b';
String _sgr(String parameters) => '$_esc[${parameters}m';
List<AnsiRun> _runs(String source) => parseAnsi(source).single.runs;

void main() {
  const cases = <(String, AnsiAttribute, String)>[
    ('1', AnsiAttribute.bold, '22'),
    ('2', AnsiAttribute.dim, '22'),
    ('3', AnsiAttribute.italic, '23'),
    ('4', AnsiAttribute.underline, '24'),
    ('21', AnsiAttribute.underline, '24'),
    ('7', AnsiAttribute.inverse, '27'),
    ('8', AnsiAttribute.hidden, '28'),
    ('9', AnsiAttribute.strike, '29'),
  ];

  for (final (set, attribute, reset) in cases) {
    test('SGR $set sets ${attribute.name} and $reset clears it', () {
      final runs = _runs('${_sgr(set)}on${_sgr(reset)}off');
      expect(runs.map((run) => run.text), ['on', 'off']);
      expect(AnsiAttribute.values.where(runs.first.style.has), [attribute]);
      expect(runs.last.style, const AnsiStyle());
    });
  }

  test(
    'SGR 22 clears bold and dim together and preserves other attributes',
    () {
      final runs = _runs('${_sgr('1;2;3')}x${_sgr('22')}y');
      expect(AnsiAttribute.values.where(runs.first.style.has), [
        AnsiAttribute.bold,
        AnsiAttribute.dim,
        AnsiAttribute.italic,
      ]);
      expect(AnsiAttribute.values.where(runs.last.style.has), [
        AnsiAttribute.italic,
      ]);
    },
  );

  for (var variant = 1; variant <= 5; variant++) {
    test('SGR 4:$variant maps to single underline and 4:0 cancels it', () {
      final runs = _runs('${_sgr('4:$variant')}on${_sgr('4:0')}off');
      expect(runs.first.style.has(AnsiAttribute.underline), isTrue);
      expect(runs.last.style, const AnsiStyle());
    });
  }

  test('explicit and omitted SGR reset clears attributes and colors', () {
    for (final reset in ['', '0', ';', '0;']) {
      final runs = _runs('${_sgr('1;2;3;4;7;8;9;35;46')}a${_sgr(reset)}b');
      expect(AnsiAttribute.values.every(runs.first.style.has), isTrue);
      expect(runs.first.style.foreground?.value, 5);
      expect(runs.first.style.background?.value, 6);
      expect(runs.last.style, const AnsiStyle());
    }
  });

  test('blink and unknown SGR do not change style or split a run', () {
    final runs = _runs('${_sgr('3')}a${_sgr('5;6;25;26;53;999;4:99')}b');
    expect(runs.single.text, 'ab');
    expect(AnsiAttribute.values.where(runs.single.style.has), [
      AnsiAttribute.italic,
    ]);
  });

  test('all standard and bright fg/bg indexes with independent defaults', () {
    for (var index = 0; index < 16; index++) {
      final fg = index < 8 ? 30 + index : 90 + index - 8;
      final bg = index < 8 ? 40 + index : 100 + index - 8;
      final runs = _runs('${_sgr('$fg;$bg')}a${_sgr('39')}b${_sgr('49')}c');
      expect(runs[0].style.foreground, AnsiColor.indexed(index));
      expect(runs[0].style.background, AnsiColor.indexed(index));
      expect(runs[1].style.foreground, isNull);
      expect(runs[1].style.background, AnsiColor.indexed(index));
      expect(runs[2].style, const AnsiStyle());
    }
  });

  test('256-color and truecolor parse for both roles and separators', () {
    const colors = <(String, AnsiColor)>[
      (';5;0', AnsiColor.indexed(0)),
      (';5;255', AnsiColor.indexed(255)),
      (':5:196', AnsiColor.indexed(196)),
      (';2;255;0;128', AnsiColor.rgb(0xff0080)),
      (':2:1:2:3', AnsiColor.rgb(0x010203)),
      (':2::4:5:6', AnsiColor.rgb(0x040506)),
      (':2:0:7:8:9', AnsiColor.rgb(0x070809)),
    ];
    for (final (tail, color) in colors) {
      final fg = _runs('${_sgr('38$tail;1')}x').single.style;
      final bg = _runs('${_sgr('48$tail;1')}x').single.style;
      expect(fg.foreground, color);
      expect(fg.background, isNull);
      expect(bg.foreground, isNull);
      expect(bg.background, color);
      expect(fg.has(AnsiAttribute.bold), isTrue);
      expect(bg.has(AnsiAttribute.bold), isTrue);
    }
  });

  test('SGR 58 consumes underline colors and preserves other SGR', () {
    const tails = [';5;0', ';2;2;22;0', ':5:1', ':2::1:2:3'];
    for (final tail in tails) {
      final runs = _runs('${_sgr('1;4;31;46;58$tail;3')}a${_sgr('59')}b');
      final style = runs.single.style;
      expect(runs.single.text, 'ab');
      expect(AnsiAttribute.values.where(style.has), [
        AnsiAttribute.bold,
        AnsiAttribute.italic,
        AnsiAttribute.underline,
      ]);
      expect(style.foreground, const AnsiColor.indexed(1));
      expect(style.background, const AnsiColor.indexed(6));
    }
  });

  test('short colors consume remaining parameters', () {
    for (final command in ['38', '48', '58']) {
      for (final tail in ['', ';5', ';2;0;22', ':2::0:22']) {
        final runs = _runs('${_sgr('1;31')}a${_sgr('$command$tail')}b');
        expect(runs.single.text, 'ab');
        expect(runs.single.style.has(AnsiAttribute.bold), isTrue);
        expect(runs.single.style.foreground, const AnsiColor.indexed(1));
        expect(runs.single.style.background, isNull);
      }
    }
  });

  test('invalid extended colors retain previous colors', () {
    final runs = _runs(
      '${_sgr('31;46')}a'
      '${_sgr('38;5;256;48;2;1;2;300')}b'
      '${_sgr('38:2:1:2:3:4;48:5:256')}c',
    );
    expect(runs.single.text, 'abc');
    expect(runs.single.style.foreground, const AnsiColor.indexed(1));
    expect(runs.single.style.background, const AnsiColor.indexed(6));
  });

  test('OSC 8 uses ST or BEL, keeps full URI and coexists with SGR', () {
    const uri = 'https://example.com/path?a=1;b=2';
    final lines = parseAnsi(
      'a$_esc]8;id=demo;$uri$_esc\\'
      '${_sgr('31')}red${_sgr('0')} link\r\n'
      'next$_esc]8;;\x07 plain',
    );
    expect(lines[0].runs.map((run) => run.link), [null, uri, uri]);
    expect(lines[0].runs[1].style.foreground, const AnsiColor.indexed(1));
    expect(lines[0].runs[2].style, const AnsiStyle());
    expect(lines[1].runs.map((run) => run.link), [uri, null]);
    expect(lines.map((line) => line.text), ['ared link', 'next plain']);
    expect(
      _runs('$_esc]8;;http://example.org\x07link$_esc]8;;$_esc\\').single.link,
      'http://example.org',
    );
  });

  test('unsupported or malformed OSC 8 destinations leave ordinary text', () {
    for (final uri in [
      'ftp://example.com',
      'mailto:user@example.com',
      'https:///path',
      'https://example.com/with space',
      '',
    ]) {
      final run = _runs('$_esc]8;;$uri\x07link').single;
      expect(run.text, 'link');
      expect(run.link, isNull);
    }
    expect(_runs('https://example.com').single.link, isNull);
  });

  const stringFamilies = {
    'OSC': ']',
    'DCS': 'P',
    'APC': '_',
    'PM': '^',
    'SOS': 'X',
  };
  for (final entry in stringFamilies.entries) {
    test('${entry.key} payloads disappear through BEL or ST', () {
      for (final terminator in ['\x07', '$_esc\\']) {
        final run = _runs('a$_esc${entry.value}0;payload${terminator}b').single;
        expect(run.text, 'ab');
        expect(run.style, const AnsiStyle());
      }
    });
    test('unterminated ${entry.key} recovers at LF and EOF', () {
      final source = 'a$_esc${entry.value}payload\r\nb$_esc${entry.value}cut';
      expect(parseAnsi(source).map((line) => line.text), ['a', 'b']);
    });
  }

  test('non-SGR CSI and ESC final forms disappear', () {
    final run = _runs(
      'a$_esc[2J$_esc[?25h$_esc[>c$_esc[1;?m$_esc[ q'
      '${_esc}M${_esc}7$_esc(B$_esc F$_esc\\b$_esc',
    ).single;
    expect(run.text, 'ab');
    expect(run.style, const AnsiStyle());
  });

  test('malformed CSI preserves its first out-of-grammar character', () {
    final lines = parseAnsi(
      'a$_esc[12é b$_esc[1;2   \r\n'
      'c$_esc[12$_esc[31md$_esc[31',
    );
    expect(lines.map((line) => line.text), ['aé b', 'cd']);
    expect(lines[1].runs.last.style.foreground, const AnsiColor.indexed(1));
  });

  test('C0 except LF and tab, DEL and standalone C1 are removed', () {
    for (final code in [
      ...Iterable<int>.generate(0x20),
      ...Iterable<int>.generate(0x21, (index) => index + 0x7f),
    ]) {
      if (code == 0x09 || code == 0x0a) continue;
      final source = 'a${String.fromCharCode(code)}\u00e9';
      expect(_runs(source).single.text, 'aé', reason: 'control $code');
    }
    final run = _runs('a\x9b31m\x9d0;title\x07\x90payload\x9c').single;
    expect(run.text, 'a31m0;titlepayload');
    expect(run.style, const AnsiStyle());
  });

  test('replaces lone surrogates and preserves valid surrogate pairs', () {
    final lines = parseAnsi('a\ud800b\udc00😀\ud800\udc00\udfff\n\udbff\tX');
    expect(lines[0].runs.single.text, 'a\ufffdb\ufffd😀\u{10000}\ufffd');
    expect(lines[1].runs.single.text, '\ufffd       X');
  });

  test('LF makes logical lines and CR is invisible on its own or in CRLF', () {
    expect(parseAnsi('a\rb\r\n\nc\n').map((line) => line.text), [
      'ab',
      '',
      'c',
      '',
    ]);
    expect(parseAnsi('').single.runs, isEmpty);
  });

  test(
    'tabs follow visible grapheme columns across styles and line endings',
    () {
      final lines = parseAnsi('界e${_sgr('31')}\u0301\tX\t\r\n\tY');
      expect(lines.map((line) => line.text), [
        '界e\u0301     X       ',
        '        Y',
      ]);
      expect(lines[0].runs.last.style.foreground, const AnsiColor.indexed(1));
      expect(lines[1].runs.single.style.foreground, const AnsiColor.indexed(1));
    },
  );
}
