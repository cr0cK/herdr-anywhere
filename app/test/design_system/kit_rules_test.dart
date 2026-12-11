// Code twins of the checked kit rules (`docs/specs/mockups/kit.js`, `K.rules`).
// One test per rule; each rule's static half runs a pure function over source
// text, so a `*breach*` test feeds it the sample the kit check would flag and
// proves the twin fails on it. Widget halves pump the real component.
//
// Not covered here by design: *Key chips* (TRM's), *One header model*,
// *A selected state*, *Screen-wide actions* (review rules, no check).
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

// ---------------------------------------------------------------- AST scan

class _PieceCollector extends RecursiveAstVisitor<void> {
  _PieceCollector(this.out);
  final List<AstNode> out;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.name.lexeme != 'build') out.add(node);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    out.add(node);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    out.add(node);
    super.visitVariableDeclaration(node);
  }
}

/// Whether the name [use] spells is declared by a scope the use sits in: a
/// parameter of an enclosing function or closure, or a local of an enclosing
/// block. A declaration in a sibling block, or a closure's own parameter
/// seen from outside the closure, hides nothing.
bool _shadowedAt(SimpleIdentifier use) {
  final name = use.name;
  for (AstNode? n = use.parent; n != null; n = n.parent) {
    final FormalParameterList? params = switch (n) {
      FunctionExpression() => n.parameters,
      MethodDeclaration() => n.parameters,
      FunctionDeclaration() => n.functionExpression.parameters,
      _ => null,
    };
    if (params != null &&
        params.parameters.any((p) => p.name?.lexeme == name)) {
      return true;
    }
    if (n is Block) {
      for (final st in n.statements) {
        if (st is VariableDeclarationStatement &&
            st.variables.variables.any((v) => v.name.lexeme == name)) {
          return true;
        }
      }
    }
  }
  return false;
}

AstNode? _enclosingFunction(AstNode n) {
  for (AstNode? p = n.parent; p != null; p = p.parent) {
    if (p is MethodDeclaration || p is FunctionDeclaration) return p;
  }
  return null;
}

bool _within(AstNode n, AstNode ancestor) {
  for (AstNode? p = n.parent; p != null; p = p.parent) {
    if (identical(p, ancestor)) return true;
  }
  return false;
}

class _AssignNodes extends RecursiveAstVisitor<void> {
  _AssignNodes(this.out);
  final List<AssignmentExpression> out;

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    out.add(node);
    super.visitAssignmentExpression(node);
  }
}

class _IdentNodes extends RecursiveAstVisitor<void> {
  _IdentNodes(this.out);
  final List<SimpleIdentifier> out;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    out.add(node);
  }
}

class _Call {
  _Call(
    this.name,
    this.args,
    this.node,
    this.path,
    this.line,
    this.classes,
    this.ancestors,
  );
  final String name;
  final List<Argument> args;
  final AstNode node;
  final String path;
  final int line;
  final List<String> classes;
  final List<String> ancestors;

  Expression? named(String label) {
    for (final a in args) {
      if (a is NamedArgument && a.name.lexeme == label) {
        return a.argumentExpression;
      }
    }
    return null;
  }

  String get at => '$path:$line';
}

class _Lit {
  _Lit(this.value, this.path, this.line, this.semanticLabel);
  final String value;
  final String path;
  final int line;
  final bool semanticLabel;
  String get at => '$path:$line';
}

class _Ref {
  _Ref(this.text, this.path, this.line, this.classes);
  final String text;
  final String path;
  final int line;
  final List<String> classes;
  String get at => '$path:$line';
}

class _Scan extends RecursiveAstVisitor<void> {
  _Scan(this.path, this.lineOf);
  final String path;
  final int Function(int offset) lineOf;
  final calls = <_Call>[];
  final literals = <_Lit>[];
  final refs = <_Ref>[];
  final _classes = <String>[];
  final _callStack = <String>[];

  void _scope(String name, void Function() visit) {
    _classes.add(name);
    visit();
    _classes.removeLast();
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) => _scope(
    node.namePart.typeName.lexeme,
    () => super.visitClassDeclaration(node),
  );

  @override
  void visitEnumDeclaration(EnumDeclaration node) => _scope(
    node.namePart.typeName.lexeme,
    () => super.visitEnumDeclaration(node),
  );

  void _call(
    AstNode node,
    String name,
    List<Argument> args,
    void Function() visit,
  ) {
    calls.add(
      _Call(
        name,
        args,
        node,
        path,
        lineOf(node.offset),
        List.of(_classes),
        List.of(_callStack),
      ),
    );
    _callStack.add(name);
    visit();
    _callStack.removeLast();
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final type = node.constructorName.type.name.lexeme;
    if (node.constructorName.name == null) {
      _call(
        node,
        type,
        node.argumentList.arguments.toList(),
        () => super.visitInstanceCreationExpression(node),
      );
    } else {
      super.visitInstanceCreationExpression(node);
    }
  }

  // Unresolved parsing reads `Banner(...)` (no `new`/`const`) as a method call.
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    if (node.target == null &&
        name.isNotEmpty &&
        name[0].toUpperCase() == name[0] &&
        name[0].toLowerCase() != name[0]) {
      _call(
        node,
        name,
        node.argumentList.arguments.toList(),
        () => super.visitMethodInvocation(node),
      );
    } else {
      super.visitMethodInvocation(node);
    }
  }

  bool _inSemanticLabel(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is NamedArgument && n.name.lexeme == 'semanticLabel') return true;
    }
    return false;
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    literals.add(
      _Lit(node.value, path, lineOf(node.offset), _inSemanticLabel(node)),
    );
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    literals.add(
      _Lit(node.value, path, lineOf(node.offset), _inSemanticLabel(node)),
    );
    super.visitInterpolationString(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    refs.add(
      _Ref(
        '${node.prefix.name}.${node.identifier.name}',
        path,
        lineOf(node.offset),
        List.of(_classes),
      ),
    );
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    refs.add(_Ref(node.name, path, lineOf(node.offset), List.of(_classes)));
    super.visitSimpleIdentifier(node);
  }
}

_Scan _scanSource(String source, String path) {
  final r = parseString(content: source, path: path, throwIfDiagnostics: false);
  final scan = _Scan(path, (o) => r.lineInfo.getLocation(o).lineNumber);
  r.unit.accept(scan);
  return scan;
}

/// Every Dart file of `app/lib`, scanned (path relative, `/`-separated).
final List<_Scan> _lib = () {
  final files =
      Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return [for (final f in files) _scanSource(f.readAsStringSync(), f.path)];
}();

bool _inDesignSystem(String path) => path.contains('lib/src/design_system/');

List<_Call> _libCalls(String name) => [
  for (final s in _lib) ...s.calls.where((c) => c.name == name),
];

void _expectNone(Iterable<String> breaches, String why) {
  expect(breaches.toList(), isEmpty, reason: '$why:\n${breaches.join('\n')}');
}

// -------------------------------------------------------------- rule twins

/// *An icon is the HerdrIcon component*: `Icon(` outside `HerdrIcon`.
List<String> rawIconBreaches(String source, String path) {
  final s = _scanSource(source, path);
  return [
    for (final c in s.calls)
      if (c.name == 'Icon' && !c.classes.contains('HerdrIcon'))
        'raw Icon( at ${c.at}',
    for (final r in s.refs)
      if (r.text == 'IconButton' || r.text == 'HerdrIconButton')
        '${r.text} at ${r.at}',
  ];
}

/// *Keep primary actions on the right*: in an action row (`actions:` /
/// `footerActions:` list, or a `*FooterActions` function's returned list) the
/// accent `HerdrPrimaryButton`, when present, is the last button (a primary
/// followed by any button, a second primary included, is a breach).
List<String> primaryNotLastBreaches(String source, String path) {
  final r = parseString(content: source, path: path, throwIfDiagnostics: false);
  final lists = <ListLiteral>[];
  r.unit.accept(_ActionLists(lists));
  final out = <String>[];
  for (final list in lists) {
    final order = _PrimaryButtonOrder();
    list.accept(order);
    if (order.hasBreach) {
      out.add(
        'primary button not last at '
        '$path:${r.lineInfo.getLocation(list.offset).lineNumber}',
      );
    }
  }
  return out;
}

bool _isButton(String n) => n.startsWith('Herdr') && n.endsWith('Button');

class _ActionLists extends RecursiveAstVisitor<void> {
  _ActionLists(this.out);
  final List<ListLiteral> out;

  @override
  void visitNamedArgument(NamedArgument node) {
    final label = node.name.lexeme;
    final value = node.argumentExpression;
    if ((label == 'actions' || label == 'footerActions') &&
        value is ListLiteral) {
      out.add(value);
    }
    super.visitNamedArgument(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final fn = _enclosingFunction(node);
    if (fn is MethodDeclaration &&
        fn.name.lexeme.endsWith('FooterActions') &&
        node.expression is ListLiteral) {
      out.add(node.expression as ListLiteral);
    }
    super.visitReturnStatement(node);
  }
}

class _PrimaryButtonOrder extends RecursiveAstVisitor<void> {
  bool _seenPrimary = false;
  bool hasBreach = false;

