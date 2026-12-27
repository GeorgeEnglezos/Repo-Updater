import '../models/project.dart';
import 'settings.dart';

/// [projects] under each of [folders] they are in, in that order, and those
/// in none last, under null. One in several comes once, under its first.
List<(Folder?, List<Project>)> byFolder(
  List<Project> projects,
  List<Folder> folders,
) {
  final known = {for (final f in folders) f.id};
  final groups = <String?, List<Project>>{};
  for (final p in projects) {
    (groups[p.folderIds.where(known.contains).firstOrNull] ??= []).add(p);
  }
  return [
    for (final f in <Folder?>[...folders, null])
      if (groups[f?.id] case final ps?) (f, ps),
  ];
}

/// [projects] in the order [sort] asks for. Ties go by name.
List<Project> sortProjects(List<Project> projects, LibrarySort sort) {
  if (sort == LibrarySort.added) return projects;
  int byName(Project a, Project b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());
  // A project with no release goes last.
  final never = DateTime(0);
  return [...projects]..sort((a, b) {
    final first = switch (sort) {
      LibrarySort.release => (b.latestRelease?.publishedAt ?? never).compareTo(
        a.latestRelease?.publishedAt ?? never,
      ),
      // The states are listed with what needs attention first.
      LibrarySort.status => a.state.index.compareTo(b.state.index),
      LibrarySort.added || LibrarySort.name => 0,
    };
    return first != 0 ? first : byName(a, b);
  });
}
