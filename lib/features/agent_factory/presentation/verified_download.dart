import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import '../../../core/storage/phone_profile.dart';
import '../../../core/runtime/session_transport.dart';

Future<String> verifiedDownload(
    Json r, Future<Json> Function(Json) read, bool Function() active,
    {PhoneProfile owner = PhoneProfile.one}) async {
  Directory? tmp;
  try {
    final dir = await owner.documents();
    tmp = await dir.createTemp('verified-');
    final file = File('${tmp.path}/download.part');
    int offset = 0;
    int? size;
    String? hash;
    do {
      final chunk = await read({'request': r['request'], 'offset': offset});
      size ??= chunk['size'] as int;
      hash ??= chunk['sha256'] as String;
      final bytes = base64Decode(chunk['bytes']);
      if (chunk['request'] != r['request'] ||
          chunk['sha'] != r['sha'] ||
          chunk['offset'] != offset ||
          hash != chunk['sha256'] ||
          size != chunk['size'] ||
          size > 96 * 1024 * 1024 ||
          bytes.isEmpty ||
          offset + bytes.length > size) throw const FormatException();
      await file.writeAsBytes(bytes, mode: FileMode.append);
      offset += bytes.length;
    } while (offset < size);
    if ((await sha256.bind(file.openRead()).first).toString() != hash ||
        !active()) throw const FormatException();
    final name = 'ColabSuper-${r["request"]}.ipa';
    await file.rename('${dir.path}/$name');
    return 'تم التحقق والحفظ في مستندات التطبيق\n$name\nSHA256 $hash\nغير موقّع ولم يُثبّت.';
  } catch (_) {
    return 'تعذر التحقق من الملف أو حفظه.';
  } finally {
    try {
      await tmp?.delete(recursive: true);
    } on FileSystemException {
      throw const FileSystemException();
    }
  }
}