  // Both branches start from the same prefix. A later element can follow
  // either branch, so it can follow a primary from either one.
  @override
  void visitIfElement(IfElement node) {
    final beforeBranches = _seenPrimary;
    node.thenElement.accept(this);
    final afterThen = _seenPrimary;
    _seenPrimary = beforeBranches;
    node.elseElement?.accept(this);
    _seenPrimary = _seenPrimary || afterThen;
  }

  void _visitButtonName(String name) {
    if (!_isButton(name)) return;
    hasBreach = hasBreach || _seenPrimary;
    _seenPrimary = _seenPrimary || name == 'HerdrPrimaryButton';
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _visitButtonName(node.constructorName.type.name.lexeme);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) _visitButtonName(node.methodName.name);
    super.visitMethodInvocation(node);
  }
}

/// Exactly the kit's `GLYPH`.
final RegExp _glyph = RegExp('[‹›▸▾▴◂⤢×→←↵⇄↑↓⋮]');

/// Files whose literals may carry glyphs: terminal output and `pane.read`
/// text arrive at runtime, not as source literals, so none today.
const Set<String> _glyphAllowedPaths = <String>{};

/// *An icon is the HerdrIcon component*: an icon glyph in any StringLiteral
/// (not only `Text`), except a `semanticLabel`.
List<String> glyphLiteralBreaches(String source, String path) {
  if (_glyphAllowedPaths.any(path.endsWith)) return const [];
  return [
    for (final l in _scanSource(source, path).literals)
      if (!l.semanticLabel && _glyph.hasMatch(l.value))
        'glyph literal "${l.value}" at ${l.at}',
  ];
}

/// *Icons come in two sizes*: `l` (20dp) only in `HerdrBackButton`. Besides
/// `HerdrIconSize.l` / `HerdrSizes.iconL` it catches the dot shorthand `.l`
/// and any `HerdrIcon(size:)` that is not literally `s` (a variable could hide
/// an `l`).
List<String> iconSizeBreaches(String source, String path) {
  final s = _scanSource(source, path);
  return [
    for (final r in s.refs)
      if ((r.text == 'HerdrIconSize.l' || r.text == 'HerdrSizes.iconL') &&
          !r.classes.contains('HerdrBackButton') &&
          !r.classes.contains('HerdrIcon') &&
          !r.classes.contains('HerdrIconSize'))
        '${r.text} at ${r.at}',
    for (final c in s.calls)
      if (c.name == 'HerdrIcon' &&
          !c.classes.contains('HerdrBackButton') &&
          c.named('size') != null &&
          !const {
            'HerdrIconSize.s',
            '.s',
          }.contains(c.named('size')!.toSource()))
        'HerdrIcon(size: ${c.named('size')!.toSource()}) at ${c.at}',
  ];
}

const _caretNames = {
  'HerdrIconName.caretRight',
  'HerdrIconName.caretDown',
  'HerdrIconName.caretUp',
};
const _cueNames = {
  ..._caretNames,
  'HerdrIconName.close',
  'HerdrIconName.openInFull',
};

/// *An arrow inside a text label*: a call with `icon:` and `label:` takes a
/// `caret-*` (cue / inline CLI button also `close`, `open-in-full`).
List<String> labelArrowBreaches(String source, String path) {
  final s = _scanSource(source, path);
  return [
    for (final c in s.calls)
      if (c.named('icon') != null && c.named('label') != null)
        if (!(['HerdrActionCue', 'HerdrInlineCliButton'].contains(c.name)
                    ? _cueNames
                    : _caretNames)
                .contains(c.named('icon')!.toSource()) &&
            c.named('icon')!.toSource() != 'null')
          '${c.name}(icon: ${c.named('icon')!.toSource()}) at ${c.at}',
  ];
}

/// *Banners are never full-bleed*: outside `design_system/`, a `HerdrBanner`
/// carries a literal `inset` 12 | 8, unless a `Padding` or a
/// `HerdrModalDialog` is one of its lexical ancestors (the kit's
/// `!el.closest('x-padding, x-herdr-modal-dialog')`). A non-literal `inset:`
/// could evaluate to 0, so it does not count. A banner built in a helper
/// method has no lexical ancestor: it is padded only when a `Padding` of the
/// same class has a call to that helper in its subtree (an actual ancestor of
/// the helper's result, never a class-wide padding).
List<String> bannerBreaches(
  String source,
  String path, {
  List<String> otherSources = const [],
}) {
  if (_inDesignSystem(path)) return const [];
  final s = _scanSource(source, path);
  // A literal 8 | 12, or a local bound to `cond ? 8 : 12` style literals only.
  bool bleeds(_Call c) {
    final src = c.named('inset')?.toSource() ?? '';
    final n = double.tryParse(src);
    if (n != null) return n != 8 && n != 12;
    if (!RegExp(r'^\w+$').hasMatch(src)) return true;
    final fn = _enclosingFunction(c.node);
    final pieces = <AstNode>[];
    fn?.visitChildren(_PieceCollector(pieces));
    // The local this use resolves to: declared in a block the use sits in
    // (a same-named local of a sibling block, or a parameter, is not it).
    final decl = pieces.whereType<VariableDeclaration>().where((v) {
      if (v.name.lexeme != src) return false;
      if (v.parent?.parent is! VariableDeclarationStatement) return false;
      final scope = v.thisOrAncestorOfType<Block>();
      return scope != null && _within(c.node, scope);
    }).firstOrNull;
    const ok = r'(8|12)(\.0)?';
    if (decl == null ||
        !RegExp('^\\w+ = [^?]+\\? $ok : $ok\$')
            .hasMatch(decl.toSource().replaceAll(RegExp(r'\s+'), ' '))) {
      return true;
    }
    // A later assignment to the local must stay on 8 | 12 too.
    final assigns = <AssignmentExpression>[];
    fn!.accept(_AssignNodes(assigns));
    return assigns.any((a) {
      final l = a.leftHandSide;
      // `inset -= 8` is arithmetic on the local, never a literal 8 | 12.
      if (l is SimpleIdentifier && l.name == src && a.operator.lexeme != '=') {
        return true;
      }
      return l is SimpleIdentifier &&
          l.name == src &&
          !RegExp('^($ok|[^?]+\\? $ok : $ok)\$')
              .hasMatch(a.rightHandSide.toSource());
    });
  }

  bool helperPadded(_Call c) {
    final cls = c.node.thisOrAncestorOfType<ClassDeclaration>();
    final root = c.node.root as CompilationUnit;
    // Declarations a banner can hide in: methods (class scope) and locals
    // (scoped to their enclosing method), found on the AST, never by text.
    final pieces = <AstNode>[];
    cls?.visitChildren(_PieceCollector(pieces));
    // Top-level functions wrap banners too (and so do their locals).
    for (final d in root.declarations.whereType<FunctionDeclaration>()) {
      pieces.add(d);
      d.visitChildren(_PieceCollector(pieces));
    }
    String nameOf(AstNode n) => n is MethodDeclaration
        ? n.name.lexeme
        : n is FunctionDeclaration
        ? n.name.lexeme
        : (n as VariableDeclaration).name.lexeme;
    final idents = <SimpleIdentifier>[];
    // Every reference in the file, whatever class it sits in (`A().banner()`).
    root.accept(_IdentNodes(idents));
    // A public helper is also used from other files (`app/lib`): those uses
    // count too, each padded on its own.
    for (final other in otherSources) {
      parseString(
        content: other,
        throwIfDiagnostics: false,
      ).unit.accept(_IdentNodes(idents));
    }
    // Every use of a piece (the kit's `closest()` runs per element, so each
    // use of a helper must itself be padded, not just one of them).
    bool isLocal(AstNode piece) =>
        piece is VariableDeclaration &&
        piece.parent?.parent is VariableDeclarationStatement;
    // A reference resolved by scope: a local only inside its block; a member
    // or function by name, unless a same-name local or parameter of the
    // enclosing function shadows it; never a label, a constructor
    // initializer's field name, or a declaration.
    bool refersTo(SimpleIdentifier i, AstNode piece) {
      final p = i.parent;
      if (p is Label || p is ConstructorFieldInitializer) return false;
      final member =
          (p is PrefixedIdentifier && identical(p.identifier, i)) ||
          (p is PropertyAccess && identical(p.propertyName, i)) ||
          (p is MethodInvocation &&
              identical(p.methodName, i) &&
              p.target != null);
      if (isLocal(piece)) {
        final scope = piece.thisOrAncestorOfType<Block>();
        return !member && scope != null && _within(i, scope);
      }
      if (member) return true;
      final fn = _enclosingFunction(i);
      if (fn == null) return true;
      return !_shadowedAt(i) || identical(fn, piece);
    }

    List<SimpleIdentifier> usesOf(AstNode piece) => [
      for (final i in idents)
        if (i.name == nameOf(piece) && refersTo(i, piece)) i,
    ];
    bool isPaddingNode(AstNode n) =>
        (n is InstanceCreationExpression &&
            const {
              'Padding',
              'HerdrModalDialog',
            }.contains(n.constructorName.type.name.lexeme)) ||
        (n is MethodInvocation &&
            n.target == null &&
            const {'Padding', 'HerdrModalDialog'}.contains(n.methodName.name));

    final padded = <AstNode>{};
    bool usePadded(AstNode use) {
      for (AstNode? n = use.parent; n != null; n = n.parent) {
        if (isPaddingNode(n)) return true;
        if ((n is MethodDeclaration && n.name.lexeme != 'build' ||
                n is FunctionDeclaration ||
                n is VariableDeclaration) &&
            padded.contains(n)) {
          return true;
        }
      }
      return false;
    }

    var grew = true;
    while (grew) {
      grew = false;
      for (final piece in pieces) {
        if (padded.contains(piece)) continue;
        final uses = usesOf(piece).where(
          // The declaration's own name is a token, never an identifier node,
          // but a local's initializer can mention the name; skip self-uses.
          (u) => !_within(u, piece),
        );
        if (uses.isNotEmpty && uses.every(usePadded)) {
          padded.add(piece);
          grew = true;
        }
      }
    }
    for (AstNode? n = c.node.parent; n != null; n = n.parent) {
      if (isPaddingNode(n)) return true;
      if ((n is MethodDeclaration && n.name.lexeme != 'build' ||
              n is FunctionDeclaration ||
              n is VariableDeclaration) &&
          padded.contains(n)) {
        return true;
      }
    }
    return false;
  }

  return [
    for (final c in s.calls)
      if (c.name == 'HerdrBanner' &&
          !c.ancestors.any(const {'Padding', 'HerdrModalDialog'}.contains) &&
          !helperPadded(c) &&
          bleeds(c))
        'HerdrBanner without inset 12|8 at ${c.at}',
  ];
}

