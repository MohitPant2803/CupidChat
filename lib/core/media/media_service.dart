import 'dart:io';
import 'dart:typed_data';

import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/cupid_api_client.dart';
import '../crypto/message_cipher.dart';
import '../models/chat_message.dart';

class UploadedMediaResult {
  const UploadedMediaResult({
    required this.mediaId,
    required this.storagePath,
    required this.fileSize,
    required this.mediaKey,
    this.expiresAt,
  });

  final String mediaId;
  final String storagePath;
  final int fileSize;
  final EncryptedMediaKey mediaKey;
  final DateTime? expiresAt;
}

/// Handles end-to-end encrypted media upload, short-lived signed-URL download,
/// SHA-256 verification, app-private caching, and explicit Save to Gallery.
///
/// Distinction enforced by design:
///   - In-app viewing writes ONLY to app-private cache (`cupid_media_cache/`).
///   - Saving to the phone gallery happens ONLY when the user explicitly taps
///     "Save to gallery".
class MediaService {
  MediaService({
    CupidApiClient? apiClient,
    MessageCipher? cipher,
    http.Client? httpClient,
  })  : _api = apiClient ?? CupidApiClient(),
        _cipher = cipher ?? MessageCipher(),
        _http = httpClient ?? http.Client();

  static const int maxUploadBytes = 50 * 1024 * 1024; // 50 MiB

  final CupidApiClient _api;
  final MessageCipher _cipher;
  final http.Client _http;

  Future<Directory> _cacheDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'cupid_media_cache'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Encrypts raw bytes on-device and uploads to the private Storage bucket.
  Future<UploadedMediaResult> encryptAndUpload({
    required String bearerToken,
    required String messageId,
    required MessageType fileType,
    required Uint8List plainBytes,
  }) async {
    if (plainBytes.isEmpty || plainBytes.length > maxUploadBytes) {
      throw const CupidApiException(
        code: 'INVALID_FILE_SIZE',
        message: 'Media file must be between 1 byte and 50 MB.',
        statusCode: 0,
      );
    }

    final encrypted = await _cipher.encryptMediaBytes(plainBytes);
    final cipherBytes = encrypted.ciphertext;

    // 1. Obtain short-lived signed upload URL scoped to this space.
    final uploadMeta = await _api.post(
      'media-upload-url',
      {
        'fileType': fileType.wireValue,
        'fileSize': cipherBytes.length,
      },
      bearerToken: bearerToken,
    );
    final signedUrl = uploadMeta['signedUrl'] as String;
    final storagePath = uploadMeta['storagePath'] as String;

    // 2. PUT opaque ciphertext directly to Supabase private Storage.
    final putRes = await _http
        .put(
          Uri.parse(signedUrl),
          headers: {'Content-Type': 'application/octet-stream'},
          body: cipherBytes,
        )
        .timeout(const Duration(seconds: 90));

    if (putRes.statusCode < 200 || putRes.statusCode >= 300) {
      throw CupidApiException(
        code: 'UPLOAD_FAILED',
        message: putRes.statusCode == 413
            ? 'Storage limit reached or file too large.'
            : 'Encrypted media upload failed (${putRes.statusCode}).',
        statusCode: putRes.statusCode,
      );
    }

    // 3. Confirm upload so backend records trusted UTC uploaded_at & retention policy.
    final confirmed = await _api.post(
      'media-confirm',
      {
        'messageId': messageId,
        'storagePath': storagePath,
        'fileType': fileType.wireValue,
        'fileSize': cipherBytes.length,
      },
      bearerToken: bearerToken,
    );

    final expiresRaw = confirmed['expiresAt'] as String?;
    return UploadedMediaResult(
      mediaId: confirmed['mediaId'] as String,
      storagePath: storagePath,
      fileSize: cipherBytes.length,
      mediaKey: encrypted.key,
      expiresAt: expiresRaw != null ? DateTime.parse(expiresRaw).toUtc() : null,
    );
  }

  /// Returns a decrypted local cache file (downloading via short-lived signed URL if needed).
  Future<File> getDecryptedCachedFile({
    required String bearerToken,
    required String mediaId,
    required EncryptedMediaKey mediaKey,
    required String extension,
  }) async {
    final safeExt = extension.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final dir = await _cacheDir();
    final target = File(p.join(dir.path, '$mediaId.${safeExt.isEmpty ? 'bin' : safeExt}'));
    if (await target.exists()) {
      return target;
    }

    final urlRes = await _api.post(
      'media-download-url',
      {'mediaId': mediaId},
      bearerToken: bearerToken,
    );
    final signedUrl = urlRes['signedUrl'] as String;

    final getRes = await _http
        .get(Uri.parse(signedUrl))
        .timeout(const Duration(seconds: 90));
    if (getRes.statusCode < 200 || getRes.statusCode >= 300) {
      throw CupidApiException(
        code: 'DOWNLOAD_FAILED',
        message: 'Could not download media (${getRes.statusCode}).',
        statusCode: getRes.statusCode,
      );
    }

    final plain = await _cipher.decryptMediaBytes(
      ciphertext: Uint8List.fromList(getRes.bodyBytes),
      key: mediaKey,
    );
    await target.writeAsBytes(plain, flush: true);
    return target;
  }

  /// Explicitly saves a decrypted media file to the user's phone gallery.
  Future<void> saveToGallery({
    required File file,
    required bool isVideo,
  }) async {
    final hasAccess = await Gal.hasAccess(toAlbum: true);
    if (!hasAccess) {
      final granted = await Gal.requestAccess(toAlbum: true);
      if (!granted) {
        throw const CupidApiException(
          code: 'GALLERY_PERMISSION_DENIED',
          message: 'Gallery permission was denied.',
          statusCode: 0,
        );
      }
    }
    if (isVideo) {
      await Gal.putVideo(file.path, album: 'CupidChat');
    } else {
      await Gal.putImage(file.path, album: 'CupidChat');
    }
  }

  Future<void> clearMediaCache() async {
    final dir = await _cacheDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
