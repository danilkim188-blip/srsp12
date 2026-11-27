import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

const roleNames = {
  'tutor': 'Преподаватель',
  'coder': 'Программист',
  'translator': 'Переводчик',
  'advisor': 'Консультант',
};

class ChatState extends ChangeNotifier {
  ChatState(this.preferences);

  final SharedPreferences preferences;
  
  final _api = Api();
  Json? chat;
  List<Json> history = [];
  List<Json> messages = [];
  bool busy = false;
  bool sending = false;
  String? error;
  String partial = '';
  Json? pending;

  String? get id => chat?['id'] as String?;
  String get role => roleNames[chat?['role']] ?? 'Консультант';
  String get draftKey => 'pending:$id';

  String _describe(Object e) {
    if (e is TimeoutException)
      return 'Время ожидания истекло. Повторите запрос.';
    if (e is SocketException || e is http.ClientException) {
      return 'Нет связи с сервером. Проверьте сеть и запуск сервера.';
    }
    if (e is ApiException) return e.message;
    return 'Не удалось выполнить запрос. Попробуйте ещё раз.';
  }

  Future<bool> _load(Future<void> Function() action) async {
    if (busy || sending) return false;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await action();
      return true;
    } catch (e) {
      error = _describe(e);
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<bool> refresh() => _load(() async {
    history = (await _api.request('GET', '/api/conversations') as List)
        .cast<Json>();
  });

  Future<bool> create(String role) => _load(() async {
    chat = await _api.request('POST', '/api/conversations', {
      'role': role,
    }) as Json;
    messages = [];
    pending = null;
  });

  Future<bool> open(String chatId) => _load(() async {
    final loaded =
        await _api.request('GET', '/api/conversations/$chatId') as Json;
    chat = loaded;
    messages = (loaded['messages'] as List).cast<Json>();
    final saved = preferences.getString(draftKey);
    pending = saved == null ? null : jsonDecode(saved) as Json;
  });

  Future<bool> delete(String chatId) => _load(() async {
    await _api.request('DELETE', '/api/conversations/$chatId');
    await preferences.remove('pending:$chatId');
    history = history.where((item) => item['id'] != chatId).toList();
  });

  Future<bool> send({String? message, String? image}) async {
    if (sending || busy || id == null) return false;
    final retrying = message == null;
    if (retrying && pending == null) return false;
    if (!retrying && (pending != null || message.trim().isEmpty)) return false;
    // Stable per attempt so a retry after a lost response does not duplicate a turn.
    pending ??= {
      'conversationId': id,
      'requestId': List.generate(
        20,
        (_) => Random.secure().nextInt(16).toRadixString(16),
      ).join(),
      'message': message!.trim(),
      'time': DateTime.now().toIso8601String(),
      if (image != null) 'image': image,
    };
    sending = true;
    partial = '';
    error = null;
    notifyListeners();
    try {
      await preferences.setString(draftKey, jsonEncode(pending));
      final committed = await _api.send(pending!, (delta) {
        partial += delta;
        notifyListeners();
      });
      // Reload on retry because history may already include the same saved turn.
      if (retrying) {
        try {
          final refreshed =
              await _api.request('GET', '/api/conversations/$id') as Json;
          messages = (refreshed['messages'] as List).cast<Json>();
        } catch (_) {
          if (messages.isEmpty ||
              messages.last['time'] != committed.last['time']) {
            messages.addAll(committed);
          }
        }
      } else {
        messages.addAll(committed);
      }
      await preferences.remove(draftKey);
      pending = null;
      return true;
    } catch (e) {
      error = _describe(e);
      return false;
    } finally {
      partial = '';
      sending = false;
      notifyListeners();
    }
  }

  Future<void> discardPending() async {
    if (sending) return;
    await preferences.remove(draftKey);
    pending = null;
    error = null;
    notifyListeners();
  }
}
