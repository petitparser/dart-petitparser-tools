import 'dart:convert';
import 'dart:io';

import 'constants.dart';
import 'doctor.dart';

/// Metadata describing a release discovered on `pub.dev`.
final class PubPackageRelease {
  const PubPackageRelease({
    required this.packageName,
    required this.version,
    this.sdkConstraint,
    this.retracted = false,
  });

  final String packageName;
  final String version;
  final String? sdkConstraint;
  final bool retracted;

  /// Caret version constraint for this release (e.g. `^0.2.0`).
  String get caretConstraint => '^$version';
}

/// Exception thrown when querying `pub.dev` fails.
final class PubDevLookupException implements Exception {
  const PubDevLookupException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Zero-external-dependency `pub.dev` release client for `petitparser_tools upgrade`.
abstract final class PubDevClient {
  /// Fetches the latest non-retracted stable release of [packageName] from
  /// `pub.dev` (or a custom [apiBaseUri] for testing / corporate pub mirrors).
  static Future<PubPackageRelease> fetchLatestRelease(
    String packageName, {
    Uri? apiBaseUri,
    Duration timeout = const Duration(seconds: 15),
    bool includePrerelease = false,
  }) async {
    final base = apiBaseUri ?? ToolConstants.pubDevApiBaseUri;
    final normalizedPath = base.path.endsWith('/')
        ? '${base.path}$packageName'
        : '${base.path}/$packageName';
    final uri = base.replace(path: normalizedPath);

    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.pub.v2+json, application/json',
      );
      request.headers.set(HttpHeaders.userAgentHeader, 'petitparser_tools');

      final response = await request.close().timeout(timeout);
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);

