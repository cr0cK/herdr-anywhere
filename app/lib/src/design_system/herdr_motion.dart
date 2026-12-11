import 'package:material_ui/material_ui.dart';

/// Whether Android's Remove animations or iOS's Reduce Motion is enabled.
bool reduceMotionOf(BuildContext context) =>
    (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
    WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .reduceMotion;
