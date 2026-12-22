import 'package:flutter_test/flutter_test.dart';
import 'package:acra/app/update_controller.dart';

void main() {
  test('Android update-cache summary reads native byte and file counts', () {
    final info = AndroidUpdateCacheInfo.fromMap({
      'totalBytes': 4096,
      'totalFiles': 3,
      'removableBytes': 1024,
      'removableFiles': 1,
      'newerFiles': 1,
      'unknownFiles': 1,
    });
    expect(info.totalBytes, 4096);
    expect(info.removableBytes, 1024);
    expect(info.removableFiles, 1);
    expect(info.newerFiles, 1);
    expect(info.unknownFiles, 1);
  });

  test(
    'missing native fields fail closed to zero rather than invented counts',
    () {
      final result = AndroidUpdateCacheClearResult.fromMap(const {});
      expect(result.deletedFiles, 0);
      expect(result.deletedBytes, 0);
      expect(result.failedFiles, 0);
      expect(result.remainingBytes, 0);
    },
  );
}
