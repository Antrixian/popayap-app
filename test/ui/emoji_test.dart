import 'package:flutter_test/flutter_test.dart';
import 'package:popayap/ui/emoji.dart';

void main() {
  test('emoji-only messages are counted', () {
    expect(emojiOnlyCount('😀'), 1);
    expect(emojiOnlyCount(' 😀 🎉 '), 2);
    expect(emojiOnlyCount('👍🏽'), 1); // skin tone
    expect(emojiOnlyCount('👨‍👩‍👧'), 1); // joined family
    expect(emojiOnlyCount('🇮🇳'), 1); // flag
    expect(emojiOnlyCount('❤️'), 1); // with variation selector
    expect(emojiOnlyCount('🫠'), 1);
    expect(emojiOnlyCount('hi 😀'), 0);
    expect(emojiOnlyCount('123'), 0);
    expect(emojiOnlyCount(''), 0);
    expect(isBigEmoji('😀😀😀'), isTrue);
    expect(isBigEmoji('😀😀😀😀'), isFalse);
    expect(isBigEmoji('ok'), isFalse);
  });
}
