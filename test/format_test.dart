import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/format.dart';

void main() {
  test('the count of changed programs is a word while it is short', () {
    expect(programsChanged(1), startsWith('One program changed'));
    expect(programsChanged(2), startsWith('Two programs changed'));
    expect(programsChanged(7), startsWith('Seven programs'));
    expect(programsChanged(8), startsWith('8 programs'));
  });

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

  test('an age under a minute, or in the future, reads as just now', () {
    expect(formatAgo(const Duration(seconds: 59)), 'just now');
    expect(formatAgo(const Duration(minutes: -5)), 'just now');
  });

  test('a wait never reads as zero, and ends at the next check', () {
    expect(readyIn(const Duration(seconds: 30)), 'ready in under a minute');
    expect(readyIn(Duration.zero), 'ready at next check');
    expect(waitLabel(Duration.zero), 'Ready at next check');
  });

  test('a wait rounds up, an age down', () {
    const nearly = Duration(hours: 1, minutes: 59);
    expect(formatDuration(nearly), '1 h');
    expect(formatWait(nearly), '2 h');
    expect(formatWait(const Duration(hours: 47)), '2 days');
    expect(formatWait(const Duration(hours: 5)), '5 h');
    // Never "60 min" or "24 h".
    expect(formatWait(const Duration(minutes: 59, seconds: 30)), '1 h');
    expect(formatWait(const Duration(hours: 23, minutes: 30)), '1 day');
    expect(readyIn(nearly), 'ready in 2 h');
  });

  test('a count takes the plural for all but one', () {
    expect(plural(0, 'project'), '0 projects');
    expect(plural(1, 'project'), '1 project');
    expect(plural(2, 'project'), '2 projects');
    expect(plural(1, 'link was', 'links were'), '1 link was');
    expect(plural(2, 'link was', 'links were'), '2 links were');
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
