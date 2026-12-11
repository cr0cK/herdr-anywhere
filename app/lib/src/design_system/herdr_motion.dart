import 'package:material_ui/material_ui.dart';

const herdrEntitySwitchDuration = Duration(milliseconds: 140);
const herdrEntitySwitchCurve = Curves.easeOut;

/// Whether Android's Remove animations or iOS's Reduce Motion is enabled.
bool reduceMotionOf(BuildContext context) =>
    (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
    (MediaQuery.maybeReduceMotionOf(context) ?? false);
