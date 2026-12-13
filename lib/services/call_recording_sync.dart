import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/call_archive_models.dart';
import 'api_client.dart';

/// Gets call recordings to the PC for transcription:
///  1. recordings the phone's own call recorder saved (Samsung, Xiaomi...): picked up from the media library,
///  2. conversations recorded with the microphone inside Personaa (speaker-phone or in person).
/// Uploads wait for Wi-Fi when "Wi-Fi only" is on, so mobile data is not used. Audio is deleted on the PC after transcribing.
class CallRecordingSync {
  static const MethodChannel _ch = MethodChannel('personal_assistant/notifications');
  static const _kSince = 'callrec_since_sec';
  static const _kDone = 'callrec_done_keys';
  static const _kPendingMic = 'callrec_pending_mic';
  static const _kVnSince = 'voicenote_since_sec';
  static const _kVnDone = 'voicenote_done_keys';
  static const int _maxBytes = 150 * 1024 * 1024;
  static bool _running = false;

  static bool get available => !kIsWeb && Platform.isAndroid;

  static Future<Map<String, dynamic>> info() async {
    if (!available) return const {};
    try {
      return Map<String, dynamic>.from(await _ch.invokeMapMethod<String, dynamic>('callRecInfo') ?? const {});
    } catch (_) {
      return const {};
    }
  }

  /// WhatsApp voice notes: {access: audio permission, folder: a voice-notes folder was chosen}.
  static Future<Map<String, dynamic>> voiceInfo() async {
    if (!available) return const {};
    try {
      return Map<String, dynamic>.from(await _ch.invokeMapMethod<String, dynamic>('voiceNoteInfo') ?? const {});
    } catch (_) {
      return const {};
    }
  }

