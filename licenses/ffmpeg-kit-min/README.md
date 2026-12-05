# FFmpegKit minimal Android dependency

Kazumi uses Maven `com.antonkarpenko:ffmpeg-kit-min:2.3.0` only for local, stream-copy HLS-to-MP4 remuxing. It is not used for transcoding or network downloads. The Flutter package is not a dependency, so the Dart SDK lower bound is unchanged.

The accompanying files are copied verbatim from that Android AAR's `LICENSES/` directory. Its `NOTICE.txt` identifies FFmpeg n8.1.3 and the FFmpegKit build source at https://github.com/sk3llo/ffmpeg-kit/tree/android-apple-8.1.3 (commit `54e7d5839259`), plus the upstream FFmpeg and cpu_features source references. The minimal build is described as LGPL-3.0-or-later; cpu_features is Apache-2.0. The GPL text is upstream FFmpeg's license reference, not a claim that GPL codecs are enabled in this minimal build.

Keep these license texts and source/build references with distributed application assets. Distributors must also satisfy the applicable LGPL requirements (including corresponding source and installation/relinking obligations where applicable); bundling this notice alone is not a complete compliance review. No FFmpegKit or FFmpeg source code is modified by this integration.
