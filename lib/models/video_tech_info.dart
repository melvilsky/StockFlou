/// Technical parameters of a video file, read from ExifTool `-json -n`.
///
/// [fileSizeBytes] is ExifTool `FileSize` in bytes. Human sizes such as
/// `2.8 kB` are ignored: the reader asks for numeric output.
class VideoTechInfo {
  final int? fileSizeBytes;
  final double? durationSeconds;
  final int? width;
  final int? height;
  final double? fps;
  final String? codec;
  final bool hasAudio;

  const VideoTechInfo({
    required this.fileSizeBytes,
    required this.durationSeconds,
    required this.width,
    required this.height,
    required this.fps,
    required this.codec,
    required this.hasAudio,
  });

  /// Parses one object from an ExifTool `-json` array (no `-G` group prefix).
  factory VideoTechInfo.fromExiftool(Map<String, dynamic> data) {
    return VideoTechInfo(
      fileSizeBytes: _bytes(data['FileSize']),
      durationSeconds:
          _seconds(data['Duration']) ?? _seconds(data['MediaDuration']),
      width:
          _positiveInt(data['ImageWidth']) ??
          _positiveInt(data['SourceImageWidth']),
      height:
          _positiveInt(data['ImageHeight']) ??
          _positiveInt(data['SourceImageHeight']),
      fps: _fps(data['VideoFrameRate']) ?? _fps(data['AvgFrameRate']),
      codec: _codec(data['CompressorName'], data['CompressorID']),
      hasAudio: hasAudioTrack(data),
    );
  }

  /// Same rule as the location reader: a non-zero channel count or sample
  /// rate, or a format other than empty/`none`.
  static bool hasAudioTrack(Map<String, dynamic> data) {
    final channels = data['AudioChannels'];
    final format = data['AudioFormat'];
    final sampleRate = data['AudioSampleRate'];
    return (channels != null && channels.toString() != '0') ||
        (format != null &&
            format.toString().isNotEmpty &&
            format.toString() != 'none') ||
        (sampleRate != null && sampleRate.toString() != '0');
  }
}

int? _bytes(dynamic value) {
  if (value is num) {
    if (value.isNaN || value.isInfinite || value < 0) return null;
    return value.round();
  }
  if (value is String && RegExp(r'^\d+$').hasMatch(value.trim())) {
    return int.parse(value.trim());
  }
  return null;
}

int? _positiveInt(dynamic value) {
  final n = _bytes(value);
  if (n == null || n <= 0) return null;
  return n;
}

double? _seconds(dynamic value) {
  if (value == null) return null;
  if (value is num) {
    if (value.isNaN || value.isInfinite || value < 0) return null;
    return value.toDouble();
  }
  if (value is! String) return null;
  final text = value.trim();
  if (text.isEmpty) return null;

  final clock = RegExp(
    r'^(\d+):(\d{1,2}):(\d{1,2}(?:\.\d+)?)$',
  ).firstMatch(text);
  if (clock != null) {
    final minutes = int.parse(clock.group(2)!);
    final seconds = double.parse(clock.group(3)!);
    if (minutes >= 60 || seconds >= 60) return null;
    return int.parse(clock.group(1)!) * 3600 + minutes * 60 + seconds;
  }

  final minutesSeconds = RegExp(
    r'^(\d+):(\d{1,2}(?:\.\d+)?)$',
  ).firstMatch(text);
  if (minutesSeconds != null) {
    final seconds = double.parse(minutesSeconds.group(2)!);
    if (seconds >= 60) return null;
    return int.parse(minutesSeconds.group(1)!) * 60 + seconds;
  }

  final withUnit = RegExp(
    r'^(\d+(?:\.\d+)?)\s*s$',
    caseSensitive: false,
  ).firstMatch(text);
  if (withUnit != null) return double.parse(withUnit.group(1)!);
  return double.tryParse(text);
}

double? _fps(dynamic value) {
  if (value == null) return null;
  if (value is num) {
    if (value.isNaN || value.isInfinite || value <= 0) return null;
    return value.toDouble();
  }
  if (value is! String) return null;
  final text = value.trim();
  final ratio = RegExp(
    r'^(\d+(?:\.\d+)?)\s*/\s*(\d+(?:\.\d+)?)$',
  ).firstMatch(text);
  if (ratio != null) {
    final denominator = double.parse(ratio.group(2)!);
    if (denominator == 0) return null;
    final fps = double.parse(ratio.group(1)!) / denominator;
    if (fps.isNaN || fps <= 0) return null;
    return fps;
  }
  final plain = double.tryParse(
    text.replaceFirst(RegExp(r'\s*fps$', caseSensitive: false), ''),
  );
  if (plain == null || plain <= 0) return null;
  return plain;
}

String? _codec(dynamic name, dynamic id) {
  final named = _tagText(name);
  if (named != null) {
    final lower = named.toLowerCase();
    if (lower != 'n/a' && lower != 'none') return named;
  }
  return _tagText(id);
}

String? _tagText(dynamic value) {
  if (value == null) return null;
  final text = value.toString().trim();
  if (text.isEmpty) return null;
  return text;
}
