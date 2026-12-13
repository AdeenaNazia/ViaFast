import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Runtime flavor of the app. Selected at build time with
/// `--dart-define=FLAVOR=prod`; defaults to development.
enum Flavor { dev, prod }

/// Central configuration boundary between environments.
///
/// No secrets or credentials live here. [apiBaseUrl] is the single seam the
/// API client reads from, which keeps networking isolated from the UI layer.
/// Override it at build time with `--dart-define=API_BASE_URL=http://host:port`
/// (e.g. `http://10.0.2.2:8080` for the Android emulator).
class EnvConfig {
  const EnvConfig({required this.flavor, required this.name, this.apiBaseUrl});

  final Flavor flavor;
  final String name;
  final String? apiBaseUrl;

  bool get isDev => flavor == Flavor.dev;

  static const dev = EnvConfig(
    flavor: Flavor.dev,
    name: 'Development',
    apiBaseUrl: 'http://localhost:8080',
  );
  static const prod = EnvConfig(flavor: Flavor.prod, name: 'Production');
}

/// Resolves the active environment from compile-time configuration.
EnvConfig resolveEnv() {
  const raw = String.fromEnvironment('FLAVOR', defaultValue: 'dev');
  const apiUrl = String.fromEnvironment('API_BASE_URL');
  final flavor = raw.toLowerCase() == 'prod' ? Flavor.prod : Flavor.dev;
  final base = apiUrl.isEmpty
      ? (flavor == Flavor.dev ? EnvConfig.dev.apiBaseUrl : null)
      : apiUrl;
  return EnvConfig(
    flavor: flavor,
    name: flavor == Flavor.prod ? 'Production' : 'Development',
    apiBaseUrl: base,
  );
}

final envConfigProvider = Provider<EnvConfig>((ref) => resolveEnv());