  /// Lets the person choose the WhatsApp voice-notes folder once (needed on phones that hide it from the media library).
  static Future<bool> pickVoiceFolder() async {
    if (!available) return false;
    try {
      return (await _ch.invokeMethod<bool>('voiceNotePickFolder')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isMetered() async {
    try {
      return (await _ch.invokeMethod<bool>('netMetered')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Asks for permission to read the phone's audio files (needed to find the call recorder's files).
  static Future<bool> requestAccess() async {
    if (!available) return false;
    final sdk = (await info())['sdk'] as int? ?? 0;
    final p = sdk >= 33 ? Permission.audio : Permission.storage;
    final st = await p.request();
    return st.isGranted;
  }

  static Future<bool> openPhoneApp() async {
    try {
      return (await _ch.invokeMethod<bool>('openPhoneApp')) ?? false;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------ microphone recording

  static Future<bool> startRecording() async {
    try {
      return (await _ch.invokeMethod<bool>('convRecStart')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Stops the recording and keeps it for upload (sent now, or when Wi-Fi is back). Returns the length in seconds, or null.
  static Future<int?> stopRecording(ApiClient api) async {
    Map<String, dynamic>? r;
    try {
      final raw = await _ch.invokeMapMethod<String, dynamic>('convRecStop');
      r = raw == null ? null : Map<String, dynamic>.from(raw);
    } catch (_) {}
    if (r == null) return null;
    final p = await SharedPreferences.getInstance();
    final list = _readList(p.getString(_kPendingMic));
    list.add({
      'path': r['path'].toString(),
      'seconds': (r['seconds'] as num?)?.toInt() ?? 0,
      'started': DateTime.now().subtract(Duration(seconds: (r['seconds'] as num?)?.toInt() ?? 0)).toIso8601String(),
    });
    await p.setString(_kPendingMic, jsonEncode(list));
    await run(api, force: true);
    return (r['seconds'] as num?)?.toInt() ?? 0;
  }

  static List<Map<String, dynamic>> _readList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    try {
      return [for (final e in jsonDecode(raw) as List) Map<String, dynamic>.from(e as Map)];
    } catch (_) {
      return [];
    }
  }

  static Future<int> pendingMicCount() async {
    final p = await SharedPreferences.getInstance();
    return _readList(p.getString(_kPendingMic)).length;
  }

  // ------------------------------------------------------------------ the periodic job

  /// Uploads what is waiting. Safe to call often; does nothing unless transcripts are switched on in Settings.
  static Future<void> run(ApiClient api, {bool force = false}) async {
    if (!available || api.isStandalone || _running) return;
    _running = true;
    try {
      final p = await SharedPreferences.getInstance();
      final CallArchiveSettings s;
      try {
        s = await api.fetchCallSettings();
      } catch (_) {
        return; // PC not reachable now: try again on the next sync
      }
      if (!s.enabled) return;
      final waitForWifi = s.wifiOnly && await isMetered();

      // 1) microphone recordings waiting for upload
      if (s.mic && !waitForWifi) {
        final list = _readList(p.getString(_kPendingMic));
        final keep = <Map<String, dynamic>>[];
        for (final e in list) {
          final f = File(e['path'].toString());
          if (!await f.exists()) continue;
          try {
            final bytes = await f.readAsBytes();
            await api.uploadCallAudio(
              Uint8List.fromList(bytes),
              source: 'mic',
              key: 'mic:${e['path']}',
              fileName: 'recording.wav',
              startedIso: e['started'].toString(),
            );
            await f.delete();
          } catch (_) {
            keep.add(e); // upload failed: keep the file and try again later
          }
        }
        await p.setString(_kPendingMic, jsonEncode(keep));
      }

      // 2) the phone's own call recordings
      if (s.phoneRecordings && !waitForWifi && ((await info())['access'] == true)) {
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        // First time: only recordings made from now on (old calls are never uploaded by surprise).
        var since = p.getInt(_kSince) ?? 0;
        if (since == 0) {
          since = nowSec;
          await p.setInt(_kSince, since);
        }
        final raw = await _ch.invokeListMethod<dynamic>('callRecScan', {'sinceSec': since, 'limit': 5}) ?? const [];
        final done = (p.getStringList(_kDone) ?? <String>[]).toList();
        for (final item in raw) {
          final m = Map<String, dynamic>.from(item as Map);
          final id = (m['id'] as num).toInt();
          final size = (m['size'] as num?)?.toInt() ?? 0;
          final key = 'ms:$id:$size';
          final added = (m['addedSec'] as num?)?.toInt() ?? since;
          if (done.contains(key) || size > _maxBytes || ((m['durationMs'] as num?)?.toInt() ?? 0) < 3000) {
            since = added > since ? added : since;
            continue;
          }
          final Uint8List? bytes;
          try {
            bytes = await _ch.invokeMethod<Uint8List>('callRecRead', {'id': id});
          } catch (_) {
            break;
          }
          if (bytes == null || bytes.isEmpty) {
            since = added > since ? added : since;
            continue;
          }
          final who = RecordingNameParser.parse((m['name'] ?? '').toString());
          try {
            await api.uploadCallAudio(
              bytes,
              source: 'phone_recording',
              key: key,
              fileName: (m['name'] ?? 'call.m4a').toString(),
              startedIso: DateTime.fromMillisecondsSinceEpoch(added * 1000).toIso8601String(),
              callerName: who.name,
              callerNumber: who.number,
            );
            done.add(key);
            since = added > since ? added : since;
          } catch (_) {
            break; // keep this one for the next round
          }
        }
        if (done.length > 500) done.removeRange(0, done.length - 500);
        await p.setStringList(_kDone, done);
        await p.setInt(_kSince, since);
      }

      // 3) WhatsApp voice messages: sent to the PC, written out as text and analysed there
      if (s.voiceNotes && !waitForWifi) {
        final vi = await voiceInfo();
        if (vi['access'] == true || vi['folder'] == true) {
          final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          var since = p.getInt(_kVnSince) ?? 0;
          if (since == 0) {
            since = nowSec - 120; // first time: only voice notes from now on
            await p.setInt(_kVnSince, since);
          }
          final raw = await _ch.invokeListMethod<dynamic>('voiceNoteScan', {'sinceSec': since, 'limit': 8}) ?? const [];
          final done = (p.getStringList(_kVnDone) ?? <String>[]).toList();
          for (final item in raw) {
            final m = Map<String, dynamic>.from(item as Map);
            final size = (m['size'] as num?)?.toInt() ?? 0;
            final name = (m['name'] ?? 'voice.opus').toString();
            final key = 'vn:$name:$size';
            final added = (m['addedSec'] as num?)?.toInt() ?? since;
            if (done.contains(key) || size > 40 * 1024 * 1024) {
              since = added > since ? added : since;
              continue;
            }
            final Uint8List? bytes;
            try {
              bytes = await _ch.invokeMethod<Uint8List>('voiceNoteRead', {'ref': m['ref']});
            } catch (_) {
              break;
            }
            if (bytes == null || bytes.isEmpty) {
              since = added > since ? added : since;
              continue;
            }
            try {
              await api.uploadCallAudio(
                bytes,
                source: 'voice_note',
                key: key,
                fileName: name,
                startedIso: DateTime.fromMillisecondsSinceEpoch(added * 1000).toIso8601String(),
                callerName: (m['sender'] ?? '').toString(),
                callerNumber: (m['number'] ?? '').toString(),
              );
              done.add(key);
              since = added > since ? added : since;
            } catch (_) {
              break; // keep this one for the next round
            }
          }
          if (done.length > 500) done.removeRange(0, done.length - 500);
          await p.setStringList(_kVnDone, done);
          await p.setInt(_kVnSince, since);
        }
      }
    } finally {
      _running = false;
    }
  }
}
