import '../models/project.dart';
import 'settings.dart';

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
