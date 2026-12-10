/// Masks personal and confidential business identifiers (emails, phones,
/// IBANs, CR/VAT/National IDs, cards, company names, known personal names, and
/// custom confidential terms) before sending prompts to external AI models, then
/// restores them locally.
class PiiMaskResult {
  final String maskedText;
  final Map<String, String> tokenMap;

  const PiiMaskResult(this.maskedText, this.tokenMap);
}

class PiiGuard {
  static PiiMaskResult mask(
    String text, {
    List<String> knownNames = const [],
    List<String> confidentialTerms = const [],
  }) {
    final map = <String, String>{};
    var out = text;
    int emailIdx = 1;
    int ibanIdx = 1;
    int cardIdx = 1;
    int phoneIdx = 1;
    int crIdx = 1;
    int vatIdx = 1;
    int idIdx = 1;
    int swiftIdx = 1;
    int companyIdx = 1;
    int personIdx = 1;
    int secretIdx = 1;

    String register(String prefix, int idx, String realVal) {
      for (final entry in map.entries) {
        if (entry.value == realVal) return entry.key;
      }
      final token = '[${prefix}_$idx]';
      map[token] = realVal;
      return token;
    }

    // 0. User-configured confidential terms (company names, project codes, clients)
    final sortedTerms = confidentialTerms
        .map((t) => t.trim())
        .where((t) => t.length >= 2)
        .toSet()
        .toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final term in sortedTerms) {
      final rx = RegExp('(?<!\\w)${RegExp.escape(term)}(?!\\w)', caseSensitive: false);
      if (rx.hasMatch(out)) {
        final tok = register('CONFIDENTIAL', secretIdx++, term);
        out = out.replaceAll(rx, tok);
      }
    }

    // 1. Mask email addresses
    out = out.replaceAllMapped(
      RegExp(r'\b[\w.+-]+@[\w-]+\.[\w.-]+\b'),
      (m) => register('EMAIL', emailIdx++, m.group(0)!),
    );

    // 2. Mask IBANs (e.g. SA03 8000 0000 6080 1016 7519, DE89...)
    out = out.replaceAllMapped(
      RegExp(r'\b[A-Z]{2}\d{2}(?:[\s\-]?[A-Z0-9]){10,28}\b', caseSensitive: false),
      (m) {
        final compact = m.group(0)!.replaceAll(RegExp(r'[\s\-]'), '');
        if (compact.length < 14 || compact.length > 34) return m.group(0)!;
        return register('IBAN', ibanIdx++, m.group(0)!);
      },
    );

    // 3. Mask labeled SWIFT/BIC codes
    out = out.replaceAllMapped(
      RegExp(r'\b(?:SWIFT|BIC)\s*[:#\-]?\s*([A-Z]{6}[A-Z0-9]{2}(?:[A-Z0-9]{3})?)\b',
          caseSensitive: false),
      (m) => m.group(0)!.replaceFirst(
            m.group(1)!,
            register('SWIFT', swiftIdx++, m.group(1)!),
          ),
    );

    // 4. Mask labeled CR / Commercial Registration / VAT / Tax / Account / Passport
    out = out.replaceAllMapped(
      RegExp(
        r'(?:CR(?:\s*No\.?|\s*Number)?|Commercial\s*Registration|سجل\s*تجاري|رقم\s*السجل)\s*[:#\-]?\s*([A-Z0-9\-]{6,20})',
        caseSensitive: false,
      ),
      (m) => m.group(0)!.replaceFirst(
            m.group(1)!,
            register('CR', crIdx++, m.group(1)!),
          ),
    );
    out = out.replaceAllMapped(
      RegExp(
        r'(?:VAT(?:\s*ID|\s*No\.?|\s*Number)?|Tax\s*ID|TIN|الرقم\s*الضريبي)\s*[:#\-]?\s*([A-Z0-9\-]{8,20})',
        caseSensitive: false,
      ),
      (m) => m.group(0)!.replaceFirst(
            m.group(1)!,
            register('VAT', vatIdx++, m.group(1)!),
          ),
    );
    out = out.replaceAllMapped(
      RegExp(
        r'(?:Account(?:\s*No\.?|\s*Number)?|Iqama|National\s*ID|Passport|رقم\s*الحساب|الهوية|الإقامة)\s*[:#\-]?\s*([A-Z0-9\-]{6,24})',
        caseSensitive: false,
      ),
      (m) => m.group(0)!.replaceFirst(
            m.group(1)!,
            register('ID', idIdx++, m.group(1)!),
          ),
    );

    // 5. Mask payment card numbers (13-19 digits with spaces or dashes)
    out = out.replaceAllMapped(
      RegExp(r'\b(?:\d{4}[\s\-]){3}\d{1,7}\b'),
      (m) => register('CARD', cardIdx++, m.group(0)!),
    );

    // 6. Mask phone numbers (+966..., 05..., international formats)
    out = out.replaceAllMapped(
      RegExp(r'(?<!\w)(?:\+?\d[\d\s\-()]{6,16}\d)(?!\w)'),
      (m) {
        final raw = m.group(0)!;
        final digitsOnly = raw.replaceAll(RegExp(r'\D'), '');
        if (digitsOnly.length < 7 || digitsOnly.length > 16) return raw;
        if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw.trim())) return raw;
        return register('PHONE', phoneIdx++, raw);
      },
    );

    // 7. Mask long numeric IDs / 15-digit Saudi VAT / CR / account numbers (8+ contiguous digits)
    out = out.replaceAllMapped(
      RegExp(r'\b\d{8,20}\b'),
      (m) => register('ID', idIdx++, m.group(0)!),
    );

    // 8. Mask English & Arabic company/organization names
    out = out.replaceAllMapped(
      RegExp(
        r'\b(?:[A-Z][A-Za-z0-9&.\-]{1,}\s+){1,5}(?:LLC|L\.L\.C\.?|Ltd\.?|Limited|Inc\.?|Corp\.?|Corporation|Co\.?|Est\.?|Holding|Holdings|Group|Partners|Contracting|Trading)\b',
      ),
      (m) => register('COMPANY', companyIdx++, m.group(0)!),
    );
    out = out.replaceAllMapped(
      RegExp(r'(?:شركة|مؤسسة|مجموعة)\s+[\u0600-\u06FFA-Za-z0-9\-]+(?:\s+[\u0600-\u06FFA-Za-z0-9\-]+){0,3}'),
      (m) => register('COMPANY', companyIdx++, m.group(0)!),
    );

    // 9. Mask known personal names (owner, contacts, senders)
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
