import 'dart:collection';

import 'display_pipeline.dart';

/// 有界 LRU 渲染窗口缓存。
///
/// 阅读器只保留当前窗口附近的渲染结果：输入（原始楼层、正文标签、正则配置、
/// 用户/角色名、swipe、深度）不变时直接复用 [DisplayResult]，滚动、输入框
/// 重建或窗口卡顿不会重复执行投影、正则与 HTML 清洗。
class RenderCache {
  RenderCache({this.capacity = 96})
    : assert(capacity > 0, 'capacity must be positive');

  final int capacity;
  final LinkedHashMap<String, DisplayResult> _entries =
      LinkedHashMap<String, DisplayResult>();

  int _hits = 0;
  int _misses = 0;

  int get length => _entries.length;
  int get hits => _hits;
  int get misses => _misses;
  Iterable<String> get keys => _entries.keys;

  DisplayResult render(DisplayRequest request) {
    return renderWithKey(request, computeRequestKey(request));
  }

  /// 用调用方已计算并复用的请求 key 命中或写入缓存。
  ///
  /// [requestKey] 必须与 [request] 对应（即
  /// `computeRequestKey(request)`）；输入变化时由调用方负责生成新 key，
  /// 避免同一未变化楼层在输入、滚动和列表重建时重复对整段正文做 FNV。
  DisplayResult renderWithKey(DisplayRequest request, String requestKey) {
    final existing = lookup(requestKey);
    if (existing != null) return existing;
    final result = renderDisplay(request);
    storeComputed(requestKey, result);
    return result;
  }

  /// 只读取并刷新 LRU；未命中计的 [misses] 由调用方决定是否异步渲染。
  DisplayResult? lookup(String requestKey) {
    final existing = _entries.remove(requestKey);
    if (existing != null) {
      // 重新插入到尾部，最近使用。
      _entries[requestKey] = existing;
      _hits++;
      return existing;
    }
    _misses++;
    return null;
  }

  /// 写入异步渲染或调用方计算出的结果；已存在的条目保持不动。
  bool storeComputed(String requestKey, DisplayResult result) {
    if (_entries.containsKey(requestKey)) return false;
    _entries[requestKey] = result;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
    return true;
  }

  DisplayResult? peek(String requestKey) => _entries[requestKey];

  /// 注入已经由持久缓存恢复的结果。
  ///
  /// 只填充缺失的 key，不覆盖本进程刚算出的结果，也不计入 [hits]/[misses]
  /// （它们描述渲染次数，恢复缓存不是一次渲染）。超容量时按 LRU 淘汰。
  bool seed(String requestKey, DisplayResult result) {
    if (_entries.containsKey(requestKey)) return false;
    _entries[requestKey] = result;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
    return true;
  }

  /// 只保留落在窗口内的 key（例如可见楼层 + 上下缓冲），其余立即释放。
  void retainOnly(Set<String> keep) {
    _entries.removeWhere((key, _) => !keep.contains(key));
  }

  void clear() {
    _entries.clear();
    _hits = 0;
    _misses = 0;
  }
}
