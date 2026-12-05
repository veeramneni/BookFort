import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Whether the current layout is running on an iPad-sized iOS device.
///
/// iPadOS renders [TextInputType.number] (`UIKeyboardTypeNumberPad`) as a
/// compact floating number pad without a Return/Done key, and combining it
/// with `autofocus: true` frequently desyncs focus/keyboard presentation so
/// users must tap the field multiple times to raise the docked keyboard.
bool isIPadLayout(BuildContext context) {
  if (kIsWeb) return false;
  return Theme.of(context).platform == TargetPlatform.iOS &&
      MediaQuery.sizeOf(context).shortestSide >= 600;
}

/// Returns the best numeric [TextInputType] for digit-only fields.
///
/// On iPad, uses `TextInputType.numberWithOptions(signed: true)` which maps to
/// `UIKeyboardTypeNumbersAndPunctuation` (the full docked bottom keyboard
/// opened directly to the numbers pane, with a Return/Done key). Pair with
/// `FilteringTextInputFormatter.digitsOnly` so only digits are accepted.
/// On iPhone, Android, and web, preserves [TextInputType.number] so phones
/// keep the large 3x4 digit keypad.
TextInputType digitKeyboardType(BuildContext context) {
  return isIPadLayout(context)
      ? const TextInputType.numberWithOptions(signed: true)
      : TextInputType.number;
}

/// Whether a digit-only field should enable `autofocus`.
///
/// Disabled on iPad to avoid iPadOS/Flutter focus desync in dialogs and
/// newly revealed inputs where the keyboard fails to appear until tapped
/// multiple times.
bool shouldAutofocusDigitField(BuildContext context) {
  return !isIPadLayout(context);
}
