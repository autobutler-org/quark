/// The path every Quark API endpoint is under. Nothing else in the app names
/// the API's version: a request builds its path from this one.
const String apiBasePath = '/api/v1';

/// [apiBasePath] split for a [Uri.pathSegments] list.
final List<String> apiBasePathSegments = Uri(path: apiBasePath).pathSegments;
