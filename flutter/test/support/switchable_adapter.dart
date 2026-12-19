import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Like StubAdapter, but every field can change between requests — for a
/// server that is unreachable at first and answers later (RE532).
class SwitchableAdapter implements HttpClientAdapter {
  int statusCode = 200;
  Map<String, dynamic> body = const {};

  /// When set, requests throw this instead of answering.
  Object? failure;

  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final f = failure;
    if (f != null) throw f;
    return ResponseBody.fromString(
      jsonEncode(body),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
