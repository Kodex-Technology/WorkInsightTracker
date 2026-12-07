class AppVersion implements Comparable<AppVersion> {
  AppVersion._(this.parts);

  final List<int> parts;

  static AppVersion? tryParse(String value) {
    var version = value.trim();
    if (version.isEmpty) return null;
    final buildIndex = version.indexOf('+');
    if (buildIndex >= 0) version = version.substring(0, buildIndex);
    final suffixIndex = version.indexOf('-');
    if (suffixIndex >= 0) version = version.substring(0, suffixIndex);
    if (!RegExp(r'^\d+(?:\.\d+)*$').hasMatch(version)) return null;
    return AppVersion._(version.split('.').map(int.parse).toList());
  }

  @override
  int compareTo(AppVersion other) {
    final count = parts.length > other.parts.length
        ? parts.length
        : other.parts.length;
    for (var index = 0; index < count; index++) {
      final left = index < parts.length ? parts[index] : 0;
      final right = index < other.parts.length ? other.parts[index] : 0;
      final comparison = left.compareTo(right);
      if (comparison != 0) return comparison;
    }
    return 0;
  }

  @override
  String toString() => parts.join('.');
}
