import 'package:st_protocol/st_protocol.dart';

/// 楼层 swipe 只读切换（设计稿 §3 P1）：只改本地显示，不回写酒馆当前 swipe。

/// 可浏览的候选文本；没有 swipes（或只有一个）时只有 mes 一条。
List<String> swipeTexts(ChatMessage m) {
  if (m.swipes.length > 1) return m.swipes;
  return [m.mes];
}

/// 初始显示下标：优先图里的 swipe_id，越界夹到范围内。
int initialSwipeIndex(ChatMessage m) {
  final n = swipeTexts(m).length;
  if (n <= 1) return 0;
  final id = m.swipeId;
  if (id < 0) return 0;
  if (id >= n) return n - 1;
  return id;
}

/// 翻一步，夹在 [0, n-1]。
int shiftSwipe(ChatMessage m, int current, int delta) {
  final n = swipeTexts(m).length;
  if (n <= 1) return 0;
  var next = current + delta;
  if (next < 0) next = 0;
  if (next >= n) next = n - 1;
  return next;
}

/// 当前下标要渲染的文本；越界时退回 mes。
String swipeText(ChatMessage m, int index) {
  final texts = swipeTexts(m);
  if (index < 0 || index >= texts.length) return m.mes;
  return texts[index];
}