      if (response.statusCode == HttpStatus.notFound) {
        throw PubDevLookupException(
          "Package '$packageName' was not found on ${uri.host} (HTTP 404). "
          'If the package has not been published yet, pass --to <version> to '
          'update the constraint manually.',
          statusCode: response.statusCode,
        );
      }
      if (response.statusCode != HttpStatus.ok) {
        throw PubDevLookupException(
          "Failed to query '$packageName' from $uri "
          '(HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }

      return parsePackageResponse(
        packageName,
        body,
        includePrerelease: includePrerelease,
      );
    } on PubDevLookupException {
      rethrow;
    } on Object catch (e) {
      throw PubDevLookupException(
        "Could not reach ${uri.host} to check '$packageName' releases: $e",
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Parses a `pub.dev` `/api/packages/<name>` JSON payload into the latest
  /// matching [PubPackageRelease].
  static PubPackageRelease parsePackageResponse(
    String packageName,
    String jsonBody, {
    bool includePrerelease = false,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonBody);
    } on FormatException catch (e) {
      throw PubDevLookupException(
        'Invalid JSON returned by pub.dev for $packageName: ${e.message}',
      );
    }
    if (decoded is! Map<String, Object?>) {
      throw PubDevLookupException(
        'Unexpected pub.dev response shape for $packageName.',
      );
    }

    final versionsRaw = decoded['versions'];
    if (versionsRaw is List<Object?> && versionsRaw.isNotEmpty) {
      PubPackageRelease? best;
      _ParsedSemVer? bestParsed;
      var sawNonRetractedPrerelease = false;
      for (final item in versionsRaw) {
        if (item is! Map<String, Object?>) continue;
        final retracted = item['retracted'] == true;
        if (retracted) continue;
        final version = item['version'];
        if (version is! String || version.isEmpty) continue;
        final parsed = _parseFullSemVer(version);
        if (parsed == null) continue;
        if (parsed.isPrerelease && !includePrerelease) {
          sawNonRetractedPrerelease = true;
          continue;
        }

        if (bestParsed == null ||
            _compareParsedSemVer(parsed, bestParsed) > 0) {
          bestParsed = parsed;
          best = PubPackageRelease(
            packageName: packageName,
            version: version,
            sdkConstraint: _extractSdkConstraint(item),
            retracted: retracted,
          );
        }
      }
      if (best != null) return best;
      if (sawNonRetractedPrerelease && !includePrerelease) {
        throw PubDevLookupException(
          "Only prerelease versions are published for '$packageName'. "
          'Pass --prerelease to opt in.',
        );
      }
      throw PubDevLookupException(
        "No non-retracted versions found for '$packageName'.",
      );
    }

    final latest = decoded['latest'];
    if (latest is Map<String, Object?>) {
      final retracted = latest['retracted'] == true;
      final version = latest['version'];
      if (!retracted && version is String && version.isNotEmpty) {
        final parsed = _parseFullSemVer(version);
        if (parsed != null && (!parsed.isPrerelease || includePrerelease)) {
          return PubPackageRelease(
            packageName: packageName,
            version: version,
            sdkConstraint: _extractSdkConstraint(latest),
            retracted: false,
          );
        }
        if (parsed != null && parsed.isPrerelease && !includePrerelease) {
          throw PubDevLookupException(
            "Only prerelease versions are published for '$packageName'. "
            'Pass --prerelease to opt in.',
          );
        }
      }
    }

    throw PubDevLookupException(
      "No published versions found for '$packageName'.",
    );
  }

  /// Compares two semantic version triples (`< 0`, `0`, `> 0`).
  static int compareSemVer(SemVer a, SemVer b) {
    if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
    if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
    return a.$3.compareTo(b.$3);
  }

  /// Compares two full SemVer 2.0.0 version strings (including pre-release
  /// precedence while ignoring `+build` metadata).
  static int compareVersionStrings(String a, String b) {
    final pa = _parseFullSemVer(a);
    final pb = _parseFullSemVer(b);
    if (pa == null || pb == null) return a.compareTo(b);
    return _compareParsedSemVer(pa, pb);
  }

  static _ParsedSemVer? _parseFullSemVer(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    // Strip +build metadata first per SemVer 2.0.0 §10.
    final plusIdx = trimmed.indexOf('+');
    final withoutBuild = plusIdx == -1
        ? trimmed
        : trimmed.substring(0, plusIdx);
    final dashIdx = withoutBuild.indexOf('-');
    final corePart = dashIdx == -1
        ? withoutBuild
        : withoutBuild.substring(0, dashIdx);
    final prePart = dashIdx == -1 ? null : withoutBuild.substring(dashIdx + 1);
    final coreMatch = RegExp(r'^(\d+)\.(\d+)\.(\d+)$').firstMatch(corePart);
    if (coreMatch == null) return null;
    final core = (
      int.parse(coreMatch.group(1)!),
      int.parse(coreMatch.group(2)!),
      int.parse(coreMatch.group(3)!),
    );
    final preIdentifiers = (prePart == null || prePart.isEmpty)
        ? const <String>[]
        : prePart.split('.');
    return _ParsedSemVer(core, preIdentifiers);
  }

  static int _compareParsedSemVer(_ParsedSemVer a, _ParsedSemVer b) {
    final coreCmp = compareSemVer(a.core, b.core);
    if (coreCmp != 0) return coreCmp;
    // Stable release has higher precedence than any pre-release.
    if (!a.isPrerelease && !b.isPrerelease) return 0;
    if (!a.isPrerelease) return 1;
    if (!b.isPrerelease) return -1;

    final minLen = a.prerelease.length < b.prerelease.length
        ? a.prerelease.length
        : b.prerelease.length;
    for (var i = 0; i < minLen; i++) {
      final ai = a.prerelease[i];
      final bi = b.prerelease[i];
      if (ai == bi) continue;
      final aNum = _parseAsciiUint(ai);
      final bNum = _parseAsciiUint(bi);
      if (aNum != null && bNum != null) {
        final cmp = aNum.compareTo(bNum);
        if (cmp != 0) return cmp;
      } else if (aNum != null) {
        // Numeric identifiers always have lower precedence than non-numeric.
        return -1;
      } else if (bNum != null) {
        return 1;
      } else {
        final cmp = ai.compareTo(bi);
        if (cmp != 0) return cmp;
      }
    }
    return a.prerelease.length.compareTo(b.prerelease.length);
  }

  static int? _parseAsciiUint(String s) {
    if (s.isEmpty) return null;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) return null;
    }
    return int.tryParse(s);
  }

  /// Normalizes a user-provided `--to` value into a pub version constraint.
  ///
  /// Plain semantic versions like `0.2.0` become `^0.2.0`, while explicit
  /// constraints like `^0.2.0`, `>=0.2.0 <1.0.0`, or `any` are kept verbatim.
  static String normalizeTargetConstraint(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Target version constraint cannot be empty.');
    }
    if (RegExp(r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$')
        .hasMatch(trimmed)) {
      return '^$trimmed';
    }
    return trimmed;
  }

  static String? _extractSdkConstraint(Map<String, Object?> versionObj) {
    final pubspec = versionObj['pubspec'];
    if (pubspec is! Map<String, Object?>) return null;
    final env = pubspec['environment'];
    if (env is! Map<String, Object?>) return null;
    final sdk = env['sdk'];
    return sdk is String ? sdk : null;
  }
}

final class _ParsedSemVer {
  const _ParsedSemVer(this.core, this.prerelease);

  final SemVer core;
  final List<String> prerelease;

  bool get isPrerelease => prerelease.isNotEmpty;
}