/// *The top bar*: every `HerdrBackButton` outside `design_system/` is the
/// first element of a `HerdrTopBar`'s `leading:` list (back is the first cell).
List<String> topBarBreaches(String source, String path) {
  if (_inDesignSystem(path)) return const [];
  final s = _scanSource(source, path);
  final out = <String>[];
  for (final c in s.calls.where((c) => c.name == 'HerdrBackButton')) {
    AstNode child = c.node;
    AstNode? list = c.node.parent;
    while (list != null && list is! ListLiteral) {
      child = list;
      list = list.parent;
    }
    final named = list?.parent;
    final ok =
        list is ListLiteral &&
        list.elements.isNotEmpty &&
        identical(list.elements.first, child) &&
        named is NamedArgument &&
        named.name.lexeme == 'leading' &&
        _enclosingCall(named) == 'HerdrTopBar';
    if (!ok) {
      out.add('HerdrBackButton not first of HerdrTopBar.leading at ${c.at}');
    }
  }
  return out;
}

String? _enclosingCall(AstNode n) {
  for (AstNode? p = n.parent; p != null; p = p.parent) {
    if (p is InstanceCreationExpression) {
      return p.constructorName.type.name.lexeme;
    }
    if (p is MethodInvocation && p.target == null) return p.methodName.name;
  }
  return null;
}

/// *A feed sheet runs from its open tab*: `fullHeight: false` is the legacy
/// content-height sheet; and no CLOSE button in a file that opens a sheet.
List<String> feedSheetBreaches(String source, String path) {
  if (_inDesignSystem(path)) return const [];
  final s = _scanSource(source, path);
  final hasSheet = s.calls.any((c) => c.name == 'HerdrTopSheet');
  return [
    for (final c in s.calls) ...[
      if (c.name == 'HerdrTopSheet' &&
          c.named('fullHeight') != null &&
          c.named('fullHeight')!.toSource() != 'true')
        'HerdrTopSheet(fullHeight: ${c.named('fullHeight')!.toSource()}) at ${c.at}',
      if (hasSheet &&
          const {
            'HerdrPrimaryButton',
            'HerdrSecondaryButton',
            'HerdrDangerButton',
          }.contains(c.name) &&
          RegExp(r'^close$', caseSensitive: false).hasMatch(
            (c.named('label') is SimpleStringLiteral
                ? (c.named('label')! as SimpleStringLiteral).value
                : ''),
          ))
        'CLOSE button next to a sheet at ${c.at}',
    ],
  ];
}

/// *A modal carries no status badge*: no `badge*` argument at a
/// `HerdrModalDialog`.
List<String> modalBadgeBreaches(String source, String path) {
  final s = _scanSource(source, path);
  return [
    for (final c in s.calls)
      if (c.name == 'HerdrModalDialog')
        for (final a in c.args)
          if (a is NamedArgument &&
              a.name.lexeme.toLowerCase().contains('badge'))
            '${a.name.lexeme} at ${c.at}',
  ];
}

/// *A read-only field shows only the read-only variant*: no `FIXED` /
/// `READ-ONLY` tag text in `trailingTag:` / `badgeText:`.
List<String> readOnlyTagBreaches(String source, String path) {
  final s = _scanSource(source, path);
  return [
    for (final c in s.calls)
      for (final label in const ['trailingTag', 'badgeText'])
        if (c.named(label) is SimpleStringLiteral &&
            RegExp(
              r'^\s*(fixed|read[- ]?only)\s*$',
              caseSensitive: false,
            ).hasMatch((c.named(label)! as SimpleStringLiteral).value))
          '$label: ${c.named(label)!.toSource()} at ${c.at}',
  ];
}

/// *Every icon-only button is the borderless icon cell*: an inline CLI button
/// with an icon and an empty label.
List<String> iconOnlyButtonBreaches(String source, String path) {
  final s = _scanSource(source, path);
  return [
    for (final c in s.calls)
      if (c.name == 'HerdrInlineCliButton' &&
          c.named('icon') != null &&
          c.named('icon')!.toSource() != 'null' &&
          (c.named('label') is SimpleStringLiteral &&
              (c.named('label')! as SimpleStringLiteral).value.trim().isEmpty))
        'icon-only HerdrInlineCliButton at ${c.at}',
  ];
}

// ------------------------------------------------------------ widget helpers

const _phones = <Size>[Size(390, 780), Size(844, 390)];

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(390, 780),
  bool dark = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? HerdrTheme.dark() : HerdrTheme.light(),
      home: Scaffold(body: child),
    ),
  );
}

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = await File('assets/fonts/$f').readAsBytes();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('Inter', ['Inter-Bold.ttf', 'Inter-Regular.ttf']);
  await load('JetBrains Mono', [
    'JetBrainsMonoNL-Regular.ttf',
    'JetBrainsMonoNL-SemiBold.ttf',
    'JetBrainsMonoNL-Bold.ttf',
  ]);
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    final otf = File(
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (otf.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(otf.readAsBytesSync())));
      await loader.load();
    }
  }
}

/// Ink bounds (dp) of [child] drawn black on white at [dpr].
Future<Size> _ink(WidgetTester tester, Widget child, double dpr) async {
  final key = GlobalKey();
  tester.view.physicalSize = const Size(200, 200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: HerdrTheme.light(),
      home: Scaffold(
        backgroundColor: const Color(0xFFFFFFFF),
        body: Center(
          child: RepaintBoundary(
            key: key,
            child: ColoredBox(
              color: const Color(0xFFFFFFFF),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: IconTheme(
                  data: const IconThemeData(color: Color(0xFF000000)),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  final size = await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: dpr);
    final data = (await image.toByteData())!;
    var minX = image.width, minY = image.height, maxX = -1, maxY = -1;
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final i = (y * image.width + x) * 4;
        final lum =
            (data.getUint8(i) + data.getUint8(i + 1) + data.getUint8(i + 2)) /
            3;
        if (lum < 128) {
          minX = math.min(minX, x);
          maxX = math.max(maxX, x);
          minY = math.min(minY, y);
          maxY = math.max(maxY, y);
        }
      }
    }
    return Size((maxX - minX + 1) / dpr, (maxY - minY + 1) / dpr);
  });
  return size!;
}

double _channel(double c) =>
    c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color c) =>
    0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);

