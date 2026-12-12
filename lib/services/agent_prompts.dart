import 'dart:convert';

/// A ready-to-paste prompt for an outside AI (Claude or Gemini), produced by the
/// assistant when you ask for a presentation, PDF, spreadsheet, Word file or a rewrite.
class AgentPrompt {
  final String target; // Claude | Gemini
  final String kind; // pptx | xlsx | pdf | docx | rewrite
  final String text;

  const AgentPrompt(this.target, this.kind, this.text);

  static final RegExp _block = RegExp(r'\[\[PROMPT\|([^|\]]+)\|([^\]]*)\]\]\s*([\s\S]*?)\s*\[\[/PROMPT\]\]');

  /// Splits an assistant reply into its visible text and the attached prompts.
  static ({String text, List<AgentPrompt> prompts}) split(String reply) {
    final prompts = <AgentPrompt>[
      for (final m in _block.allMatches(reply)) AgentPrompt(m.group(1)!.trim(), m.group(2)!.trim(), m.group(3)!.trim()),
    ];
    return (text: reply.replaceAll(_block, '').trim(), prompts: prompts);
  }

  static String encodeList(List<AgentPrompt> list) =>
      jsonEncode([for (final p in list) {'target': p.target, 'kind': p.kind, 'text': p.text}]);

  static List<AgentPrompt> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      return [
        for (final e in jsonDecode(raw) as List)
          AgentPrompt('${(e as Map)['target']}', '${e['kind']}', '${e['text']}'),
      ];
    } catch (_) {
      return const [];
    }
  }

  static List<AgentPrompt> fromJsonList(dynamic raw) {
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map && (e['text'] ?? '').toString().trim().isNotEmpty)
          AgentPrompt('${e['target'] ?? 'Claude'}', '${e['kind'] ?? ''}', '${e['text']}'),
    ];
  }
}
