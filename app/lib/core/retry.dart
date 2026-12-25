/// 网络失败后的重试等待：2s → 4s → 8s → 16s → 20s 封顶（设计稿 §6.4）。
/// attempt 从 0 开始，负数按 0 处理。
Duration retryBackoff(int attempt) {
  const base = 2;
  const cap = 20;
  var seconds = base;
  var n = attempt < 0 ? 0 : attempt;
  while (n > 0 && seconds < cap) {
    seconds *= 2;
    n--;
  }
  return Duration(seconds: seconds > cap ? cap : seconds);
}
