import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:flutter_test/flutter_test.dart';

class AntiDriftViolation {
  const AntiDriftViolation({
    required this.filePath,
    required this.line,
    required this.column,
    required this.rule,
    required this.source,
  });

  final String filePath;
  final int line;
  final int column;
  final String rule;
  final String source;

  @override
  String toString() => '$filePath:$line:$column [$rule] $source';
}

const Set<String> _bannedColorTypes = <String>{
  'Color',
  'ColorSwatch',
  'MaterialColor',
  'MaterialAccentColor',
  'HSVColor',
  'HSLColor',
};

const Set<String> _bannedThemeTypes = <String>{'ThemeData'};

bool _isFlutterOrMaterialLibrary(LibraryElement? library) {
  if (library == null) return false;
  final uri = library.uri.toString();
  return uri.startsWith('dart:ui') ||
      uri.startsWith('package:flutter/') ||
      uri.startsWith('package:material_ui/');
}

bool _isColorsClassElement(Element? element) {
  if (element is! InterfaceElement) return false;
  if (element.name != 'Colors' && element.name != 'CupertinoColors') {
    return false;
  }
  return _isFlutterOrMaterialLibrary(element.library);
}

String? _bannedInterfaceName(Element? element) {
  if (element is! InterfaceElement) return null;
  final name = element.name;
  if (name == null) return null;
  if (!_isFlutterOrMaterialLibrary(element.library)) {
    return null;
  }
  if (_bannedColorTypes.contains(name) || _bannedThemeTypes.contains(name)) {
    return name;
  }
  return null;
}

String? _bannedTypeName(DartType? type) {
  if (type is! InterfaceType) return null;
  return _bannedInterfaceName(type.element);
}

class _AntiDriftAstVisitor extends RecursiveAstVisitor<void> {
  _AntiDriftAstVisitor(this.unitResult, this.filePath);

  final ResolvedUnitResult unitResult;
  final String filePath;
  final List<AntiDriftViolation> violations = <AntiDriftViolation>[];

