import 'package:st_protocol/st_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('离线网络错误提供自动恢复提示，不改变已有网络错误语义', () {
    expect(
      const StException(StChannel.network, 'OFFLINE').userMessage,
      '网络已断开，恢复后会自动同步',
    );
    expect(
      const StException(StChannel.network, 'NO_ROUTE').userMessage,
      '连不上服务器，检查地址和网络',
    );
    expect(
      const StException(StChannel.network, 'TIMEOUT').userMessage,
      '连接超时，检查网络后再试',
    );
  });
}
