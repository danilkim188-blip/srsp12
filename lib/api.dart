import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

class ApiException implements Exception {
  const ApiException(this.message);
  final String message;
}

class Api {
  static const base = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:3000',
  );

  Future<dynamic> request(String method, String path, [Json? body]) async {
    final client = http.Client();
    try {
      final request = http.Request(method, Uri.parse('$base$path'));
      if (body != null) {
        request.headers['content-type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      final response = await () async {
        return http.Response.fromStream(await client.send(request));
      }().timeout(const Duration(seconds: 12));
      final result = response.bodyBytes.isEmpty
          ? null
          : jsonDecode(utf8.decode(response.bodyBytes));
      if (response.statusCode >= 400) {
        throw ApiException(result?['error'] as String? ?? 'Ошибка сервера.');
      }
      return result;
    } finally {
      client.close();
    }
  }

  Future<List<Json>> send(Json body, void Function(String) onDelta) async {
    final client = http.Client();
    const timeout = Duration(seconds: 75);
    try {
      final request = http.Request('POST', Uri.parse('$base/api/chat'))
        ..headers.addAll({
          'content-type': 'application/json',
          'accept': 'text/event-stream',
        })
        ..body = jsonEncode(body);
      final response = await client.send(request).timeout(timeout);
      final decoded = response.stream.timeout(timeout).transform(utf8.decoder);
      if (response.statusCode >= 400) {
        final result = jsonDecode(await decoded.join()) as Json;
        throw ApiException(result['error'] as String);
      }
      await for (final line in decoded.transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final event = jsonDecode(line.substring(5)) as Json;
        if (event['delta'] case final String part) onDelta(part);
        if (event['success'] == false) {
          throw ApiException(event['error'] as String);
        }
        if (event['success'] == true) {
          return (event['messages'] as List).cast<Json>();
        }
      }
      throw const ApiException('Соединение прервалось. Повторите отправку.');
    } finally {
      client.close();
    }
  }
}
