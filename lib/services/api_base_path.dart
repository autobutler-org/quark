/// The path every Quark API endpoint is under. Nothing else in the app names
/// the API's version: a request builds its path from this one.
const String apiBasePath = '/api/v1';

/// Where the API was before v0.75.0 (#1355). Only [AuthService.isTooOld] asks
/// there, to tell a Quark that needs an update from one that is out of reach.
const String oldApiBasePath = '/api/v0';

/// [apiBasePath] split for a [Uri.pathSegments] list.
final List<String> apiBasePathSegments = Uri(path: apiBasePath).pathSegments;
