// 文件名：tag_header.dart。功能：读写MP3与FLAC的文本标签。用途：只替换选中字段，保留其他标签、内嵌图片和音频流。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const tagLabels = {
  'title': '歌名',
  'artist': '歌手',
  'album': '专辑',
  'albumArtist': '专辑歌手',
  'lyricist': '作词',
  'composer': '作曲',
  'year': '年份',
  'genre': '流派',
  'track': '音轨',
  'disc': '碟片',
};
const _id3 = {
  'title': 'TIT2',
  'artist': 'TPE1',
  'album': 'TALB',
  'albumArtist': 'TPE2',
  'lyricist': 'TEXT',
  'composer': 'TCOM',
  'year': 'TYER',
  'genre': 'TCON',
  'track': 'TRCK',
  'disc': 'TPOS',
};
const _vorbis = {
  'title': 'TITLE',
  'artist': 'ARTIST',
  'album': 'ALBUM',
  'albumArtist': 'ALBUMARTIST',
  'lyricist': 'LYRICIST',
  'composer': 'COMPOSER',
  'year': 'DATE',
  'genre': 'GENRE',
  'track': 'TRACKNUMBER',
  'disc': 'DISCNUMBER',
};

// 批量编辑只校验勾选字段，拒绝控制字符、无效年份和序号。
void validateTags(Map<String, String> patch) {
  for (final e in patch.entries) {
    final name = tagLabels[e.key], v = e.value;
    if (name == null || v.contains(RegExp(r'[\x00\r\n]')) || v.length > 4096)
      throw const FormatException('标签内容无效');
    if (e.key == 'title' && v.trim().isEmpty)
      throw const FormatException('歌名不能为空');
    if (v.isEmpty) continue;
    if (e.key == 'year' && !RegExp(r'^\d{4}$').hasMatch(v))
      throw const FormatException('请输入四位年份');
    if (['track', 'disc'].contains(e.key) &&
        !RegExp(r'^\d{1,4}(/\d{1,4})?$').hasMatch(v))
      throw FormatException('$name请填写数字或序号/总数');
  }
}

// ID3v2.4帧长及ID3总长仅使用低七位，v2.3帧长使用大端整数。
int _size(List<int> bytes, {bool safe = false}) {
  int result = 0;
  for (final b in bytes) {
    if (safe && b >= 128) throw const FormatException('ID3长度标记无效');
    result = (result << (safe ? 7 : 8)) | b;
  }
  return result;
}

// 长度超出容器容量时拒绝截断。
List<int> _encode(int value, {bool safe = false, int count = 4}) {
  final bits = safe ? 7 : 8;
  if (value >= 1 << (bits * count)) throw const FormatException('标签过大');
  return [
    for (int i = count - 1; i >= 0; i--)
      (value >> (bits * i)) & ((1 << bits) - 1),
  ];
}

// 依据ID3编码标识解析文本，保留多值之间的分隔。
String _decode(Uint8List payload) {
  if (payload.isEmpty) return '';
  final bytes = Uint8List.sublistView(payload, 1);
  String result;
  if (payload.first == 0) {
    result = latin1.decode(bytes);
  } else if (payload.first == 3) {
    result = utf8.decode(bytes, allowMalformed: true);
  } else {
    final view = ByteData.sublistView(bytes);
    final endian = bytes.length >= 2 && bytes.first == 255 && bytes[1] == 254
        ? Endian.little
        : Endian.big;
    result = String.fromCharCodes([
      for (int i = 0; i + 1 < bytes.length; i += 2) view.getUint16(i, endian),
    ]);
  }
  return result
      .replaceFirst('\ufeff', '')
      .replaceAll(RegExp(r'\x00+$'), '')
      .replaceAll('\x00', '、')
      .trim();
}

class TagHeader {
  final values = <String, String>{};
  final blocks = <Uint8List>[], entries = <Uint8List>[];
  Uint8List? vendor;
  int version = 0, audioStart = 0, bits = 0;
  bool embedded = false;

