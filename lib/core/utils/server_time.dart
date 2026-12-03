DateTime? parseServerUtc(String? value) {
  if (value == null || value.trim().isEmpty) return null;
  var normalized = value.trim().replaceFirst(' ', 'T');
  if (!RegExp(r'(?:[zZ]|[+-]\d{2}:?\d{2})$').hasMatch(normalized)) {
    normalized += 'Z';
  }
  return DateTime.tryParse(normalized)?.toUtc();
}
