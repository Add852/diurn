import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

const _mp4Brands = {
  'isom', 'iso2', 'iso4', 'iso5', 'iso6', 'mp41', 'mp42', 'avc1', 'M4V ',
};

bool _fourCC(Uint8List bytes, int offset, String value) {
  if (offset < 0 || offset + 4 > bytes.length) return false;
  for (var i = 0; i < 4; i++) {
    if (bytes[offset + i] != value.codeUnitAt(i)) return false;
  }
  return true;
}

/// Return the MP4 trailer of a Pixel/Android motion photo without the JPEG.
/// The container is parsed only when the user explicitly requests playback.
Uint8List? extractMotionPhotoVideo(Uint8List bytes) {
  for (var offset = bytes.length - 12; offset >= 0; offset--) {
    if (!_fourCC(bytes, offset + 4, 'ftyp')) continue;
    final boxSize = (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    if (boxSize < 16 || offset + boxSize > bytes.length) continue;
    final brand = String.fromCharCodes(bytes, offset + 8, offset + 12);
    if (!_mp4Brands.contains(brand)) continue;
    var hasMediaData = false;
    for (var i = offset + boxSize; i < bytes.length - 7 && !hasMediaData; i++) {
      hasMediaData = _fourCC(bytes, i, 'mdat') || _fourCC(bytes, i, 'moov');
    }
    if (hasMediaData) return Uint8List.sublistView(bytes, offset);
  }
  return null;
}

class MotionPhotoCache {
  MotionPhotoCache._();
  static final instance = MotionPhotoCache._();

  Future<File> videoFile(String id) async {
    final asset = await AssetEntity.fromId(id);
    if (asset == null) throw StateError('Motion photo no longer exists');
    final modified = asset.modifiedDateTime.millisecondsSinceEpoch;
    final key = sha1.convert(utf8.encode('$id-$modified')).toString();
    final base = await getApplicationCacheDirectory();
    final dir = Directory('${base.path}/media/motion');
    await dir.create(recursive: true);
    final output = File('${dir.path}/$key.mp4');
    if (await output.exists() && await output.length() > 0) return output;

    final original = await asset.originBytes;
    if (original == null) throw StateError('Could not read motion photo');
    final video = extractMotionPhotoVideo(original);
    if (video == null) throw StateError('No embedded MP4 found');
    final temp = File('${output.path}.tmp');
    await temp.writeAsBytes(video);
    await temp.rename(output.path);
    return output;
  }
}
