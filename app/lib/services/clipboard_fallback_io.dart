import 'dart:io';

import 'package:butterfly_api/butterfly_api.dart';
import 'package:lw_sysapi/lw_sysapi.dart';
import 'package:path/path.dart' as p;

/// Reads copied files (CF_HDROP) or converts the current clipboard image
/// (CF_BITMAP / CF_DIB / CF_DIBV5) to PNG via Windows Forms as a fallback
/// when lw_sysapi returns null or Flutter fails to decode a clipboard bitmap.
Future<List<NamedClipboardContent>> readWindowsClipboardFallback() async {
  if (!Platform.isWindows) return const [];
  const script = r'''
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
  foreach ($f in [System.Windows.Forms.Clipboard]::GetFileDropList()) {
    Write-Output ("FILE:" + $f)
  }
} else {
  $img = [System.Windows.Forms.Clipboard]::GetImage()
  if ($null -ne $img) {
    $out = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), ("bfly_clip_" + [guid]::NewGuid().ToString("N") + ".png"))
    try {
      $img.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
      Write-Output ("PNG:" + $out)
    } finally {
      $img.Dispose()
    }
  }
}
''';
  try {
    final result = await Process.run(
      'powershell',
      ['-NoProfile', '-NonInteractive', '-STA', '-Command', script],
      runInShell: false,
    );
    if (result.exitCode != 0) return const [];
    final out = (result.stdout as String).trim();
    if (out.isEmpty) return const [];
    final contents = <NamedClipboardContent>[];
    for (final rawLine in out.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.startsWith('PNG:')) {
        final path = line.substring(4);
        final file = File(path);
        if (await file.exists()) {
          try {
            final bytes = await file.readAsBytes();
            if (bytes.isNotEmpty) {
              contents.add((
                name: 'clipboard.png',
                content: (type: ClipboardMimeTypes.png, data: bytes),
              ));
            }
          } finally {
            try {
              await file.delete();
            } catch (_) {}
          }
        }
      } else if (line.startsWith('FILE:')) {
        final path = line.substring(5);
        final file = File(path);
        if (!await file.exists()) continue;
        final ext = p.extension(path);
        final fileType = AssetFileTypeHelper.fromFileExtension(ext);
        if (fileType == null) continue;
        final mimes = fileType.getMimeTypes();
        final mime = mimes.isNotEmpty ? mimes.first : 'application/octet-stream';
        final bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) {
          contents.add((
            name: p.basename(path),
            content: (type: mime, data: bytes),
          ));
        }
      }
    }
    return contents;
  } catch (_) {
    return const [];
  }
}
