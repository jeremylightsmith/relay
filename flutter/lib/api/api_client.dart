import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config.dart';
import '../features/auth/auth_controller.dart';

/// A failed call to the JSON API, surfaced to the UI as a message rather than a
/// raw DioException. [statusCode] is null for transport failures (offline, DNS).
class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'ApiException(${statusCode ?? 'transport'}): $message';
}

/// No bearer token available (D5). Distinct so the inbox can say *why* it can't
/// load instead of rendering an empty — i.e. "caught up" — queue.
class MissingTokenException extends ApiException {
  const MissingTokenException()
    : super(
        'Signed in, but no API token was returned — the inbox cannot load. '
        '(RLY-78 must return a bearer token from sign-in.)',
      );
}

/// Attaches `Authorization: Bearer <token>` when a token exists, and omits the
/// header entirely when it does not. Reads the token per-request via [tokenReader]
/// so a token arriving after client construction is picked up without a rebuild.
///
/// With no token, [obtainToken] (when given) runs first and the token is read
/// again — RE532: a launch that couldn't reach the server holds a session with
/// no token yet, and this is how it gets one once the server is back.
class BearerInterceptor extends Interceptor {
  BearerInterceptor(this.tokenReader, {this.obtainToken});

  final String? Function() tokenReader;
  final Future<void> Function()? obtainToken;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    var token = tokenReader();
    final obtain = obtainToken;
    if ((token == null || token.isEmpty) && obtain != null) {
      await obtain();
      token = tokenReader();
    }
    if (token != null && token.isNotEmpty) {
      options.headers['Authorization'] = 'Bearer $token';
    }
    handler.next(options);
  }
}

/// The raw status + decoded body of a call. Unlike [ApiClient.getJson], which
/// collapses a non-200 into an [ApiException] message, this hands the body back
/// intact — callers that branch on the API's error *codes* need them.
class ApiResponse {
  const ApiResponse(this.statusCode, this.data);

  final int? statusCode;
  final dynamic data;
}

/// The shared client for the bearer-authenticated `/api/all/*` scope (RLY-80).
///
/// Deliberately its own Dio, not the cookie-jar client in `features/auth/http_providers.dart`:
/// that one carries the session cookie for `/api/auth/*`, while `/api/all/*` is bearer-only
/// (chosen to avoid a CSRF surface). Introduced here because RLY-85 is the first native
/// surface to call it; RLY-87 / 88 / 89 are expected to reuse it.
class ApiClient {
  ApiClient({
    required String? Function() tokenReader,
    Future<void> Function()? obtainToken,
    Dio? dio,
    String? baseUrl,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               baseUrl: baseUrl ?? AppConfig.baseUrl,
               // Treat 4xx as a normal response so we can read the error body.
               validateStatus: (s) => s != null && s < 500,
             ),
           ) {
    _dio.interceptors.add(
      BearerInterceptor(tokenReader, obtainToken: obtainToken),
    );
  }

  final Dio _dio;

  /// Exposed so tests can swap the adapter.
  Dio get dio => _dio;

  /// GETs [path] and returns the decoded JSON body, or throws [ApiException].
  Future<dynamic> getJson(String path) async {
    try {
      final resp = await _dio.get<dynamic>(path);
      if (resp.statusCode != 200) {
        throw ApiException(
          _messageFrom(resp.data) ?? 'Request failed (${resp.statusCode}).',
          statusCode: resp.statusCode,
        );
      }
      return resp.data;
    } on DioException catch (e) {
      throw ApiException(
        e.message ?? 'Network error — could not reach Hamaca.',
      );
    }
  }

  /// POSTs [body] to [path]. Only transport failures throw ([ApiException]); every
  /// answer the server actually gave — including 4xx — comes back as an [ApiResponse].
  Future<ApiResponse> postJson(String path, Map<String, dynamic> body) async {
    try {
      final resp = await _dio.post<dynamic>(path, data: body);
      return ApiResponse(resp.statusCode, resp.data);
    } on DioException catch (e) {
      throw ApiException(
        e.message ?? 'Network error — could not reach Hamaca.',
      );
    }
  }

  /// DELETEs [path] with a JSON [body]. Like [postJson]: only transport failures
  /// throw ([ApiException]); every server answer, 4xx included, comes back as
  /// an [ApiResponse].
  Future<ApiResponse> deleteJson(String path, Map<String, dynamic> body) async {
    try {
      final resp = await _dio.delete<dynamic>(path, data: body);
      return ApiResponse(resp.statusCode, resp.data);
    } on DioException catch (e) {
      throw ApiException(
        e.message ?? 'Network error — could not reach Hamaca.',
      );
    }
  }

  String? _messageFrom(dynamic body) {
    if (body is Map && body['error'] is Map) {
      return (body['error'] as Map)['message'] as String?;
    }
    return null;
  }
}

/// The bearer token seam (D5). A plain provider so tests override it with a value
/// instead of driving the whole Google sign-in flow.
///
/// Sourced from the live auth session (RLY-78): both native sign-in and the
/// session verify mint one, so it follows the session rather than being stored.
/// Null whenever there is no session — the inbox then says why it cannot load
/// instead of rendering an empty, "all caught up" queue.
final authTokenProvider = Provider<String?>(
  (ref) => ref.watch(authProvider.select((s) => s.token)),
);

final apiClientProvider = Provider<ApiClient>(
  (ref) => ApiClient(
    tokenReader: () => ref.read(authTokenProvider),
    // RE532: an offline-restored session re-verifies (and gets its token)
    // on the first /api/all call made once the server is back.
    obtainToken: () => ref.read(authProvider.notifier).reverify(),
  ),
);
