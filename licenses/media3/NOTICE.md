# Local HLS remuxing dependencies

Kazumi uses AndroidX Media3 1.11.1 `media3-extractor` and `media3-muxer` to copy compressed H.264/H.265 and AAC samples into MP4 without re-encoding. Required transitive modules include common, container, decoder, AndroidX annotations and Guava. No FFmpegKit or FFmpeg library is added by this feature.

AndroidX Media3: https://github.com/androidx/media/tree/1.11.1 (Apache-2.0).
Guava and failureaccess: https://github.com/google/guava (Apache-2.0).
AndroidX annotation libraries: https://android.googlesource.com/platform/frameworks/support/ (Apache-2.0).

The accompanying Apache license is copied from the pinned Media3 source. Kotlin and other existing application dependencies retain their own license notices.

This implementation streams local MPEG-TS segments, supports local AES-128 keys and explicit/sequence IVs, and splits timestamp-discontinuity groups. It does not transcode or discard damaged video frames. Unsupported containers/encryption or inconsistent stream parameters cause conversion to fail while the Dart transaction retains the source download and its danmaku cache.