double _contrast(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Capital height (dp) of a TrueType font at [size], from its `OS/2` table.
double _capHeight(String path, double size) {
  final d = ByteData.sublistView(File(path).readAsBytesSync());
  final tables = d.getUint16(4);
  int? os2, head;
  for (var i = 0; i < tables; i++) {
    final o = 12 + i * 16;
    final tag = String.fromCharCodes([
      for (var k = 0; k < 4; k++) d.getUint8(o + k),
    ]);
    if (tag == 'OS/2') os2 = d.getUint32(o + 8);
    if (tag == 'head') head = d.getUint32(o + 8);
  }
  final unitsPerEm = d.getUint16(head! + 18);
  return d.getInt16(os2! + 88) / unitsPerEm * size;
}

void main() {
  setUpAll(_loadFonts);

  group('Type: three sizes only', () {
    test('HerdrThemeTokens defines exactly textS/M/L + monoS/M/L as TextStyle fields', () {
      final unit = parseString(
        content: File('lib/src/design_system/herdr_theme.dart')
            .readAsStringSync(),
      ).unit;
      final cls = unit.declarations.whereType<ClassDeclaration>().firstWhere(
        (c) => c.namePart.typeName.lexeme == 'HerdrThemeTokens',
      );
      final fields = <String>{
        for (final m in cls.body.members.whereType<FieldDeclaration>())
          if (!m.isStatic && m.fields.type?.toSource() == 'TextStyle')
            for (final v in m.fields.variables) v.name.lexeme,
      };
      expect(fields, {'textS', 'textM', 'textL', 'monoS', 'monoM', 'monoL'});
    });

    test('every token style is 11 / 13 / 15, light and dark', () {
      for (final t in [HerdrThemeTokens.dark(), HerdrThemeTokens.light()]) {
        expect([t.textS, t.monoS].map((s) => s.fontSize), [11, 11]);
        expect([t.textM, t.monoM].map((s) => s.fontSize), [13, 13]);
        expect([t.textL, t.monoL].map((s) => s.fontSize), [15, 15]);
        for (final s in [
          t.monoBody,
          t.monoBox,
          t.textBarTitle,
          t.textTerminal,
          t.textTerminalMeta,
        ]) {
          expect({11.0, 13.0, 15.0}, contains(s.fontSize));
        }
      }
    });

    testWidgets('every text drawn by the primitives is 11, 13 or 15', (
      tester,
    ) async {
      await _pump(
        tester,
        SingleChildScrollView(
          child: Column(
            children: [
              HerdrPrimaryButton(label: 'OK', onPressed: () {}),
              HerdrSecondaryButton(label: 'CANCEL', onPressed: () {}),
              HerdrInlineCliButton(label: 'MORE', onPressed: () {}),
              const HerdrChip(label: 'host', value: 'a'),
              const HerdrStatusPill(tone: HerdrTone.ok, label: 'OK'),
              const HerdrBanner(tone: HerdrTone.warn, title: 'T', message: 'm'),
              const HerdrTextField(label: 'Name'),
              const HerdrReadOnlyBadge(fieldLabel: 'Pwd', label: 'saved'),
              HerdrTopBar(
                leading: [HerdrBackButton(onPressed: () {})],
                title: const HerdrBarTitle('TITLE'),
                trailing: [HerdrPopoverButton(label: 'ALL', onPressed: () {})],
              ),
            ],
          ),
        ),
      );
      final sizes = <double>{};
      for (final e in find.byType(RichText).evaluate()) {
        final p = e.renderObject! as RenderParagraph;
        p.text.visitChildren((span) {
          if (span is TextSpan &&
              span.text != null &&
              span.style?.fontFamily != 'MaterialIcons') {
            sizes.add(span.style?.fontSize ?? 14);
          }
          return true;
        });
      }
      expect(sizes, isNotEmpty);
      expect(
        {11.0, 13.0, 15.0}.containsAll(sizes),
        isTrue,
        reason: 'font sizes $sizes',
      );
    });
  });

  group('An icon is the HerdrIcon component', () {
    test('no Icon( or IconButton outside HerdrIcon in app/lib', () {
      _expectNone([
        for (final s in _lib)
          ...rawIconBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'raw icon widgets');
    });

    test('no icon glyph character in any StringLiteral of app/lib', () {
      _expectNone([
        for (final s in _lib)
          ...glyphLiteralBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'icon glyph literals');
    });

    test('the twin fails on the breach (raw Icon, glyph in a non-Text literal, allowed semanticLabel)', () {
      expect(
        rawIconBreaches('class A { w() => Icon(Icons.close); }', 'lib/a.dart'),
        isNotEmpty,
      );
      expect(
        rawIconBreaches(
          'class HerdrIcon { w() => Icon(Icons.close); }',
          'lib/a.dart',
        ),
        isEmpty,
      );
      expect(
        rawIconBreaches('class A { w() => HerdrIconButton(); }', 'lib/a.dart'),
        isNotEmpty,
      );
      for (final g in '‹›▸▾▴◂⤢×→←↵⇄↑↓⋮'.split('')) {
        expect(
          glyphLiteralBreaches("const s = 'x $g';", 'lib/a.dart'),
          isNotEmpty,
          reason: g,
        );
        expect(
          glyphLiteralBreaches("final l = ['a', 'b' 'pre $g'];", 'lib/a.dart'),
          isNotEmpty,
          reason: g,
        );
        expect(
          glyphLiteralBreaches(
            "final t = Tooltip(message: 'a\${b}$g');",
            'lib/a.dart',
          ),
          isNotEmpty,
          reason: g,
        );
        expect(
          glyphLiteralBreaches(
            "final w = Foo(semanticLabel: 'a $g');",
            'lib/a.dart',
          ),
          isEmpty,
          reason: g,
        );
      }
      expect(
        glyphLiteralBreaches("const s = 'a - b ✓';", 'lib/a.dart'),
        isEmpty,
      );
      expect(
        glyphLiteralBreaches('// ▸ comment\nconst s = 1;', 'lib/a.dart'),
        isEmpty,
      );
    });
  });

  group('Icons come in two sizes', () {
    test('HerdrIconSize is exactly s (16) and l (20)', () {
      expect(HerdrIconSize.values.map((v) => v.name), ['s', 'l']);
      expect(HerdrIconSize.s.dimension, 16);
      expect(HerdrIconSize.l.dimension, 20);
    });

    testWidgets('a HerdrIcon is 16dp by default, 20dp only at size l', (
      tester,
    ) async {
      await _pump(
        tester,
        const Column(
          children: [
            HerdrIcon(HerdrIconName.close, key: ValueKey('s')),
            HerdrIcon(
              HerdrIconName.chevronLeft,
              size: HerdrIconSize.l,
              key: ValueKey('l'),
            ),
          ],
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('s'))),
        const Size(16, 16),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('l'))),
        const Size(20, 20),
      );
    });

    testWidgets('the back button is the l icon', (tester) async {
      await _pump(tester, HerdrBackButton(onPressed: () {}));
      final icon = tester.widget<HerdrIcon>(
        find.descendant(
          of: find.byType(HerdrBackButton),
          matching: find.byType(HerdrIcon),
        ),
      );
      expect(icon.size, HerdrIconSize.l);
    });

    test('the twin catches the .l shorthand and non-literal sizes', () {
      expect(
        iconSizeBreaches(
          'class A { w() => HerdrIcon(n, size: .l); }',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        iconSizeBreaches(
          'class A { w() => HerdrIcon(n, size: s); }',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        iconSizeBreaches(
          'class A { w() => HerdrIcon(n, size: .s); }',
          'lib/a.dart',
        ),
        isEmpty,
      );
      expect(
        feedSheetBreaches(
          'class A { w() => HerdrTopSheet(header: h, body: b, fullHeight: x); }',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
    });

    test('size l is referenced only by HerdrBackButton in app/lib', () {
      _expectNone([
        for (final s in _lib)
          ...iconSizeBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'size-icon-l outside the back button');
      expect(
        iconSizeBreaches(
          'class A { w() => HerdrIcon(n, size: HerdrIconSize.l); }',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        iconSizeBreaches(
          'class A { w() => HerdrIcon(n, size: HerdrSizes.iconL); }',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        iconSizeBreaches(
          'class HerdrBackButton { w() => HerdrIcon(n, size: HerdrIconSize.l); }',
          'lib/a.dart',
        ),
        isEmpty,
      );
    });
  });

  group('An arrow inside a text label', () {
    test('a label with an icon takes a caret-* (cue / inline CLI: also close, open-in-full)', () {
      _expectNone([
        for (final s in _lib)
          ...labelArrowBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'stroked icon inside a label');
      expect(
        labelArrowBreaches(
          "class A { w() => HerdrPrimaryButton(label: 'GO', icon: HerdrIconName.chevronRight); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        labelArrowBreaches(
          "class A { w() => HerdrInlineCliButton(label: 'GO', icon: HerdrIconName.arrowRight); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        labelArrowBreaches(
          "class A { w() => HerdrInlineCliButton(label: 'GO', icon: HerdrIconName.close); }",
          'lib/a.dart',
        ),
        isEmpty,
      );
      expect(
        labelArrowBreaches(
          "class A { w() => HerdrPrimaryButton(label: 'GO', icon: HerdrIconName.close); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
    });

    test(
      'the cue and inline CLI button refuse a stroked chevron at construction',
      () {
        expect(
          () => HerdrInlineCliButton(
            label: 'GO',
            onPressed: () {},
            icon: HerdrIconName.chevronRight,
          ),
          throwsAssertionError,
        );
        expect(
          () => HerdrActionCue(label: 'GO', icon: HerdrIconName.chevronRight),
          throwsAssertionError,
        );
      },
    );

    testWidgets(
      'caret-* base equals the label capital height (+-1 physical px at 4x)',
      (tester) async {
        // The labels with a caret are monoS: JetBrains Mono 11 bold; its capital
        // height comes from the bundled font's own OS/2 sCapHeight.
        const dpr = 4.0;
        const onePx = 1 / dpr;
        final capHeight = _capHeight(
          'assets/fonts/JetBrainsMonoNL-Bold.ttf',
          11,
        );
        final cap = Size(capHeight, capHeight);
        Future<Size> caret(HerdrIconName n) =>
            _ink(tester, HerdrIcon(n, tone: HerdrIconTone.fg), dpr);
        final right = await caret(HerdrIconName.caretRight);
        final down = await caret(HerdrIconName.caretDown);
        final up = await caret(HerdrIconName.caretUp);
        expect(
          (right.height - cap.height).abs(),
          lessThanOrEqualTo(onePx),
          reason: 'right ${right.height} vs ${cap.height}',
        );
        expect(
          (down.width - cap.height).abs(),
          lessThanOrEqualTo(onePx),
          reason: 'down ${down.width} vs ${cap.height}',
        );
        expect(
          (up.width - cap.height).abs(),
          lessThanOrEqualTo(onePx),
          reason: 'up ${up.width} vs ${cap.height}',
        );
      },
    );
  });

  group('The top bar', () {
    for (final size in _phones) {
      testWidgets(
        'back is the first cell and has no label; popover has no caret at $size',
        (tester) async {
          await _pump(
            tester,
            HerdrTopBar(
              leading: [
                HerdrBackButton(onPressed: () {}),
                HerdrPopoverButton(label: 'ALL HOSTS', onPressed: () {}),
              ],
              title: const HerdrBarTitle('TITLE'),
              trailing: [
                HerdrPopoverButton(
                  label: '!2',
                  onPressed: () {},
                  tone: HerdrTone.danger,
                ),
              ],
            ),
            size: size,
          );
          final back = find.byType(HerdrBackButton);
          expect(
            find.descendant(of: back, matching: find.byType(Text)),
            findsNothing,
          );
          final backLeft = tester.getTopLeft(back).dx;
          for (final other in [
            find.byType(HerdrPopoverButton),
            find.byType(HerdrBarTitle),
          ]) {
            for (var i = 0; i < other.evaluate().length; i++) {
              expect(backLeft, lessThan(tester.getTopLeft(other.at(i)).dx));
            }
          }
          for (
            var i = 0;
            i < find.byType(HerdrPopoverButton).evaluate().length;
            i++
          ) {
            final pop = find.byType(HerdrPopoverButton).at(i);
            expect(
              find.descendant(of: pop, matching: find.byType(HerdrIcon)),
              findsNothing,
            );
            expect(
              find.descendant(of: pop, matching: find.byType(Icon)),
              findsNothing,
            );
            final label = tester.widget<Text>(
              find.descendant(of: pop, matching: find.byType(Text)),
            );
            expect(
              RegExp(
                '[▸▾▴]|caret',
                caseSensitive: false,
              ).hasMatch(label.data ?? ''),
              isFalse,
            );
          }
        },
      );
    }

    test(
      'every real HerdrBackButton is first in a HerdrTopBar leading list',
      () {
        _expectNone([
          for (final sc in _lib)
            ...topBarBreaches(File(sc.path).readAsStringSync(), sc.path),
        ], 'back button not first');
        expect(
          topBarBreaches(
            'class A { w() => HerdrTopBar(leading: [HerdrPopoverButton(label: "a"), HerdrBackButton(onPressed: f)]); }',
            'lib/a.dart',
          ),
          isNotEmpty,
        );
        expect(
          topBarBreaches(
            'class A { w() => HerdrTopBar(trailing: [HerdrBackButton(onPressed: f)]); }',
            'lib/a.dart',
          ),
          isNotEmpty,
        );
        expect(
          topBarBreaches(
            'class A { w() => HerdrTopBar(leading: [HerdrBackButton(onPressed: f), HerdrPopoverButton(label: "a")]); }',
            'lib/a.dart',
          ),
          isEmpty,
        );
      },
    );

    test(
      'HerdrBackButton / HerdrPopoverButton take no label-icon pair in app/lib',
      () {
        final bad = <String>[];
        for (final name in ['HerdrBackButton', 'HerdrPopoverButton']) {
          for (final c in _libCalls(name)) {
            if (c.named('icon') != null) bad.add('${c.name}(icon:) at ${c.at}');
            if (name == 'HerdrBackButton' && c.named('label') != null) {
              bad.add('${c.name}(label:) at ${c.at}');
            }
          }
        }
        _expectNone(bad, 'top-bar cell with icon/label');
      },
    );
  });

  group('Banners are never full-bleed', () {
    test('every HerdrBanner outside design_system has inset 12|8, a Padding or a modal ancestor', () {
      _expectNone([
        for (final s in _lib)
          ...bannerBreaches(
            File(s.path).readAsStringSync(),
            s.path,
            otherSources: [
              for (final o in _lib)
                if (o.path != s.path) File(o.path).readAsStringSync(),
            ],
          ),
      ], 'full-bleed banners');
    });

    test(
      'the twin fails on a bare banner and exempts Padding / modal ancestors',
      () {
        const bare = "class A { w() => HerdrBanner(tone: t, title: 'x'); }";
        expect(bannerBreaches(bare, 'lib/a.dart'), isNotEmpty);
        expect(
          bannerBreaches(
            "class A { w() => HerdrBanner(tone: t, title: 'x', inset: 0); }",
            'lib/a.dart',
          ),
          isNotEmpty,
        );
        expect(
          bannerBreaches(
            "class A { w() => HerdrBanner(tone: t, title: 'x', inset: 12); }",
            'lib/a.dart',
          ),
          isEmpty,
        );
        expect(
          bannerBreaches(
            "class A { w() => HerdrBanner(tone: t, title: 'x', inset: 8); }",
            'lib/a.dart',
          ),
          isEmpty,
        );
        expect(
          bannerBreaches(
            "class A { w() => Padding(padding: p, child: HerdrBanner(tone: t, title: 'x')); }",
            'lib/a.dart',
          ),
          isEmpty,
        );
        expect(
          bannerBreaches(
            "class A { w() => HerdrModalDialog(title: 'x', child: HerdrBanner(tone: t, title: 'x')); }",
            'lib/a.dart',
          ),
          isEmpty,
        );
        expect(
          bannerBreaches(bare, 'lib/src/design_system/herdr_feedback.dart'),
          isEmpty,
        );
      },
    );

    test('a helper banner is padded only by a Padding that wraps its call', () {
      const wrapped =
          "class A { w() => Padding(padding: p, child: Column(children: [...b()])); b() => [HerdrBanner(tone: t, title: 'x')]; }";
      expect(bannerBreaches(wrapped, 'lib/a.dart'), isEmpty);
    });

    test('a Padding wrapping a local in one method does not pad a same-named local elsewhere', () {
      const crossMethod = r"""
class A {
  Widget a() { final banner = x; return Padding(padding: p, child: banner); }
  Widget b() { final banner = HerdrBanner(tone: t, title: 'x'); return Column(children: [banner]); }
}""";
      expect(bannerBreaches(crossMethod, 'lib/a.dart'), isNotEmpty);
      const sameMethod = r"""
class A {
  Widget a() { final banner = HerdrBanner(tone: t, title: 'x'); return Padding(padding: p, child: banner); }
}""";
      expect(bannerBreaches(sameMethod, 'lib/a.dart'), isEmpty);
    });

    test('a padded use of a helper does not exempt an unpadded second use', () {
      const twoUses = r"""
class A {
  Widget w() => Column(children: [Padding(padding: p, child: banner()), banner()]);
  Widget banner() => HerdrBanner(tone: t, title: 'x');
}""";
      expect(bannerBreaches(twoUses, 'lib/a.dart'), isNotEmpty);
      const onePadded = r"""
class A {
  Widget w() => Column(children: [Padding(padding: p, child: banner())]);
  Widget banner() => HerdrBanner(tone: t, title: 'x');
}""";
      expect(bannerBreaches(onePadded, 'lib/a.dart'), isEmpty);
    });

    test('a cross-class use of a helper is checked too', () {
      const crossClass = r"""
class A {
  Widget w() => Padding(padding: p, child: banner());
  Widget banner() => HerdrBanner(tone: t, title: 'x');
}
class B {
  Widget w() => Column(children: [A().banner()]);
}""";
      expect(bannerBreaches(crossClass, 'lib/a.dart'), isNotEmpty);
    });

    test('a public helper used unpadded from another file is a breach', () {
      const declaring = r"""
class A {
  Widget w() => Padding(padding: p, child: banner());
  Widget banner() => HerdrBanner(tone: t, title: 'x');
}""";
      const user = r'''
class B { Widget w() => Column(children: [A().banner()]); }''';
      const paddedUser = r'''
class B { Widget w() => Padding(padding: p, child: A().banner()); }''';
      expect(
        bannerBreaches(declaring, 'lib/a.dart', otherSources: [user]),
        isNotEmpty,
      );
      expect(
        bannerBreaches(declaring, 'lib/a.dart', otherSources: [paddedUser]),
        isEmpty,
      );
    });

    test('an unpadded use from a top-level function is a breach', () {
      const src = r'''
class A {
  Widget w() => Padding(padding: p, child: banner());
  Widget banner() => HerdrBanner(tone: t, title: 'x');
}
Widget unpadded() => A().banner();''';
      expect(bannerBreaches(src, 'lib/a.dart'), isNotEmpty);
    });

    test('a constructor initializer or unrelated local is no use', () {
      const src = r'''
class A {
  A() : banner = 1;
  Widget w() => Padding(padding: p, child: banner());
  Widget banner() => HerdrBanner(tone: t, title: 'x');
}
Widget other() {
  final banner = 3;
  return Text('$banner');
}''';
      expect(bannerBreaches(src, 'lib/a.dart'), isEmpty);
    });

    test(
      'a closure parameter or a nested-block local hides nothing outside',
      () {
        const closureParam = r'''
class A {
  Widget w() => Padding(padding: p, child: banner());
  Widget banner() => HerdrBanner(tone: t, title: 'x');
  Widget bad(List<int> xs) {
    xs.map((banner) => banner);
    return banner();
  }
}''';
        const nestedLocal = r'''
class A {
  Widget w() => Padding(padding: p, child: banner());
  Widget banner() => HerdrBanner(tone: t, title: 'x');
  Widget bad(bool c) {
    if (c) {
      final banner = 1;
    }
    return banner();
  }
}''';
        expect(bannerBreaches(closureParam, 'lib/a.dart'), isNotEmpty);
        expect(bannerBreaches(nestedLocal, 'lib/a.dart'), isNotEmpty);
      },
    );

    test('a gutter local of a nested block does not resolve outside it', () {
      const src = r'''
class A {
  Widget w(bool compact, double gutter) {
    if (compact) {
      final gutter = compact ? 8.0 : 12.0;
    }
    return HerdrBanner(tone: t, title: 'x', inset: gutter);
  }
}''';
      expect(bannerBreaches(src, 'lib/a.dart'), isNotEmpty);
    });

    test('a compound assignment to the inset local is a breach', () {
      const src = r'''
class A {
  Widget w(bool c) {
    var g = c ? 8.0 : 12.0;
    g -= 8.0;
    return HerdrBanner(tone: t, title: 'x', inset: g);
  }
}''';
      expect(bannerBreaches(src, 'lib/a.dart'), isNotEmpty);
    });

    test('a top-level function is a padded wrapper', () {
      const src = r'''
Widget wrap() => Padding(padding: p, child: banner());
Widget banner() => HerdrBanner(tone: t, title: 'x');''';
      expect(bannerBreaches(src, 'lib/a.dart'), isEmpty);
    });

    test('an inset local reassigned to 0 is a breach', () {
      const src = r'''
class A {
  Widget w(bool c) {
    var g = c ? 8.0 : 12.0;
    g = 0.0;
    return HerdrBanner(tone: t, title: 'x', inset: g);
  }
}''';
      expect(bannerBreaches(src, 'lib/a.dart'), isNotEmpty);
    });

    test('a helper name in a string or comment is no padding', () {
      const inText = r"""
class A {
  Widget w() => Padding(padding: p, child: Text('call b() here')); // b()
  Widget b() => HerdrBanner(tone: t, title: 'x');
}""";
      expect(bannerBreaches(inText, 'lib/a.dart'), isNotEmpty);
    });

    test('an unrelated Padding in the class, or a non-literal inset, is no exemption', () {
      const unrelated =
          "class A { w() => Padding(padding: EdgeInsets.all(12), child: x); b() => HerdrBanner(tone: t, title: 'x'); }";
      const nonLiteral =
          "class A { b() { final inset = kZero; return HerdrBanner(tone: t, title: 'x', inset: inset); } }";
      const branches =
          "class A { b() { final inset = m ? 8.0 : 12.0; return HerdrBanner(tone: t, title: 'x', inset: inset); } }";
      expect(bannerBreaches(branches, 'lib/a.dart'), isEmpty);
      expect(bannerBreaches(unrelated, 'lib/a.dart'), isNotEmpty);
      expect(bannerBreaches(nonLiteral, 'lib/a.dart'), isNotEmpty);
    });

    test('HerdrBanner accepts only inset 0 | 8 | 12', () {
      expect(
        () => HerdrBanner(tone: HerdrTone.ok, title: 'x', inset: 5),
        throwsAssertionError,
      );
    });
  });

  group('A feed sheet runs from its open tab', () {
    for (final size in _phones) {
      testWidgets('a default HerdrTopSheet fills the screen height at $size', (
        tester,
      ) async {
        await _pump(
          tester,
          Builder(
            builder: (context) => const HerdrTopSheet(
              header: Text('H'),
              body: Text('B'),
              footer: Text('F'),
            ),
          ),
          size: size,
        );
        final sheet = tester.widget<HerdrTopSheet>(find.byType(HerdrTopSheet));
        expect(sheet.fullHeight, isTrue);
        final box = tester.getRect(find.byType(HerdrTopSheet));
        expect(
          box.height,
          greaterThanOrEqualTo(size.height - HerdrSizes.tier1 - 1),
        );
        expect(
          tester.getRect(find.text('F')).bottom,
          greaterThan(size.height - 80),
          reason: 'footer pinned to the bottom',
        );
      });
    }

    test(
      'no content-height sheet and no CLOSE button beside a sheet in app/lib',
      () {
        _expectNone([
          for (final s in _lib)
            ...feedSheetBreaches(File(s.path).readAsStringSync(), s.path),
        ], 'sheet breaches');
        expect(
          feedSheetBreaches(
            'class A { w() => HerdrTopSheet(header: h, body: b, fullHeight: false); }',
            'lib/a.dart',
          ),
          isNotEmpty,
        );
        expect(
          feedSheetBreaches(
            "class A { w() => HerdrTopSheet(header: h, footer: HerdrSecondaryButton(label: 'CLOSE', onPressed: f), body: b); }",
            'lib/a.dart',
          ),
          isNotEmpty,
        );
        expect(
          feedSheetBreaches(
            "class A { w() => HerdrSecondaryButton(label: 'CLOSE', onPressed: f); }",
            'lib/a.dart',
          ),
          isEmpty,
        );
      },
    );
  });

  group('A modal carries no status badge', () {
    test('HerdrModalDialog has no badge parameter, and no call passes one', () {
      final unit = parseString(
        content: File('lib/src/design_system/herdr_dialog.dart')
            .readAsStringSync(),
      ).unit;
      final cls = unit.declarations.whereType<ClassDeclaration>().firstWhere(
        (c) => c.namePart.typeName.lexeme == 'HerdrModalDialog',
      );
      final params = [
        for (final m in cls.body.members.whereType<ConstructorDeclaration>())
          for (final p in m.parameters.parameters) p.name?.lexeme ?? '',
        for (final m in cls.body.members.whereType<FieldDeclaration>())
          for (final v in m.fields.variables) v.name.lexeme,
      ];
      expect(params.where((p) => p.toLowerCase().contains('badge')), isEmpty);
      _expectNone([
        for (final s in _lib)
          ...modalBadgeBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'badge on a modal');
      expect(
        modalBadgeBreaches(
          "class A { w() => HerdrModalDialog(title: 'x', child: c, badgeLabel: 'WARN'); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
    });

    testWidgets('a modal draws no status pill', (tester) async {
      await _pump(
        tester,
        const HerdrModalDialog(title: 'T', destructive: true, child: Text('c')),
      );
      expect(find.byType(HerdrStatusPill), findsNothing);
      expect(find.byType(HerdrChip), findsNothing);
    });
  });

  group('A read-only field shows only the read-only variant', () {
    test('a read-only field refuses a trailing tag', () {
      expect(
        () => HerdrTextField(label: 'L', readOnly: true, trailingTag: 'FIXED'),
        throwsAssertionError,
      );
    });

    testWidgets('a read-only field has no FIXED / READ-ONLY text', (
      tester,
    ) async {
      await _pump(
        tester,
        const HerdrTextField(label: 'Host', readOnly: true, initialValue: 'a'),
      );
      expect(
        find.textContaining(
          RegExp('fixed|read[- ]?only', caseSensitive: false),
        ),
        findsNothing,
      );
    });

    test('no FIXED / READ-ONLY tag literal in app/lib', () {
      _expectNone([
        for (final s in _lib)
          ...readOnlyTagBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'read-only tags');
      expect(
        readOnlyTagBreaches(
          "class A { w() => HerdrTextField(label: 'L', readOnly: true, trailingTag: 'FIXED'); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        readOnlyTagBreaches(
          "class A { w() => HerdrReadOnlyBadge(label: 'L', badgeText: 'read-only'); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        readOnlyTagBreaches(
          "class A { w() => HerdrTextField(label: 'L', trailingTag: 'OPTIONAL'); }",
          'lib/a.dart',
        ),
        isEmpty,
      );
    });
  });

  group('Every icon-only button is the borderless icon cell', () {
    test('no bordered icon button in app/lib; HerdrIconButton is gone', () {
      _expectNone([
        for (final s in _lib)
          ...rawIconBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'icon button widgets');
      _expectNone([
        for (final s in _lib)
          ...iconOnlyButtonBreaches(File(s.path).readAsStringSync(), s.path),
      ], 'icon-only buttons');
      expect(
        iconOnlyButtonBreaches(
          "class A { w() => HerdrInlineCliButton(label: '', icon: HerdrIconName.close, onPressed: f); }",
          'lib/a.dart',
        ),
        isNotEmpty,
      );
    });

    testWidgets('HerdrTopBarIconCell is borderless, square and tappable', (
      tester,
    ) async {
      var taps = 0;
      await _pump(
        tester,
        HerdrTopBarIconCell(
          icon: HerdrIconName.moreVert,
          onPressed: () => taps++,
          semanticLabel: 'More',
        ),
      );
      expect(
        tester.getSize(find.byType(HerdrTopBarIconCell)),
        const Size(40, 40),
      );
      final decorated = find.descendant(
        of: find.byType(HerdrTopBarIconCell),
        matching: find.byType(DecoratedBox),
      );
      for (final d in decorated.evaluate().map(
        (e) => e.widget as DecoratedBox,
      )) {
        final deco = d.decoration;
        expect(deco is BoxDecoration && deco.border != null, isFalse);
      }
      await tester.tap(find.byType(HerdrTopBarIconCell));
      expect(taps, 1);
    });
  });

  group('Keep primary actions on the right', () {
    test(
      'no action row in app/lib places its primary button before another',
      () {
        _expectNone([
          for (final s in _lib)
            ...primaryNotLastBreaches(File(s.path).readAsStringSync(), s.path),
        ], 'primary action not last');
      },
    );

    test('the twin fails on the breach and passes the fix', () {
      expect(
        primaryNotLastBreaches(
          'w() => HerdrFooterBar(actions: [HerdrPrimaryButton(), HerdrSecondaryButton()]);',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        primaryNotLastBreaches(
          'w() => HerdrFooterBar(actions: [HerdrPrimaryButton(), HerdrPrimaryButton()]);',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        primaryNotLastBreaches(
          'w() => HerdrFooterBar(actions: [if (a) HerdrSecondaryButton() '
              'else HerdrPrimaryButton(), HerdrSecondaryButton()]);',
          'lib/a.dart',
        ),
        isNotEmpty,
      );
      expect(
        primaryNotLastBreaches(
          'w() => HerdrFooterBar(actions: [if (a) HerdrPrimaryButton() '
              'else HerdrSecondaryButton()]);',
          'lib/a.dart',
        ),
        isEmpty,
      );
      expect(
        primaryNotLastBreaches(
          'w() => HerdrModalDialog(actions: [HerdrDangerOutlineButton(), HerdrPrimaryButton()]);',
          'lib/a.dart',
        ),
        isEmpty,
      );
    });

    testWidgets('a footer bar and a dialog refuse a primary that is not last', (
      tester,
    ) async {
      final breach = [
        HerdrPrimaryButton(label: 'GO', onPressed: () {}),
        HerdrSecondaryButton(label: 'BACK', onPressed: () {}),
      ];
      expect(herdrPrimaryActionIsLast(breach), isFalse);
      expect(herdrPrimaryActionIsLast(breach.reversed.toList()), isTrue);
      await _pump(tester, HerdrFooterBar(actions: breach.reversed.toList()));
      expect(tester.takeException(), isNull);
      await _pump(tester, HerdrFooterBar(actions: breach));
      expect(tester.takeException(), isA<AssertionError>());
      await _pump(
        tester,
        HerdrModalDialog(title: 'T', actions: breach, child: const Text('x')),
      );
      expect(tester.takeException(), isA<AssertionError>());
    });
  });

  group('Footer buttons keep one line at half width', () {
    // The /hosts/manage footer pairs `CLEAR SECRETS (n)` with `RECONNECT` at 390dp:
    // each button gets (390 - 2 * 14 - 8) / 2 = 177dp.
    for (final size in _phones) {
      testWidgets('CLEAR SECRETS (1) is one 40dp line at $size', (
        tester,
      ) async {
        await _pump(
          tester,
          Align(
            alignment: Alignment.bottomCenter,
            child: HerdrFooterBar(
              actions: [
                HerdrSecondaryButton(
                  label: 'CLEAR SECRETS (1)',
                  expanded: true,
                  onPressed: () {},
                ),
                HerdrSecondaryButton(
                  label: 'RECONNECT',
                  expanded: true,
                  onPressed: () {},
                ),
                HerdrSecondaryButton(
                  label: 'SSH KEYS',
                  expanded: true,
                  onPressed: () {},
                ),
                HerdrPrimaryButton(
                  label: '+ ADD HOST',
                  expanded: true,
                  onPressed: () {},
                ),
              ],
            ),
          ),
          size: size,
        );
        final landscape = size.width > size.height;
        final expectedHeight = landscape ? 32.0 : 40.0;
        for (final b
            in find
                .byType(OutlinedButton)
                .evaluate()
                .followedBy(find.byType(FilledButton).evaluate())) {
          final rect = tester.getRect(find.byWidget(b.widget));
          expect(rect.height, expectedHeight, reason: '${b.widget} wrapped');
        }
        final text = tester.renderObject<RenderParagraph>(
          find.text('CLEAR SECRETS (1)'),
        );
        expect(
          text.size.height,
          lessThan(2 * (landscape ? 11.0 : 13.0) * 1.15),
          reason: 'label wrapped to ${text.size.height}',
        );
      });
    }
  });

  group('Contrast of every foreground / background token pair', () {
    // Text and icon colours of the header, sheets, rows, chips, banners, cues
    // and terminal chrome over every surface they can sit on (WCAG: text 4.5:1,
    // icons 3:1; the muted tone is also used as text, so it is held to 4.5).
    for (final entry in {
      'dark': HerdrThemeTokens.dark(),
      'light': HerdrThemeTokens.light(),
    }.entries) {
      final t = entry.value;
      test('${entry.key}: text >= 4.5, icons >= 3', () {
        final surfaces = <String, Color>{
          'bg': t.bg,
          'surface': t.surface,
          'surfaceElevated': t.surfaceElevated,
          'selectedRow': t.selectedRowSurface,
        };
        final texts = <String, Color>{
          'fg': t.fg,
          'muted': t.muted,
          'accent': t.accent,
          'ok': t.ok,
          'warn': t.warn,
          'danger': t.danger,
        };
        final low = <String>[];
        for (final s in surfaces.entries) {
          for (final f in texts.entries) {
            final r = _contrast(f.value, s.value);
            if (r < 4.5) {
              low.add('${f.key} on ${s.key}: ${r.toStringAsFixed(2)}');
            }
          }
        }
        for (final tone in HerdrTone.values) {
          final p = t.tonePalette(tone);
          for (final base in [t.surface, t.bg, t.surfaceElevated]) {
            final bg = Color.alphaBlend(p.background, base);
            final r = _contrast(p.foreground, bg);
            if (r < 4.5) {
              low.add(
                '$tone label on tone bg over $base: ${r.toStringAsFixed(2)}',
              );
            }
          }
        }
        for (final pair in {
          'accentFg on accent': (t.accentFg, t.accent),
          'dangerFg on danger': (t.dangerFg, t.danger),
        }.entries) {
          final r = _contrast(pair.value.$1, pair.value.$2);
          if (r < 4.5) low.add('${pair.key}: ${r.toStringAsFixed(2)}');
        }
        expect(low, isEmpty, reason: '${entry.key}:\n${low.join('\n')}');
      });
    }
  });

  group('Review fixes: selection never moves content, workspace header, back chevron', () {
    for (final size in _phones) {
      testWidgets('selected rows keep every offset (agent + CLI) at $size', (
        tester,
      ) async {
        Widget rows(bool sel) => Column(
          children: [
            HerdrAgentRow(
              tone: HerdrTone.ok,
              name: 'api',
              subtitle: 'sub',
              selected: sel,
              onTap: () {},
            ),
            HerdrCliRow(
              tone: HerdrTone.ok,
              title: 'shell',
              subtitle: 'sub',
              selected: sel,
              onTap: () {},
            ),
          ],
        );
        Map<String, Offset> measure() => {
          for (final t in ['api', 'sub', 'shell'])
            for (var i = 0; i < find.text(t).evaluate().length; i++)
              '$t$i': tester.getTopLeft(find.text(t).at(i)),
          for (final t in ['api', 'shell'])
            'w$t': Offset(tester.getSize(find.text(t)).width, 0),
          'chevron': tester.getTopLeft(find.byType(HerdrRowChevron).first),
        };
        await _pump(tester, rows(false), size: size);
        final before = measure();
        await _pump(tester, rows(true), size: size);
        expect(measure(), before);
      });
    }

    testWidgets('terminal title: a 21-char name fits between the cells', (
      tester,
    ) async {
      await _pump(
        tester,
        Scaffold(
          appBar: HerdrTopBar(
            leading: [HerdrBackButton(onPressed: () {})],
            title: const HerdrTerminalTitle(
              name: 'GCP migration impacts',
              subtitle: 'mbp-m3 · #1 api',
              tone: HerdrTone.warn,
              glyph: HerdrAgentGlyph.codex,
            ),
            trailing: [
              HerdrPopoverButton(
                label: '!2',
                showRightBorder: false,
                onPressed: () {},
              ),
            ],
          ),
        ),
        size: _phones.first,
      );
      expect(
        tester
            .renderObject<RenderParagraph>(find.text('GCP migration impacts'))
            .didExceedMaxLines,
        isFalse,
      );
    });

    testWidgets(
      'terminal title: a trailing cell wider than back+8 never overlaps it',
      (tester) async {
        await _pump(
          tester,
          Scaffold(
            appBar: HerdrTopBar(
              leading: [HerdrBackButton(onPressed: () {})],
              title: const HerdrTerminalTitle(
                name: 'GCP migration impacts and a very long tail',
                subtitle: 'mbp-m3 · #1 api',
                tone: HerdrTone.warn,
                glyph: HerdrAgentGlyph.codex,
              ),
              trailing: const [SizedBox(width: 120, child: Text('!123'))],
            ),
          ),
          size: _phones.first,
        );
        final title = tester.getRect(find.byType(HerdrTerminalTitle));
        final trailing = tester.getRect(find.text('!123').first);
        final back = tester.getRect(find.byType(HerdrBackButton));
        expect(title.right, lessThanOrEqualTo(trailing.left));
        expect(title.left, greaterThanOrEqualTo(back.right));
        // Symmetric reserve: still centred on the full width.
        expect(title.center.dx, closeTo(_phones.first.width / 2, 0.5));
      },
    );

    testWidgets(
      'terminal title: a bar narrower than 48dp shows no title and throws nothing',
      (tester) async {
        await _pump(
          tester,
          const Scaffold(
            appBar: HerdrTopBar(
              title: HerdrTerminalTitle(
                name: 'GCP migration impacts',
                subtitle: 'mbp-m3 · #1 api',
                tone: HerdrTone.warn,
                glyph: HerdrAgentGlyph.codex,
              ),
            ),
          ),
          size: const Size(40, 780),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('GCP migration impacts'), findsNothing);
      },
    );

    testWidgets(
      'terminal title: cells too wide to centre leave it the gap between them',
      (tester) async {
        // 48 back + 200 trailing + 2 x 8 gap: no centred slot (390 - 2 x 208 < 0),
        // so the title takes the 126dp gap, ellipsized and off-centre.
        await _pump(
          tester,
          Scaffold(
            appBar: HerdrTopBar(
              leading: [HerdrBackButton(onPressed: () {})],
              title: const HerdrTerminalTitle(
                name: 'GCP migration impacts and a very long tail',
                subtitle: 'mbp-m3 · #1 api',
                tone: HerdrTone.warn,
                glyph: HerdrAgentGlyph.codex,
              ),
              trailing: const [SizedBox(width: 200, child: Text('!123'))],
            ),
          ),
          size: const Size(390, 780),
        );
        expect(tester.takeException(), isNull);
        final title = tester.getRect(find.byType(HerdrTerminalTitle));
        final back = tester.getRect(find.byType(HerdrBackButton));
        final trailing = tester.getRect(find.text('!123').first);
        expect(title.left, greaterThanOrEqualTo(back.right));
        expect(title.right, lessThanOrEqualTo(trailing.left));
        expect(
          title.center.dx,
          isNot(closeTo(195, 1)),
          reason: 'gap, not centred',
        );
        expect(
          tester
              .renderObject<RenderParagraph>(
                find.text('GCP migration impacts and a very long tail'),
              )
              .didExceedMaxLines,
          isTrue,
        );
      },
    );

    testWidgets('pane title: glyph, chips and type keep their size at 600dp', (
      tester,
    ) async {
      Future<(Size, bool)> measure(Size size) async {
        await _pump(
          tester,
          Scaffold(
            appBar: HerdrTopBar(
              compact: true,
              leading: [HerdrBackButton(onPressed: () {})],
              title: const HerdrPaneTitle(
                label: '1:api-with-a-long-label',
                dotTone: HerdrTone.warn,
                chips: [HerdrChip(tone: HerdrTone.warn, label: 'RUN')],
              ),
              trailing: [
                HerdrTopBarIconCell(
                  icon: HerdrIconName.moreVert,
                  semanticLabel: 'More',
                  onPressed: () {},
                ),
              ],
            ),
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
        return (
          tester.getSize(find.byType(HerdrChip)),
          tester
              .renderObject<RenderParagraph>(find.textContaining('1:api'))
              .didExceedMaxLines,
        );
      }

      // 600x180 (the storage-blocked LAND-TERM-FULL window): never an overflow.
      await measure(const Size(600, 180));
      await _pump(
        tester,
        Scaffold(
          appBar: HerdrTopBar(
            compact: true,
            leading: [HerdrBackButton(onPressed: () {})],
            title: const HerdrPaneTitle(
              label: '1:api-with-a-long-label',
              dotTone: HerdrTone.warn,
              chips: [
                HerdrChip(tone: HerdrTone.warn, label: 'RUN', value: 'xxxxxx'),
                HerdrChip(tone: HerdrTone.ok, label: 'LIVE', value: 'yyyyyyyy'),
                HerdrChip(label: 'SPLIT', value: '2'),
              ],
            ),
          ),
        ),
        size: const Size(600, 180),
      );
      expect(
        tester.takeException(),
        isNull,
        reason: 'chips dropped, no overflow',
      );
      final wide = await measure(const Size(844, 390));
      final narrow = await measure(const Size(600, 390));
      expect(narrow.$1, wide.$1, reason: 'chip is not scaled down');
      expect(wide.$2, isFalse);
    });

    testWidgets(
      'pane title: Landscape keeps both context chips at 600dp, 220dp reserve at 844dp',
      (tester) async {
        Future<Rect> pump(Size size) async {
          await _pump(
            tester,
            Scaffold(
              appBar: HerdrTopBar(
                compact: true,
                leading: [HerdrBackButton(onPressed: () {})],
                title: const HerdrPaneTitle(
                  label: '1:api-with-a-long-label',
                  dotTone: HerdrTone.warn,
                  chips: [
                    HerdrChip(label: 'WS', value: '#1 api'),
                    HerdrChip(label: 'HOST', value: 'mbp-m3'),
                  ],
                ),
                trailing: [
                  HerdrTopBarIconCell(
                    icon: HerdrIconName.moreVert,
                    semanticLabel: 'More',
                    onPressed: () {},
                  ),
                  HerdrPopoverButton(
                    label: '!1',
                    showRightBorder: false,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
            size: size,
          );
          expect(tester.takeException(), isNull);
          final title = tester.getRect(find.byType(HerdrPaneTitle));
          final back = tester.getRect(find.byType(HerdrBackButton));
          expect(title.left, greaterThanOrEqualTo(back.right));
          for (final chip in find.byType(HerdrChip).evaluate()) {
            final r = tester.getRect(find.byWidget(chip.widget));
            expect(r.left, greaterThanOrEqualTo(title.left));
            expect(r.right, lessThanOrEqualTo(title.right + 0.5));
            expect(r.left, greaterThanOrEqualTo(0), reason: 'chip is shown');
          }
          expect(find.byType(HerdrChip), findsNWidgets(2));
          return title;
        }

        final narrow = await pump(const Size(600, 390));
        expect(narrow.width, greaterThanOrEqualTo(400));
        final wide = await pump(const Size(844, 390));
        expect(wide.left, greaterThanOrEqualTo(220));
      },
    );

    testWidgets(
      'plain and pane titles on a bar narrower than 48dp throw nothing',
      (tester) async {
        for (final title in const <Widget>[
          HerdrBarTitle('HOSTS'),
          HerdrPaneTitle(label: '1:api'),
        ]) {
          await _pump(
            tester,
            Scaffold(appBar: HerdrTopBar(title: title)),
            size: const Size(40, 780),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '${title.runtimeType}',
          );
        }
      },
    );

    testWidgets('workspace header: a short title is never ellipsized', (
      tester,
    ) async {
      await _pump(
        tester,
        const HerdrWorkspaceHeader(
          title: '#1 api',
          contextText: 'mbp-m3 · herdr-api-nav',
        ),
        size: _phones.first,
      );
      expect(
        tester
            .renderObject<RenderParagraph>(find.text('#1 api'))
            .didExceedMaxLines,
        isFalse,
        reason: 'measured with the inherited text style (letter spacing)',
      );
    });

    for (final size in _phones) {
      testWidgets(
        'workspace header: context takes the remaining width, chevron on the right edge at $size',
        (tester) async {
          await _pump(
            tester,
            const HerdrWorkspaceHeader(
              title: 'MacBook',
              contextText: 'mbp-m3.tail91a.ts.net · 3 agents',
            ),
            size: size,
          );
          final header = tester.getRect(find.byType(HerdrWorkspaceHeader));
          final chevron = tester.getRect(find.byType(HerdrRowChevron));
          expect(header.right - chevron.right, 10, reason: 'pinned right');
          final ctx = tester.getRect(
            find.text('mbp-m3.tail91a.ts.net · 3 agents'),
          );
          expect(
            chevron.left - ctx.right,
            8,
            reason: 'context fills up to the chevron',
          );
          final title = tester.getRect(find.text('MacBook'));
          expect(
            ctx.left - title.right,
            lessThan(60),
            reason: 'no mid-row gap',
          );
          expect(
            tester
                .renderObject<RenderParagraph>(
                  find.text('mbp-m3.tail91a.ts.net · 3 agents'),
                )
                .didExceedMaxLines,
            isFalse,
          );
        },
      );
    }

    testWidgets(
      'back chevron ink is as tall as the kit chevron (13 of 20dp, +-1)',
      (tester) async {
        final ink = await _ink(
          tester,
          const HerdrIcon(
            HerdrIconName.chevronLeft,
            size: HerdrIconSize.l,
            tone: HerdrIconTone.fg,
          ),
          4,
        );
        expect(ink.height, closeTo(13, 1), reason: 'kit path 3.5..16.5 of 20');
        expect(ink.width, closeTo(6.5, 1));
      },
    );
  });
}
