import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/links.dart';

void main() {
  test('only web links may open', () {
    expect(isWebLink('https://example.com'), isTrue);
    expect(isWebLink('HTTP://example.com'), isTrue);
    for (final url in ['file:///C:/x.exe', 'ms-settings:', '../docs', '']) {
      expect(isWebLink(url), isFalse, reason: url);
    }
  });
}
