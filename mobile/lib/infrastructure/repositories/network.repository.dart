import 'dart:ffi';
import 'dart:io';

import 'package:cupertino_http/cupertino_http.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:ok_http/ok_http.dart';
import 'package:web_socket/web_socket.dart';

typedef _UploadSessionPointerNative = Int64 Function();
typedef _UploadSessionPointerDart = int Function();

int _iosUploadSessionPointer() {
  final lookup = DynamicLibrary.process().lookupFunction<_UploadSessionPointerNative, _UploadSessionPointerDart>(
    'immich_upload_session_pointer',
  );
  return lookup();
}

class NetworkRepository {
  static http.Client? _client;
  static http.Client? _uploadClient;
  static Pointer<Void>? _clientPointer;
  static Pointer<Void>? _uploadClientPointer;

  static Future<void> init() async {
    final clientPointer = Pointer<Void>.fromAddress(await networkApi.getClientPointer());
    final uploadPointer = Platform.isIOS ? Pointer<Void>.fromAddress(_iosUploadSessionPointer()) : clientPointer;
    if (clientPointer == _clientPointer && uploadPointer == _uploadClientPointer) {
      return;
    }
    _clientPointer = clientPointer;
    _uploadClientPointer = uploadPointer;
    final previousClient = _client;
    final previousUploadClient = _uploadClient;
    previousClient?.close();
    if (!identical(previousUploadClient, previousClient)) {
      previousUploadClient?.close();
    }
    if (Platform.isIOS) {
      final session = URLSession.fromRawPointer(clientPointer.cast());
      _client = CupertinoClient.fromSharedSession(session);
      // Uploads use a dedicated native session with a 600 s timeout, shared auth headers/cookies
      // and mTLS delegate, without swizzling URLSession globally.
      final uploadSession = URLSession.fromRawPointer(uploadPointer.cast());
      _uploadClient = CupertinoClient.fromSharedSession(uploadSession);
    } else {
      _client = OkHttpClient.fromJniGlobalRef(
        clientPointer,
        configuration: const OkHttpClientConfiguration(
          connectTimeout: Duration(seconds: 30),
          readTimeout: Duration(seconds: 60),
          writeTimeout: Duration(seconds: 60),
        ),
      );
      _uploadClient = OkHttpClient.fromJniGlobalRef(
        clientPointer,
        configuration: const OkHttpClientConfiguration(
          connectTimeout: Duration(seconds: 30),
          readTimeout: Duration(minutes: 10),
          writeTimeout: Duration(minutes: 10),
        ),
      );
    }
  }

  static Future<void> setHeaders(Map<String, String> headers, List<String> serverUrls, {String? token}) async {
    await networkApi.setRequestHeaders(headers, serverUrls, token);
    if (Platform.isIOS) {
      await init();
    }
  }

  // ignore: avoid-unused-parameters
  static Future<WebSocket> createWebSocket(Uri uri, {Map<String, String>? headers, Iterable<String>? protocols}) {
    if (Platform.isIOS) {
      final session = URLSession.fromRawPointer(_clientPointer!.cast());
      return CupertinoWebSocket.connectWithSession(session, uri, protocols: protocols);
    } else {
      return OkHttpWebSocket.connectFromJniGlobalRef(_clientPointer!, uri, protocols: protocols);
    }
  }

  /// Returns a shared HTTP client that uses native SSL configuration.
  ///
  /// On iOS: Uses SharedURLSessionManager's URLSession.
  /// On Android: Uses SharedHttpClientManager's OkHttpClient.
  ///
  /// Must call [init] before using this method.
  static http.Client get client => _client!;

  static http.Client get uploadClient => _uploadClient ?? client;

  @visibleForTesting
  static set client(http.Client client) => _client = client;
}
