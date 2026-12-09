import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/build_info.dart';

void main() {
  test('a build stamp is yyMMddHHmm with zero padding', () {
    expect(buildStamp(DateTime(2026, 1, 2, 3, 4)), '2601020304');
    expect(buildStamp(DateTime(2026, 11, 8, 14, 32)), '2611081432');
  });
}