  // 解析音频帧之前的标签并记录边界，后续校验不依赖标签区大小。
  TagHeader(File file, String format) {
    final input = file.openSync();
    try {
      if (format == '.flac') {
        _flac(input);
      } else if (format == '.mp3') {
        _mp3(input);
      } else {
        throw const FormatException('仅支持MP3和FLAC写回');
      }
      audioStart = input.positionSync();
      final marker = _read(input, 2);
      if (marker.first != 255 || (marker.last & 0xe0) != 0xe0)
        throw const FormatException('未找到合法音频帧');
    } finally {
      input.closeSync();
    }
  }

  // 限制元数据总长并验证实际读取长度，损坏文件只允许项目内编辑。
  Uint8List _read(RandomAccessFile input, int count) {
    if (input.positionSync() + count > 64 * 1024 * 1024)
      throw const FormatException('标签过大');
    final bytes = input.readSync(count);
    if (bytes.length != count) throw const FormatException('文件不完整');
    return bytes;
  }

  // 同时支持不同容器的字段别名，保留未知字段的原始字节。
  String? _key(Uint8List entry) {
    final end = version == 0 ? entry.indexOf(61) : 4;
    if (end <= 0) return null;
    final name = latin1
        .decode(entry.sublist(0, end))
        .toUpperCase()
        .replaceAll(RegExp('[ _]'), '');
    if (name == 'TDRC' || name == 'YEAR') return 'year';
    final names = version == 0 ? _vorbis : _id3;
    return names.keys.where((key) => names[key] == name).firstOrNull;
  }

  // 对扩展头、受保护的文本帧和非常规填充保守拒写，避免破坏未知结构。
  void _mp3(RandomAccessFile input) {
    final header = _read(input, 10);
    version = 3;
    if (latin1.decode(header.sublist(0, 3)) != 'ID3') {
      input.setPositionSync(0);
      return;
    }
    version = header[3];
    if (![3, 4].contains(version) || header[5] != 0)
      throw const FormatException('不支持此ID3版本或扩展头');
    final body = _read(input, _size(header.sublist(6), safe: true));
    int pos = 0;
    while (pos < body.length && body[pos] != 0) {
      if (pos + 10 > body.length || entries.length >= 100000)
        throw const FormatException('ID3帧头异常');
      final name = ascii.decode(body.sublist(pos, pos + 4));
      if (!RegExp(r'^[A-Z0-9]{4}$').hasMatch(name))
        throw const FormatException('ID3帧名无效');
      final end =
          pos + 10 + _size(body.sublist(pos + 4, pos + 8), safe: version == 4);
      if (end > body.length) throw const FormatException('ID3帧越界');
      final entry = Uint8List.sublistView(body, pos, end), key = _key(entry);
      if (key != null) {
        if (entry[8] != 0 || entry[9] != 0)
          throw const FormatException('受保护的文本帧');
        values[key] = _decode(Uint8List.sublistView(entry, 10));
      }
      if (name == 'APIC') embedded = true;
      entries.add(entry);
      pos = end;
    }
    if (body.skip(pos).any((b) => b != 0))
      throw const FormatException('未知ID3填充区');
  }

  // 保留定位表和内嵌图片等非注释块，直接从STREAMINFO提取位深。
  void _flac(RandomAccessFile input) {
    if (ascii.decode(_read(input, 4)) != 'fLaC')
      throw const FormatException('无效FLAC');
    while (true) {
      final header = _read(input, 4), kind = header[0] & 127;
      final body = _read(input, _size(header.sublist(1)));
      if (blocks.length >= 4096) throw const FormatException('FLAC块过多');
      if (blocks.isEmpty) {
        if (kind != 0 || body.length != 34)
          throw const FormatException('缺少流信息');
        bits = (((body[12] & 1) << 4) | (body[13] >> 4)) + 1;
      }
      if (kind == 6) embedded = true;
      if (kind == 4) _comments(body);
      blocks.add(
        (BytesBuilder(copy: false)
              ..add(header)
              ..add(body))
            .takeBytes(),
      );
      if (header[0] >= 128) break;
    }
  }

