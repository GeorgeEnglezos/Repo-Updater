import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/format.dart';

void main() {
  test('counts switch to k at 1000 and M before 1000k', () {
    expect(formatCount(999), '999');
    expect(formatCount(18400), '18.4k');
    expect(formatCount(999949), '999.9k');
    expect(formatCount(999950), '1.0M');
    expect(formatCount(18400000), '18.4M');
  });

  test('ages pick the largest unit and singular day', () {
    expect(formatAgo(const Duration(days: 1)), '1 day ago');
    expect(formatAgo(const Duration(days: 2)), '2 days ago');
    expect(formatAgo(const Duration(hours: 23)), '23 h ago');
    expect(formatAgo(const Duration(minutes: 59)), '59 min ago');
  });

  test('an age in the future reads as just now', () {
    expect(formatAgo(const Duration(minutes: -5)), '0 min ago');
  });

  test('durations show minutes under an hour', () {
    expect(formatDuration(const Duration(minutes: 59)), '59m');
    expect(formatDuration(const Duration(hours: 5, minutes: 12)), '5h 12m');
    expect(formatShortDuration(const Duration(hours: 5, minutes: 12)), '5h');
    expect(formatShortDuration(const Duration(minutes: 59)), '59m');
  });

  test('sizes pick the unit that keeps small files readable', () {
    expect(formatSize(5), '1 KB');
    expect(formatSize(41000000), '41.0 MB');
    expect(formatSize(2500000000), '2.5 GB');
    // Never "1000 KB" or "1000.0 MB".
    expect(formatSize(999999), '1.0 MB');
    expect(formatSize(999960000), '1.0 GB');
  });

  test('asset facts leave out what the host did not report', () {
    String facts(int size, int downloads) =>
        assetFacts(Asset(fileName: 'a', sizeBytes: size, downloads: downloads));

    expect(facts(41000000, 18400), '41.0 MB · 18.4k downloads');
    expect(facts(0, 1), '1 download');
    expect(facts(41000000, 0), '41.0 MB');
    expect(facts(0, 0), isEmpty);
  });
}
