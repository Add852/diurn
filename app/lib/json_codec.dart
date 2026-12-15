import 'dart:convert';

import 'package:flutter/foundation.dart';

dynamic _decode(String text) => jsonDecode(text);
String _encode(Object? value) => jsonEncode(value);

Future<dynamic> decodeJson(String text) async {
  if (kIsWeb || text.length < 256 * 1024) return _decode(text);
  try {
    return await compute(_decode, text);
  } catch (_) {
    return _decode(text);
  }
}

Future<String> encodeJson(Object? value) async {
  if (kIsWeb) return _encode(value);
  try {
    return await compute(_encode, value);
  } catch (_) {
    return _encode(value);
  }
}