  // Vorbis长度采用小端，中文值按UTF-8读取，未更改的多值字段保持独立。
  void _comments(Uint8List body) {
    if (vendor != null) throw const FormatException('存在多个注释块');
    int pos = 0;
    // 每次推进游标前检查块边界。
    int length() {
      if (pos + 4 > body.length) throw const FormatException('注释长度无效');
      final size = ByteData.sublistView(body).getUint32(pos, Endian.little);
      pos += 4;
      return size;
    }

    // 将等号之后的完整内容作为字段值。
    Uint8List field() {
      final n = length();
      if (pos + n > body.length) throw const FormatException('注释字段越界');
      pos += n;
      return Uint8List.sublistView(body, pos - n, pos);
    }

    vendor = field();
    final count = length();
    if (count > 100000) throw const FormatException('注释数量异常');
    for (int i = 0; i < count; i++) {
      final entry = field(), key = _key(entry);
      entries.add(entry);
      if (key == null) continue;
      final value = utf8
          .decode(entry.sublist(entry.indexOf(61) + 1), allowMalformed: true)
          .trim();
      values.update(key, (old) => '$old、$value', ifAbsent: () => value);
    }
    if (pos != body.length) throw const FormatException('注释块尾部存在未知内容');
  }

  // 仅重建目标文本帧，使用v2.3的UTF-16或v2.4的UTF-8编码以正确写入中文。
  Uint8List rewrite(Map<String, String> patch) {
    validateTags(patch);
    final kept = entries
        .where((entry) => !patch.containsKey(_key(entry)))
        .toList();
    if (version != 0) {
      for (final item in patch.entries) {
        if (item.value.isEmpty) continue;
        final name = version == 4 && item.key == 'year'
            ? 'TDRC'
            : _id3[item.key]!;
        final payload = version == 4
            ? [3, ...utf8.encode(item.value)]
            : [
                1,
                255,
                254,
                for (final unit in item.value.codeUnits) ...[
                  unit & 255,
                  unit >> 8,
                ],
              ];
        kept.add(
          Uint8List.fromList([
            ...ascii.encode(name),
            ..._encode(payload.length, safe: version == 4),
            0,
            0,
            ...payload,
          ]),
        );
      }
      final body = BytesBuilder(copy: false);
      for (final frame in kept) {
        body.add(frame);
      }
      return (BytesBuilder(copy: false)
            ..add([
              73,
              68,
              51,
              version,
              0,
              0,
              ..._encode(body.length, safe: true),
            ])
            ..add(body.takeBytes()))
          .takeBytes();
    }
    for (final e in patch.entries) {
      if (e.value.isNotEmpty)
        kept.add(utf8.encode(_vorbis[e.key]! + '=' + e.value));
    }
    final encoder = vendor ?? utf8.encode('DIYListen');
    final block = BytesBuilder(copy: false)
      ..add(_encode(encoder.length).reversed.toList())
      ..add(encoder)
      ..add(_encode(kept.length).reversed.toList());
    for (final field in kept) {
      block
        ..add(_encode(field.length).reversed.toList())
        ..add(field);
    }
    final comment =
        (BytesBuilder(copy: false)
              ..add([4, ..._encode(block.length, count: 3)])
              ..add(block.takeBytes()))
            .takeBytes();
    final result = BytesBuilder(copy: false)..add(ascii.encode('fLaC'));
    for (final original in blocks) {
      final last = original[0] & 128;
      if ((original[0] & 127) == 4) {
        comment[0] |= last;
        result.add(comment);
      } else if (last != 0 && vendor == null) {
        result
          ..addByte(original[0] & 127)
          ..add(Uint8List.sublistView(original, 1));
        comment[0] |= 128;
        result.add(comment);
      } else {
        result.add(original);
      }
    }
    return result.takeBytes();
  }
}
