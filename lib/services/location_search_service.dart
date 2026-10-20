import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// One place returned by a location search.
class PlaceResult {
  const PlaceResult({
    required this.displayName,
    required this.latitude,
    required this.longitude,
  });

  /// Full, comma-separated address, e.g. "Calamba, Laguna, Calabarzon, Philippines".
  final String displayName;
  final double latitude;
  final double longitude;

  /// First part of [displayName] — the place's own name.
  String get title => displayName.split(',').first.trim();

  /// The rest of [displayName] (province, region, ...), or empty.
  String get subtitle {
    final parts = displayName.split(',');
    return parts.length < 2
        ? ''
        : parts.skip(1).map((p) => p.trim()).join(', ');
  }
}

/// Thrown when a search can't be completed; [message] is safe to show.
class LocationSearchException implements Exception {
  const LocationSearchException(this.message);
  final String message;

  @override
  String toString() => 'LocationSearchException: $message';
}

/// Turns a typed place name into coordinates. Abstract so the add-pond dialog
/// can be tested without the network.
abstract class LocationSearchService {
  /// Returns up to a handful of matches (empty if nothing was found); throws
  /// [LocationSearchException] if the search itself fails.
  Future<List<PlaceResult>> search(String query);
}

/// Searches Google Places (Places API (New) "Text Search"), restricted to the
/// Philippines, through the `places-search` Edge Function, which holds the
/// Google key (its `GOOGLE_PLACES_KEY` secret) so the app never ships it.
/// Only signed-in users can search: the request carries their session.
class GooglePlacesLocationSearchService implements LocationSearchService {
  GooglePlacesLocationSearchService({
    required this.functionUrl,
    required this.anonKey,
    required this.accessToken,
    http.Client? client,
  }) : _client = client ?? http.Client();

  /// `<SUPABASE_URL>/functions/v1/places-search`.
  final String functionUrl;
  final String anonKey;

  /// The signed-in user's access token, or null when signed out.
  final String? Function() accessToken;
  final http.Client _client;

  @override
  Future<List<PlaceResult>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) return const [];

    final token = accessToken();
    if (token == null) {
      throw const LocationSearchException(
        'Sign in again to search for places.',
      );
    }

    try {
      final response = await _client
          .post(
            Uri.parse(functionUrl),
            headers: {
              'Content-Type': 'application/json',
              'apikey': anonKey,
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({'query': trimmed}),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 429) {
        throw const LocationSearchException(
          'Search is busy right now. Please try again in a moment.',
        );
      }
      if (response.statusCode != 200) {
        debugPrint(
          'GooglePlacesLocationSearchService: ${response.statusCode} ${response.body}',
        );
        throw const LocationSearchException(
          "Couldn't search for places right now. Please try again.",
        );
      }
      final data = jsonDecode(response.body);
      final places = data is Map ? data['places'] : null;
      if (places is! List) return const [];

      final results = <PlaceResult>[];
      for (final place in places) {
        if (place is! Map) continue;
        final location = place['location'];
        if (location is! Map ||
            location['latitude'] is! num ||
            location['longitude'] is! num) {
          continue;
        }
        final name = (place['displayName'] as Map?)?['text'];
        final address = place['formattedAddress'];
        // "Name, address" so [PlaceResult.title] is the place's own name.
        final parts = <String>[
          if (name is String && name.trim().isNotEmpty) name.trim(),
          if (address is String &&
              address.trim().isNotEmpty &&
              address.trim() != name)
            address.trim(),
        ];
        if (parts.isEmpty) continue;
        results.add(
          PlaceResult(
            displayName: parts.join(', '),
            latitude: (location['latitude'] as num).toDouble(),
            longitude: (location['longitude'] as num).toDouble(),
          ),
        );
      }
      debugPrint(
        'LocationSearch: "$trimmed" -> Google Places (${results.length} results)',
      );
      return results;
    } on LocationSearchException {
      rethrow;
    } on TimeoutException {
      throw const LocationSearchException(
        'The search timed out. Check your connection and try again.',
      );
    } catch (e) {
      debugPrint('GooglePlacesLocationSearchService: $e');
      throw const LocationSearchException(
        "Couldn't reach the search service. Check your connection and try again.",
      );
    }
  }
}

/// A search that always fails with [message]; used when Supabase isn't set up,
/// so the dialog shows a clear error instead of silently using another source.
class UnavailableLocationSearchService implements LocationSearchService {
  const UnavailableLocationSearchService(this.message);
  final String message;

  @override
  Future<List<PlaceResult>> search(String query) async =>
      throw LocationSearchException(message);
}

/// The app's place search: Google Places via the `places-search` Edge
/// Function, on every platform.
LocationSearchService createDefaultLocationSearch() {
  String? supabaseUrl;
  String? anonKey;
  try {
    supabaseUrl = dotenv.env['SUPABASE_URL'];
    anonKey = dotenv.env['SUPABASE_ANON_KEY'];
  } catch (_) {
    supabaseUrl = null; // dotenv not loaded (tests)
  }
  if (supabaseUrl == null ||
      supabaseUrl.isEmpty ||
      anonKey == null ||
      anonKey.isEmpty) {
    debugPrint(
      'LocationSearch: no SUPABASE_URL set -> place search unavailable',
    );
    return const UnavailableLocationSearchService(
      "Couldn't search for places right now. Please try again.",
    );
  }
  return GooglePlacesLocationSearchService(
    functionUrl: '$supabaseUrl/functions/v1/places-search',
    anonKey: anonKey,
    accessToken: () =>
        Supabase.instance.client.auth.currentSession?.accessToken,
  );
}
