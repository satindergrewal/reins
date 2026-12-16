import 'package:flutter_test/flutter_test.dart';

import 'package:reins/Pages/chat_page/subwidgets/chat_bubble/chat_bubble_think_block.dart';

void main() {
  test('normalizes inline think tags onto their own lines', () {
    final result = normalizeThinkTags('<think>reasoning</think>answer');
    expect(result, '\n<think>\nreasoning\n</think>\nanswer');
  });

  test('normalizes streaming partial think blocks', () {
    final result = normalizeThinkTags('<think>still thinking');
    expect(result, '\n<think>\nstill thinking');
  });

  test('keeps already block-formatted think tags stable', () {
    final result = normalizeThinkTags('<think>\nreasoning\n</think>\nanswer');
    expect(result, '\n<think>\nreasoning\n</think>\nanswer');
  });
}
