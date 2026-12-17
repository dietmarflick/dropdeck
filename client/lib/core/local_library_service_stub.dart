import 'local_library_service.dart';
import 'models.dart';

List<String> defaultMusicDirectoriesImpl() => const [];

String defaultDownloadDirectorySyncImpl(String cached) => '';

Future<String> resolveDefaultDownloadDirectoryImpl(String cached) async => '';

Future<bool> ensureAudioPermissionImpl() async => true;

Future<bool> ensureLegacyWritePermissionImpl() async => true;

Future<LocalLibraryScanResult> scanLocalLibraryImpl({
  required List<String> defaultDirs,
  List<String> customFolders = const [],
  bool includeDefaults = true,
  bool requestPermissions = true,
}) async {
  return const LocalLibraryScanResult();
}

Future<Map<String, CachedFileHash>> computeMissingSha256sImpl(
  List<LocalTrack> tracks,
  Map<String, CachedFileHash> existingCache,
) async {
  return const {};
}
