bool isSafeExternalUrl(Uri uri, {Set<String> allowedSchemes = const {'https'}}) {
  return allowedSchemes.contains(uri.scheme) && uri.hasAuthority && uri.host.isNotEmpty;
}

bool isSafeGeoOrHttpsUrl(Uri uri) {
  if (uri.scheme == 'geo') {
    return uri.path.isNotEmpty || uri.host.isNotEmpty;
  }
  return isSafeExternalUrl(uri);
}
