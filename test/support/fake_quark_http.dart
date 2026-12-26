import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/authenticated_service.dart';

/// Every request the shared client sent since the test began, oldest first.
final requests = <http.Request>[];

/// Starts every test in the enclosing group with no [requests], and puts the
/// real shared client back after each one. Call it once, where the file
/// declares its `setUp`s.
void useFakeQuark() {
  setUp(requests.clear);
  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });
}

/// Answers each request through the shared client with what [respond]
/// returns for it, recording it in [requests].
void answerWith(
  FutureOr<http.Response> Function(http.Request request) respond,
) {
  resetSharedHttpClient();
  sharedHttpClientFactory = () => MockClient((request) async {
    requests.add(request);
    return respond(request);
  });
}

/// Answers every request with [status] and [body] as JSON (or an empty body
/// when [body] is null), recording it.
void answer(int status, [Object? body]) => answerWith(
  (_) => http.Response(body == null ? '' : jsonEncode(body), status),
);

/// Answers every request with [status] and raw text [body], recording it.
void answerRaw(
  int status, [
  String body = '',
  Map<String, String> headers = const {},
]) => answerWith((_) => http.Response(body, status, headers: headers));

/// Answers every request with [status] and raw [body] bytes, recording it.
void answerBytes(
  int status,
  List<int> body, {
  Map<String, String> headers = const {},
}) => answerWith((_) => http.Response.bytes(body, status, headers: headers));

/// Answers each request by looking up `'METHOD /path'` and then `'/path'` in
/// [routes], falling back to [fallback] or an empty 404.
void answerRoutes(
  Map<String, FutureOr<http.Response> Function(http.Request request)> routes, {
  FutureOr<http.Response> Function(http.Request request)? fallback,
}) => answerWith((request) {
  final handler =
      routes['${request.method} ${request.url.path}'] ??
      routes[request.url.path];
  if (handler != null) return handler(request);
  return fallback?.call(request) ?? http.Response('', 404);
});
