import 'package:flutter/services.dart';

/// A document another app (WhatsApp, Gmail, Files ...) shared to Personaa. The Android side copies it to the app cache.
class SharedFile {
  final String path;
  final String name;
  const SharedFile(this.path, this.name);
}

class SharedFiles {
  static const MethodChannel _ch = MethodChannel('personal_assistant/notifications');

  /// Takes the files shared since the last call. The copy can still be running for a big file, so this waits a little for it.
  static Future<List<SharedFile>> take() async {
    final out = <SharedFile>[];
    for (var i = 0; i < 40; i++) {
      Map<dynamic, dynamic>? r;
      try {
        r = await _ch.invokeMethod<Map<dynamic, dynamic>>('getSharedFiles');
      } catch (_) {
        return out;
      }
      if (r == null) return out;
      final files = r['files'];
      if (files is List) {
        for (final f in files) {
          if (f is Map && (f['path'] ?? '').toString().isNotEmpty) {
            out.add(SharedFile('${f['path']}', '${f['name'] ?? 'file'}'));
          }
        }
      }
      if (r['busy'] != true) break;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return out;
  }
}
