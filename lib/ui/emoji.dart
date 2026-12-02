import 'dart:io';

import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
// The picker is built on Flutter's own material library (now deprecated in
// favour of material_ui). Its widgets need a Material of that library.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as fm show Material, MaterialType;
import 'package:material_ui/material_ui.dart';

/// Windows 10's emoji font stops at 2019, so newer emojis show as boxes.
/// On Windows, PopaYap draws all emojis with the bundled Twemoji font. It
/// must be a COLRv0 font: Windows 10 draws COLRv1 fonts (such as today's
/// Noto Color Emoji) as blanks. CI checks this (--emoji-selftest).
/// macOS has current emojis, so it keeps Apple's.
final List<String>? emojiFontFallback = Platform.isWindows ? const ['TwemojiMozilla'] : null;

/// Text style for emoji-only text (picker, reactions, large emojis).
TextStyle emojiStyle(double size) => TextStyle(fontSize: size, fontFamilyFallback: emojiFontFallback);

/// Reactions offered on the hover bar, in this order.
const quickReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

// The analyzer does not know \p{...} with unicode: true; tests cover it.
final _emojiPart = RegExp(
  // ignore: valid_regexps
  r'^(?:\p{Extended_Pictographic}|\p{Regional_Indicator}|[\u{1F3FB}-\u{1F3FF}\u{FE0F}\u{FE0E}\u{200D}\u{20E3}\u{E0020}-\u{E007F}#*0-9])+$',
  unicode: true,
);
// ignore: valid_regexps
final _pictographic = RegExp(r'\p{Extended_Pictographic}|\p{Regional_Indicator}', unicode: true);

/// The number of emojis when [text] holds only emojis (spaces allowed),
/// else 0. Each emoji counts once, also when it has a skin tone, is a
/// flag or is made of several joined emojis.
int emojiOnlyCount(String text) {
  var n = 0;
  for (final c in text.trim().characters) {
    if (c.trim().isEmpty) continue;
    if (!_emojiPart.hasMatch(c) || !_pictographic.hasMatch(c)) return 0;
    n++;
  }
  return n;
}

/// Messages with 1 to 3 emojis and nothing else show large.
bool isBigEmoji(String text) {
  final n = emojiOnlyCount(text);
  return n >= 1 && n <= 3;
}

/// Picker settings that follow the app theme (light and dark).
Config emojiPickerConfig(BuildContext context, {double height = 280, int columns = 9}) {
  final scheme = Theme.of(context).colorScheme;
  final bg = scheme.surfaceContainerLow;
  return Config(
    height: height,
    checkPlatformCompatibility: true,
    emojiTextStyle: emojiFontFallback == null ? null : const TextStyle(fontFamily: 'TwemojiMozilla'),
    emojiViewConfig: EmojiViewConfig(
      columns: columns,
      emojiSizeMax: 26,
      backgroundColor: bg,
      noRecents: Text('No recent emojis yet', style: TextStyle(color: scheme.outline)),
    ),
    skinToneConfig: SkinToneConfig(
      dialogBackgroundColor: scheme.surfaceContainerHighest,
      indicatorColor: scheme.outline,
    ),
    categoryViewConfig: CategoryViewConfig(
      initCategory: Category.SMILEYS,
      backgroundColor: bg,
      indicatorColor: scheme.primary,
      iconColor: scheme.outline,
      iconColorSelected: scheme.primary,
      backspaceColor: scheme.primary,
      dividerColor: scheme.outlineVariant,
    ),
    bottomActionBarConfig: BottomActionBarConfig(
      showBackspaceButton: false,
      backgroundColor: bg,
      buttonColor: bg,
      buttonIconColor: scheme.onSurfaceVariant,
    ),
    searchViewConfig: SearchViewConfig(
      backgroundColor: bg,
      buttonIconColor: scheme.onSurfaceVariant,
      hintText: 'Search emojis',
    ),
  );
}

/// The emoji picker with the app's colours.
class ThemedEmojiPicker extends StatelessWidget {
  const ThemedEmojiPicker({super.key, this.controller, required this.onSelected, this.height = 280});
  final TextEditingController? controller;
  final void Function(String emoji) onSelected;
  final double height;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    // About 44 px per emoji, so a wide window shows more, not bigger cells.
    builder: (context, box) => fm.Material(
      type: fm.MaterialType.transparency,
      child: EmojiPicker(
        textEditingController: controller,
        onEmojiSelected: (_, e) => onSelected(e.emoji),
        config: emojiPickerConfig(context, height: height, columns: (box.maxWidth / 44).floor().clamp(7, 18)),
      ),
    ),
  );
}

/// Shows the full emoji picker in a dialog and returns the chosen emoji.
Future<String?> pickEmoji(BuildContext context) => showDialog<String>(
  context: context,
  builder: (ctx) => Dialog(
    clipBehavior: Clip.antiAlias,
    child: SizedBox(width: 380, child: ThemedEmojiPicker(height: 340, onSelected: (e) => Navigator.of(ctx).pop(e))),
  ),
);
