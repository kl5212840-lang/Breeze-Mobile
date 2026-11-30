import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zephyr/network/http/picture/picture.dart';
import 'package:zephyr/network/http/wind_http.dart';
import 'package:zephyr/page/webdav_sync/method/method.dart';
import 'package:zephyr/service/http_retry_after.dart';
import 'package:zephyr/service/image_recovery.dart';
import 'package:zephyr/src/rust/api/http.dart' as rust;
import 'package:zephyr/src/rust/frb_generated.dart';

class _Client implements rust.HttpClient {
  final methods = <String?>[];
  final statusByMethod = <String, int>{};
  String? retryAfter;

  @override
  Future<rust.FetchResponse> fetch({
    required String url,
    rust.FetchInit? init,
  }) async {
    methods.add(init?.method);
    final status = statusByMethod[init?.method] ?? 200;
    return rust.FetchResponse(
      status: status,
      statusText: 'reason phrase',
      ok: status >= 200 && status < 300,
      headers: {if (retryAfter case final header?) 'RETRY-AFTER': header},
      body: Uint8List.fromList(utf8.encode('fixture private server body')),
      url: 'https://fixture.invalid/path?token=fixture-private',
      redirected: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api extends RustLibApi {
  final client = _Client();

  @override
  rust.HttpClient crateApiHttpHttpClientCreate({
    rust.HttpClientOptions? options,
  }) => client;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Api api;
  setUp(() {
    api = _Api();
    RustLib.initMock(api: api);
  });
  tearDown(RustLib.dispose);

  for (final status in [401, 403, 429]) {
    test('raw and checked HTTP $status keep the original response', () async {
      api.client.statusByMethod['GET'] = status;
      api.client.retryAfter = status == 429 ? '120' : null;
      final response = await fetch('https://fixture.invalid/path');
      expect(response.ok, isFalse);
      expect(response.status, status);
      expect(response.text, 'fixture private server body');
      expect(
        () => response.requireSuccess(operation: 'Fixture request'),
        throwsA(
          isA<FetchException>()
              .having((error) => error.response, 'response', same(response))
              .having(
                (error) => error.toString(),
                'safe log',
                'Fixture request (HTTP $status)',
              ),
        ),
      );
      final iconError = DownloadPictureHttpException(
        response.url,
        response.statusText,
        statusCode: status,
        responseBodyLength: response.body.length,
        retryAfter: response.retryAfter,
      );
      expect(imageFailureIsTransient(iconError), status == 429);
      expect(
        httpRetryAfterDelay(iconError.toString(), now: DateTime.utc(2026)),
        status == 429 ? const Duration(seconds: 120) : isNull,
      );
    });
  }

  test(
    'WebDAV probe accepts a missing collection but keeps auth failures',
    () async {
      api.client.statusByMethod['PROPFIND'] = 404;
      await testWebDavServer('https://fixture.invalid', 'anonymous', 'unused');
      expect(api.client.methods, ['OPTIONS', 'PROPFIND']);

      api.client.statusByMethod['PROPFIND'] = 401;
      await expectLater(
        testWebDavServer('https://fixture.invalid', 'anonymous', 'unused'),
        throwsA(
          isA<FetchException>()
              .having((error) => error.response.status, 'status', 401)
              .having(
                (error) => error.response.text,
                'body',
                'fixture private server body',
              ),
        ),
      );
    },
  );
}
