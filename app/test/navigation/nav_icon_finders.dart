import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';

/// Finds a [HerdrIcon] by name (icons are widgets, never text characters).
Finder byHerdrIcon(HerdrIconName name) =>
    find.byWidgetPredicate((w) => w is HerdrIcon && w.name == name);
