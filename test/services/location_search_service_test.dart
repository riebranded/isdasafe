import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:isdasafev2/services/location_search_service.dart';

const _functionUrl = 'https://example.supabase.co/functions/v1/places-search';

GooglePlacesLocationSearchService _service({
  required http.Client client,
  String? token = 'user-token',
}) => GooglePlacesLocationSearchService(
  functionUrl: _functionUrl,
  anonKey: 'anon-key',
  accessToken: () => token,
  client: client,
);

void main() {
  test(
    'Google Places: sends the query and session to the function; parses places',
    () async {
      late http.Request sent;
      final service = _service(
        client: MockClient((request) async {
          sent = request;
          return http.Response(
            jsonEncode({
              'places': [
                {
                  'displayName': {'text': 'Sitio Palaisdaan'},
                  'formattedAddress': 'Calumpit, Bulacan, Philippines',
                  'location': {'latitude': 14.9, 'longitude': 120.76},
                },
                {
                  'displayName': {'text': 'No location'},
                },
              ],
            }),
            200,
          );
        }),
      );

      final results = await service.search(' Palaisdaan ');

      expect(sent.url.toString(), _functionUrl);
      expect(sent.headers['Authorization'], 'Bearer user-token');
      expect(sent.headers['apikey'], 'anon-key');
      expect(sent.headers.keys, isNot(contains('X-Goog-Api-Key')));
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body, {'query': 'Palaisdaan'});
      expect(results.length, 1);
      expect(results.single.title, 'Sitio Palaisdaan');
      expect(results.single.subtitle, 'Calumpit, Bulacan, Philippines');
      expect(results.single.latitude, 14.9);
    },
  );

  test('Google Places: an API error is reported to the caller', () async {
    final service = _service(
      client: MockClient((_) async => http.Response('{}', 403)),
    );
    await expectLater(
      service.search('Calamba'),
      throwsA(isA<LocationSearchException>()),
    );
  });

  test('very short queries do not hit the network', () async {
    var called = false;
    final service = _service(
      client: MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }),
    );
    expect(await service.search('a'), isEmpty);
    expect(called, isFalse);
  });

  test('429 is reported as a busy search', () async {
    final service = _service(
      client: MockClient((_) async => http.Response('{}', 429)),
    );
    await expectLater(
      service.search('Calamba'),
      throwsA(isA<LocationSearchException>()),
    );
  });

  test('signed out: reported without hitting the network', () async {
    var called = false;
    final service = _service(
      token: null,
      client: MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      service.search('Calamba'),
      throwsA(isA<LocationSearchException>()),
    );
    expect(called, isFalse);
  });
}
