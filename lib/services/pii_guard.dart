/// Masks personal identifiers (emails, phone numbers, long IDs, known names)
/// before sending prompts to external AI models, then restores them locally.
class PiiMaskResult {
  final String maskedText;
  final Map<String, String> tokenMap;

  const PiiMaskResult(this.maskedText, this.tokenMap);
}

class PiiGuard {
  static PiiMaskResult mask(
    String text, {
    List<String> knownNames = const [],
  }) {
    final map = <String, String>{};
    var out = text;
    int emailIdx = 1;
    int phoneIdx = 1;
    int idIdx = 1;
    int personIdx = 1;

    String register(String prefix, int idx, String realVal) {
      for (final entry in map.entries) {
        if (entry.value == realVal) return entry.key;
      }
      final token = '[${prefix}_$idx]';
      map[token] = realVal;
      return token;
    }

    // 1. Mask email addresses
    out = out.replaceAllMapped(
      RegExp(r'\b[\w.+-]+@[\w-]+\.[\w.-]+\b'),
      (m) => register('EMAIL', emailIdx++, m.group(0)!),
    );

    // 2. Mask phone numbers (+966..., 05..., international formats)
    out = out.replaceAllMapped(
      RegExp(r'(?<!\w)(?:\+?\d[\d\s\-()]{6,16}\d)(?!\w)'),
      (m) {
        final raw = m.group(0)!;
        final digitsOnly = raw.replaceAll(RegExp(r'\D'), '');
        if (digitsOnly.length < 7 || digitsOnly.length > 16) return raw;
        // Skip ISO date-times like 2026-12-09 or HH:MM
        if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw.trim())) return raw;
        return register('PHONE', phoneIdx++, raw);
      },
    );

    // 3. Mask long numeric IDs / card / account numbers (8+ contiguous digits)
    out = out.replaceAllMapped(
      RegExp(r'\b\d{8,20}\b'),
      (m) => register('ID', idIdx++, m.group(0)!),
    );

    // 4. Mask known personal names (owner, contacts, senders)
    final sortedNames = knownNames
        .map((n) => n.trim())
        .where((n) => n.length >= 2)
        .toSet()
        .toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final name in sortedNames) {
      final escaped = RegExp.escape(name);
      final rx = RegExp('(?<!\\w)$escaped(?!\\w)', caseSensitive: false);
      if (rx.hasMatch(out)) {
        final tok = register('PERSON', personIdx++, name);
        out = out.replaceAll(rx, tok);
      }
    }

    return PiiMaskResult(out, map);
  }

  static String unmask(String text, Map<String, String> tokenMap) {
    var out = text;
    for (final entry in tokenMap.entries) {
      out = out.replaceAll(entry.key, entry.value);
    }
    return out;
  }
}