  void _record(AstNode node, String rule) {
    final location = unitResult.lineInfo.getLocation(node.offset);
    violations.add(
      AntiDriftViolation(
        filePath: filePath,
        line: location.lineNumber,
        column: location.columnNumber,
        rule: rule,
        source: node.toSource(),
      ),
    );
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final banned = _bannedTypeName(node.staticType);
    if (banned != null) {
      _record(node, 'banned-constructor-$banned');
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    final banned =
        _bannedTypeName(node.constructorName.type.type) ??
        _bannedInterfaceName(node.constructorName.element?.enclosingElement);
    if (banned != null) {
      _record(node, 'banned-constructor-tearoff-$banned');
    }
    super.visitConstructorReference(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    final banned = _bannedInterfaceName(node.element?.enclosingElement);
    if (banned != null) {
      _record(node, 'banned-super-constructor-$banned');
    }
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    final banned = _bannedTypeName(node.staticType);
    if (banned != null) {
      _record(node, 'banned-dot-shorthand-constructor-$banned');
    }
    super.visitDotShorthandConstructorInvocation(node);
  }

  @override
  void visitDotShorthandInvocation(DotShorthandInvocation node) {
    final banned = _bannedTypeName(node.staticType);
    if (banned != null) {
      _record(node, 'banned-dot-shorthand-invocation-$banned');
    }
    super.visitDotShorthandInvocation(node);
  }

  @override
  void visitDotShorthandPropertyAccess(DotShorthandPropertyAccess node) {
    final banned = _bannedTypeName(node.staticType);
    if (banned != null && node.propertyName.name != 'transparent') {
      _record(node, 'banned-dot-shorthand-property-$banned');
    }
    super.visitDotShorthandPropertyAccess(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // Flag static factory/creator methods on Color/HSVColor/HSLColor/ThemeData
    // (including via typedef or import aliases) while allowing instance methods
    // like tokens.accent.withValues(...).
    final methodElement = node.methodName.element;
    if (methodElement is ExecutableElement && methodElement.isStatic) {
      final enclosingBanned = _bannedInterfaceName(
        methodElement.enclosingElement,
      );
      final returnBanned = _bannedTypeName(node.staticType);
      if (enclosingBanned != null && returnBanned != null) {
        _record(node, 'banned-static-method-$enclosingBanned');
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    final memberElement = node.identifier.element;
    final enclosingElement = memberElement?.enclosingElement;
    if ((_isColorsClassElement(node.prefix.element) ||
            _isColorsClassElement(enclosingElement)) &&
        node.identifier.name != 'transparent') {
      _record(node, 'banned-palette-Colors');
    } else if (memberElement is ExecutableElement &&
        memberElement.isStatic &&
        memberElement is! PropertyAccessorElement) {
      final banned = _bannedInterfaceName(enclosingElement);
      if (banned != null &&
          node.staticType is FunctionType &&
          _bannedTypeName((node.staticType as FunctionType).returnType) !=
              null) {
        _record(node, 'banned-static-tearoff-$banned');
      }
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    final enclosingElement = node.propertyName.element?.enclosingElement;
    if (_isColorsClassElement(enclosingElement) &&
        node.propertyName.name != 'transparent') {
      _record(node, 'banned-palette-Colors');
    }
    super.visitPropertyAccess(node);
  }
}

String _resolveDartSdkPath() {
  bool isValidSdk(String candidate) =>
      File('$candidate${Platform.pathSeparator}version').existsSync();

  final envDartSdk = Platform.environment['DART_SDK'];
  if (envDartSdk != null && isValidSdk(envDartSdk)) {
    return envDartSdk;
  }

  final envFlutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (envFlutterRoot != null) {
    final candidate = '$envFlutterRoot/bin/cache/dart-sdk';
    if (isValidSdk(candidate)) {
      return candidate;
    }
  }

  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 10; i++) {
    for (final suffix in const <String>[
      '',
      '/bin/cache/dart-sdk',
      '/cache/dart-sdk',
    ]) {
      final candidate = '${dir.path}$suffix';
      if (isValidSdk(candidate)) {
        return candidate;
      }
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }

  throw StateError(
    'Unable to locate Dart SDK directory from ${Platform.resolvedExecutable}',
  );
}

Future<List<AntiDriftViolation>> _scanUnit(
  AnalysisContextCollection collection,
  String path,
) async {
  final context = collection.contextFor(path);
  final result = await context.currentSession.getResolvedUnit(path);
  if (result is! ResolvedUnitResult) {
    fail('Failed to obtain ResolvedUnitResult for $path');
  }
  final compileErrors = result.diagnostics
      .where((d) => d.severity.name == 'ERROR')
      .toList();
  if (compileErrors.isNotEmpty) {
    fail('File $path has analyzer errors: $compileErrors');
  }
  final visitor = _AntiDriftAstVisitor(result, path);
  result.unit.accept(visitor);
  return visitor.violations;
}

void main() {
  final appRoot = Directory.current.absolute.path;
  final libRoot = '$appRoot/lib';
  final designSystemPrefix = '$libRoot/src/design_system/';
  final virtualFixturePath = '$libRoot/_anti_drift_fixture.dart';

  late OverlayResourceProvider resourceProvider;
  late AnalysisContextCollection collection;
  var overlayStamp = 1;

  setUpAll(() {
    resourceProvider = OverlayResourceProvider(
      PhysicalResourceProvider.INSTANCE,
    );
    collection = AnalysisContextCollection(
      includedPaths: <String>[libRoot],
      resourceProvider: resourceProvider,
      sdkPath: _resolveDartSdkPath(),
    );
  });

  tearDownAll(() async {
    await collection.dispose();
  });

  Future<List<AntiDriftViolation>> scanFixture(String source) async {
    resourceProvider.setOverlay(
      virtualFixturePath,
      content: source,
      modificationStamp: overlayStamp++,
    );
    final context = collection.contextFor(virtualFixturePath);
    context.changeFile(virtualFixturePath);
    await context.applyPendingFileChanges();
    return _scanUnit(collection, virtualFixturePath);
  }

  test(
    'all non-design-system files under app/lib pass anti-drift AST guard',
    () async {
      final libFiles =
          Directory(libRoot)
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('.dart'))
              .map((file) => file.absolute.path)
              .where((path) => !path.startsWith(designSystemPrefix))
              .toList()
            ..sort();

      expect(libFiles, isNotEmpty);
      final violations = <AntiDriftViolation>[];
      for (final path in libFiles) {
        violations.addAll(await _scanUnit(collection, path));
      }
      expect(
        violations,
        isEmpty,
        reason: 'Anti-drift violations found:\n${violations.join('\n')}',
      );
    },
  );

  test('anti-drift guard ignores comments, string literals, Colors.transparent, and theme tokens', () async {
    const source = '''
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_ui/material_ui.dart' as mui;

typedef Palette = Colors;

// Color(0xFF000000) Colors.red ThemeData() HSVColor.fromAHSV(1, 0, 1, 1)
/* HSLColor.fromAHSL(1, 0, 1, 0.5) Color.fromARGB(255, 1, 2, 3) */
class PositiveFixture extends StatelessWidget {
  const PositiveFixture({super.key});

  @override
  Widget build(BuildContext context) {
    const commentLike = 'Color(0xFF123456) Colors.deepPurple ThemeData.dark()';
    final tokens = context.herdrTheme;
    final theme = Theme.of(context);
    return Container(
      color: Colors.transparent,
      decoration: BoxDecoration(
        color: mui.Colors.transparent,
        border: Border.all(color: Palette.transparent),
      ),
      child: Text(
        commentLike,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: tokens.fg.withValues(alpha: 0.9),
        ),
      ),
    );
  }
}
''';

    final violations = await scanFixture(source);
    expect(violations, isEmpty);
  });

  group('anti-drift guard catches every banned color and ThemeData form', () {
    final cases = <String, String>{
      'Color(int)': '''
import 'package:material_ui/material_ui.dart';
Color bad() => const Color(0xFF112233);
''',
      'Color.from': '''
import 'package:material_ui/material_ui.dart';
Color bad() => const Color.from(alpha: 1, red: 0.2, green: 0.3, blue: 0.4);
''',
      'Color.fromARGB': '''
import 'package:material_ui/material_ui.dart';
Color bad() => const Color.fromARGB(255, 10, 20, 30);
''',
      'Color.fromRGBO': '''
import 'package:material_ui/material_ui.dart';
Color bad() => const Color.fromRGBO(10, 20, 30, 1.0);
''',
      'Color.alphaBlend': '''
import 'package:material_ui/material_ui.dart';
Color bad(Color a, Color b) => Color.alphaBlend(a, b);
''',
      'Color.new tear-off': '''
import 'package:material_ui/material_ui.dart';
Color bad() {
  final make = Color.new;
  return make(0xFF112233);
}
''',
      'Color.alphaBlend tear-off': '''
import 'package:material_ui/material_ui.dart';
Color bad(Color a, Color b) {
  final blend = Color.alphaBlend;
  return blend(a, b);
}
''',
      'Color subclass super(...)': '''
import 'package:material_ui/material_ui.dart';
class BadColor extends Color {
  const BadColor() : super(0xFF112233);
}
''',
      'typedef Color static alphaBlend': '''
import 'package:material_ui/material_ui.dart';
typedef MyColor = Color;
Color bad(Color a, Color b) => MyColor.alphaBlend(a, b);
''',
      'dot-shorthand .new typed as Color': '''
import 'package:material_ui/material_ui.dart';
Color bad() => .new(0xFF112233);
''',
      'dot-shorthand .from typed as Color': '''
import 'package:material_ui/material_ui.dart';
Color bad() => .from(alpha: 1, red: 0.2, green: 0.3, blue: 0.4);
''',
      'dot-shorthand .fromARGB typed as Color': '''
import 'package:material_ui/material_ui.dart';
Color bad() => .fromARGB(255, 1, 2, 3);
''',
      'Colors.red': '''
import 'package:material_ui/material_ui.dart';
Color bad() => Colors.red;
''',
      'typedef Palette = Colors; Palette.red': '''
import 'package:material_ui/material_ui.dart';
typedef Palette = Colors;
Color bad() => Palette.red;
''',
      'aliased mui.Colors.deepPurple': '''
import 'package:material_ui/material_ui.dart' as mui;
Color bad() => mui.Colors.deepPurple;
''',
      'HSVColor': '''
import 'package:material_ui/material_ui.dart';
HSVColor bad() => const HSVColor.fromAHSV(1, 180, 0.5, 0.5);
''',
      'HSLColor': '''
import 'package:material_ui/material_ui.dart';
HSLColor bad() => const HSLColor.fromAHSL(1, 180, 0.5, 0.5);
''',
      'ThemeData()': '''
import 'package:material_ui/material_ui.dart';
ThemeData bad() => ThemeData();
''',
      'ThemeData.dark()': '''
import 'package:material_ui/material_ui.dart';
ThemeData bad() => ThemeData.dark();
''',
      'ThemeData.dark tear-off': '''
import 'package:material_ui/material_ui.dart';
ThemeData bad() {
  final makeTheme = ThemeData.dark;
  return makeTheme();
}
''',
      'dot-shorthand ThemeData .dark()': '''
import 'package:material_ui/material_ui.dart';
ThemeData bad() => .dark();
''',
      'string interpolation executing Color(...)': '''
import 'package:material_ui/material_ui.dart';
String bad() => '\${const Color(0xFF000000)}';
''',
    };

    for (final entry in cases.entries) {
      test('rejects ${entry.key}', () async {
        final violations = await scanFixture(entry.value);
        expect(
          violations,
          isNotEmpty,
          reason: 'Expected ${entry.key} to trigger an anti-drift violation',
        );
      });
    }
  });
}
