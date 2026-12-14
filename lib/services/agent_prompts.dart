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
  /// A `[[FILE|...]]` marker (see [AgentFile]) is removed from the text too.
  static ({String text, List<AgentPrompt> prompts}) split(String reply) {
    final prompts = <AgentPrompt>[
      for (final m in _block.allMatches(reply)) AgentPrompt(m.group(1)!.trim(), m.group(2)!.trim(), m.group(3)!.trim()),
    ];
    return (text: reply.replaceAll(_block, '').replaceAll(AgentFile.marker, '').trim(), prompts: prompts);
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

/// A Word / PowerPoint / Excel file the PC built or updated for a chat request.
class AgentFile {
  final String id;
  final String name;
  final String kind; // docx | pptx | xlsx
  final String version;

  const AgentFile(this.id, this.name, this.kind, this.version);

  static final RegExp marker = RegExp(r'\[\[FILE\|(\d+)\|([^|\]]*)\|([^|\]]*)\|(\d+)\]\]');

  /// The file named in a reply, or null.
  static AgentFile? find(String reply) {
    final m = marker.firstMatch(reply);
    if (m == null) return null;
    return AgentFile(m.group(1)!, m.group(2)!.trim(), m.group(3)!.trim(), m.group(4)!);
  }

  String encode() => '$id|$name|$kind|$version';

  static AgentFile? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final p = raw.split('|');
    if (p.length < 4) return null;
    return AgentFile(p[0], p[1], p[2], p[3]);
  }
}
