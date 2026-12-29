package com.example.kazumi;

import androidx.media3.common.C;
import androidx.media3.common.DataReader;
import androidx.media3.common.Format;
import androidx.media3.common.util.ParsableByteArray;
import androidx.media3.common.util.TimestampAdjuster;
import androidx.media3.extractor.DefaultExtractorInput;
import androidx.media3.extractor.DiscardingTrackOutput;
import androidx.media3.extractor.Extractor;
import androidx.media3.extractor.ExtractorOutput;
import androidx.media3.extractor.PositionHolder;
import androidx.media3.extractor.SeekMap;
import androidx.media3.extractor.TrackOutput;
import androidx.media3.extractor.ts.*;
import androidx.media3.muxer.BufferInfo;
import androidx.media3.muxer.Mp4Muxer;
import java.io.*;
import java.math.BigInteger;
import java.net.URI;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.function.BooleanSupplier;
import java.util.function.DoubleConsumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.crypto.Cipher;
import javax.crypto.CipherInputStream;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** Stream-copy remuxing of completed, local MPEG-TS HLS downloads. */
public final class LocalHlsRemuxer {
    private static final int MAX_BUFFER = 16 * 1024 * 1024;
    private static final Pattern ATTRIBUTE = Pattern.compile("([A-Z0-9-]+)=(\"[^\"]*\"|[^,]*)(?:,|$)");
    private LocalHlsRemuxer() {}

    /** Reports remuxed segments as (done, total); named so the order cannot slip. */
    public interface SegmentProgress {
        void accept(int done, int total);
    }

    public static final class Result {
        public final long durationMs, videoSamples, audioSamples;
        public final int videoTracks = 1, audioTracks;
        public final long videoFirstTimeUs, videoLastTimeUs, audioFirstTimeUs, audioLastTimeUs;
        Result(long durationUs, long[] video, long[] audio) {
            durationMs = (durationUs + 999) / 1000;
            videoSamples = video[0];
            videoFirstTimeUs = video[1];
            videoLastTimeUs = video[2];
            audioTracks = audio == null ? 0 : 1;
            audioSamples = audio == null ? 0 : audio[0];
            audioFirstTimeUs = audio == null ? C.TIME_UNSET : audio[1];
            audioLastTimeUs = audio == null ? C.TIME_UNSET : audio[2];
        }
    }

    public static Result remux(File playlist, File output, BooleanSupplier cancelled,
                               DoubleConsumer progress) throws Exception {
        return remux(playlist, output, cancelled, progress, null);
    }

    public static Result remux(File playlist, File output, BooleanSupplier cancelled,
                               DoubleConsumer progress, SegmentProgress segments) throws Exception {
        return remux(playlist, output, cancelled, progress, segments, () -> {});
    }

    public static Result remux(File playlist, File output, BooleanSupplier cancelled,
                               DoubleConsumer progress, SegmentProgress segments, Runnable validating) throws Exception {
        Objects.requireNonNull(cancelled);
        Objects.requireNonNull(progress);
        checkCancelled(cancelled);
        Playlist parsed = parse(playlist);
        if (playlist.getCanonicalFile().equals(output.getCanonicalFile())) throw new IOException("输入输出不能相同");
        if (!output.isAbsolute() || output.getParentFile() == null || !output.getParentFile().isDirectory()) {
            throw new IOException("输出必须是有效目录中的绝对文件路径");
        }
        if (!output.createNewFile()) throw new IOException("输出文件已存在，不会覆盖");
        try {
            Result result;
            try (RandomAccessFile file = new RandomAccessFile(output, "rw")) {
                MultiConfigMp4Joiner writer = new MultiConfigMp4Joiner(file, cancelled);
                int done = 0;
                long elapsed = 0;
                progress.accept(0);
                if (segments != null) segments.accept(0, parsed.segmentCount);
                for (Group group : parsed.groups) {
                    try (SegmentSequence sequence = new SegmentSequence(group.segments, cancelled)) {
                        while (sequence.hasNext()) {
                            checkCancelled(cancelled);
                            long base = elapsed;
                            int completed = done;
                            sequence.begin((read, total) -> {
                                if (segments != null) segments.accept(completed + read, parsed.segmentCount);
                            });
                            Session session;
                            try (Mp4Muxer muxer = writer.beginGroup()) {
                                session = new Session(muxer, cancelled,
                                        value -> progress.accept(Math.min(0.99, (base + value * parsed.durationUs) / parsed.durationUs)),
                                        parsed.durationUs);
                                session.extract(sequence);
                            }
                            writer.endGroup(session.video.firstTime, session.video.samples,
                                    session.audio == null ? 0 : session.audio.firstTime,
                                    session.audio == null ? 0 : session.audio.samples);
                            elapsed += sequence.durationUs;
                            done += sequence.readCount;
                        }
                    }
                }
                if (done != parsed.segmentCount) throw new IOException("未读取全部分片");
                validating.run();
                result = writer.finish(parsed.durationUs);
            }
            checkCancelled(cancelled);
            progress.accept(1);
            return result;
        } catch (Exception | Error failure) {
            if (!output.delete() && output.exists()) failure.addSuppressed(new IOException("未能清理临时 MP4"));
            throw failure;
        }
    }

    private static void checkCancelled(BooleanSupplier cancelled) throws InterruptedIOException {
        if (cancelled.getAsBoolean() || Thread.currentThread().isInterrupted()) throw new InterruptedIOException("转换已取消");
    }

    private static final class Segment {
        final File file;
        final byte[] key, iv;
        final long durationUs;
        Segment(File file, byte[] key, byte[] iv, long durationUs) {
            this.file = file;
            this.key = key;
            this.iv = iv;
            this.durationUs = durationUs;
        }
        InputStream open(BooleanSupplier cancelled) throws Exception {
            checkCancelled(cancelled);
            InputStream source = new FileInputStream(file);
            try {
                if (key != null) {
                    Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
                    cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
                    source = new CipherInputStream(source, cipher);
                }
            } catch (Exception e) {
                try { source.close(); } catch (IOException closeError) { e.addSuppressed(closeError); }
                throw e;
            }
            // Normalize each decrypted segment before concatenation, never the saved file.
            return TsSegmentInputStream.open(source, cancelled);
        }
    }
    private static final class SegmentSequence extends InputStream {
        private final List<Segment> segments;
        private final BooleanSupplier cancelled;
        private SegmentProgress onSegment;
        private int index, readCount;
        private long durationUs;
        private BufferedInputStream current;
        private boolean closed, boundary;
        SegmentSequence(List<Segment> segments, BooleanSupplier cancelled) {
            this.segments = segments;
            this.cancelled = cancelled;
        }
        boolean hasNext() { return current != null || index < segments.size(); }
        void begin(SegmentProgress progress) {
            onSegment = progress;
            durationUs = 0;
            readCount = 0;
            boundary = false;
        }

        // Restart the TS reader only at independent segments, never in a split PES.
        private boolean independent() throws IOException {
            final int limit = 188 * 96;
            current.mark(limit + 1);
            try {
                byte[] packet = new byte[188];
                DataInputStream packets = new DataInputStream(current);
                boolean pat = false, pmt = false;
                for (int pos = 0; pos < limit; pos += 188) {
                    if (packets.read(packet, 0, 1) < 0) return false;
                    packets.readFully(packet, 1, 187);
                    if ((packet[1] & 64) == 0 || (packet[3] & 16) == 0) continue;
                    int p = (packet[3] & 32) == 0 ? 4 : 5 + (packet[4] & 255);
                    if (p + 10 >= 188) continue;
                    int pid = ((packet[1] & 31) << 8) | (packet[2] & 255);
                    if (pid == 0) { pat = true; continue; }
                    int table = p + 1 + (packet[p] & 255);
                    if (pat && table < 188 && packet[table] == 2) pmt = true;
                    if (!pmt || packet[p] != 0 || packet[p+1] != 0 || packet[p+2] != 1
                            || (packet[p+3] & 240) != 224) continue;
                    for (int i = p + 9 + (packet[p+8] & 255); i + 3 < 188; i++) {
                        if (packet[i] != 0 || packet[i+1] != 0 || packet[i+2] != 1) continue;
                        int nal = packet[i+3] & 255;
                        if ((nal & 31) == 7 || (nal >>> 1) == 32) return true;
                    }
                    return false;
                }
                return false;
            } finally { current.reset(); }
        }
        @Override public int read() throws IOException {
            byte[] single = new byte[1];
            return read(single, 0, 1) < 0 ? -1 : single[0] & 255;
        }
        @Override public int read(byte[] data, int offset, int length) throws IOException {
            if (offset < 0 || length < 0 || offset > data.length - length) throw new IndexOutOfBoundsException();
            if (closed) throw new IOException("切片读取流已关闭");
            checkCancelled(cancelled);
            if (length == 0) return 0;
            if (boundary) return -1;
            while (true) {
                if (current == null) {
                    if (index == segments.size()) return -1;
                    try { current = new BufferedInputStream(segments.get(index++).open(cancelled), 188 * 97); }
                    catch (InterruptedIOException error) { throw error; }
                    catch (Exception error) { throw new IOException("无法读取或验证切片 " + segments.get(index - 1).file.getName() + ": " + error.getMessage(), error); }
                    if (readCount > 0 && independent()) {
                        boundary = true;
                        return -1;
                    }
                }
                final int count;
                try { count = current.read(data, offset, length); }
                catch (InterruptedIOException error) { throw error; }
                catch (IOException error) { throw new IOException("切片读取失败 " + segments.get(index - 1).file.getName() + ": " + error.getMessage(), error); }
                if (count >= 0) return count;
                current.close();
                current = null;
                durationUs = Math.addExact(durationUs, segments.get(index - 1).durationUs);
                onSegment.accept(++readCount, segments.size());
                checkCancelled(cancelled);
            }
        }
        @Override public void close() throws IOException {
            closed = true;
            // Closing must never open subsequent segments, especially after cancellation.
            if (current != null) { InputStream previous = current; current = null; previous.close(); }
        }
    }
    private static final class Group {
        final List<Segment> segments = new ArrayList<>();
    }
    private static final class Playlist {
        final List<Group> groups = new ArrayList<>();
        long durationUs;
        int segmentCount;
    }

    private static File localFile(File root, String reference) throws Exception {
        URI uri = new URI(reference);
        if (reference.isEmpty() || reference.indexOf('\\') >= 0 || uri.isAbsolute()
                || uri.getRawAuthority() != null || uri.getRawQuery() != null || uri.getRawFragment() != null
                || uri.getPath() == null || new File(uri.getPath()).isAbsolute()) throw new IOException("只允许剧集目录内的本地引用");
        File file = new File(root, uri.getPath()).getCanonicalFile();
        if (!root.equals(file.getParentFile()) || !file.isFile() || file.length() == 0) throw new IOException("切片或密钥缺失，或引用超出剧集目录");
        return file;
    }
    private static Map<String, String> attributes(String line) throws IOException {
        String text = line.substring(line.indexOf(':') + 1);
        Map<String, String> values = new HashMap<>();
        Matcher matcher = ATTRIBUTE.matcher(text);
        int end = 0;
        while (matcher.find()) {
            if (matcher.start() != end) throw new IOException("HLS 属性格式无效");
            String value = matcher.group(2);
            if (value.startsWith("\"")) value = value.substring(1, value.length() - 1);
            if (values.put(matcher.group(1), value) != null) throw new IOException("HLS 属性重复");
            end = matcher.end();
        }
        if (end != text.length()) throw new IOException("HLS 属性格式无效");
        return values;
    }
    private static byte[] iv(String text, long sequence) throws IOException {
        if (text == null) return ByteBuffer.allocate(16).putLong(0).putLong(sequence).array();
        if (!text.matches("0[xX][0-9a-fA-F]{1,32}")) throw new IOException("AES IV 格式无效");
        byte[] raw = new BigInteger(text.substring(2), 16).toByteArray();
        byte[] result = new byte[16];
        int size = Math.min(raw.length, result.length);
        System.arraycopy(raw, raw.length - size, result, result.length - size, size);
        return result;
    }
    private static Playlist parse(File input) throws Exception {
        if (!input.isFile() || input.length() > 4L * 1024 * 1024) throw new IOException("播放列表不存在或过大");
        File root = input.getCanonicalFile().getParentFile();
        Playlist playlist = new Playlist();
        Group group = new Group();
        byte[] key = null;
        String explicitIv = null;
        long sequence = 0, count = 0, duration = -1;
        boolean ended = false, first = true;
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(new FileInputStream(input), StandardCharsets.UTF_8))) {
            String line;
            while ((line = reader.readLine()) != null) {
                line = line.trim();
                if (first) { first = false; if (!line.equals("#EXTM3U")) throw new IOException("不是 HLS 播放列表"); continue; }
                if (line.isEmpty()) continue;
                if (ended) throw new IOException("ENDLIST 后仍有内容");
                if (line.startsWith("#EXT-X-MAP") || line.startsWith("#EXT-X-BYTERANGE")
                        || line.startsWith("#EXT-X-STREAM-INF") || line.startsWith("#EXT-X-MEDIA:")) {
                    throw new IOException("仅支持 MPEG-TS 剧集，不支持 MAP、BYTERANGE 或主播放列表");
                }
                if (line.startsWith("#EXT-X-MEDIA-SEQUENCE:")) {
                    if (count != 0) throw new IOException("媒体序号必须在切片之前");
                    sequence = Long.parseLong(line.substring(line.indexOf(':') + 1));
                    if (sequence < 0) throw new IOException("媒体序号无效");
                } else if (line.startsWith("#EXTINF:")) {
                    if (duration != -1) throw new IOException("切片时长缺少对应文件");
                    String value = line.substring(8).split(",", 2)[0];
                    double seconds = Double.parseDouble(value);
                    if (!Double.isFinite(seconds) || seconds <= 0 || seconds > 86400) throw new IOException("切片时长无效");
                    duration = Math.round(seconds * 1_000_000);
                } else if (line.equals("#EXT-X-DISCONTINUITY")) {
                    if (duration != -1) throw new IOException("时间轴断点位置无效");
                    if (!group.segments.isEmpty()) { playlist.groups.add(group); group = new Group(); }
                } else if (line.startsWith("#EXT-X-KEY:")) {
                    Map<String, String> attrs = attributes(line);
                    String method = attrs.get("METHOD");
                    if (attrs.containsKey("KEYFORMAT")) throw new IOException("不支持 KEYFORMAT 加密");
                    if ("NONE".equals(method)) { key = null; explicitIv = null; }
                    else if ("AES-128".equals(method)) {
                        File keyFile = localFile(root, attrs.getOrDefault("URI", ""));
                        if (keyFile.length() != 16) throw new IOException("AES-128 密钥必须是16字节");
                        key = new byte[16];
                        try (DataInputStream in = new DataInputStream(new FileInputStream(keyFile))) { in.readFully(key); }
                        explicitIv = attrs.get("IV");
                        iv(explicitIv, 0);
                    } else throw new IOException("仅支持 NONE 或 AES-128 加密");
                } else if (line.equals("#EXT-X-ENDLIST")) {
                    if (duration != -1) throw new IOException("最后切片缺失");
                    ended = true;
                } else if (!line.startsWith("#")) {
                    if (duration <= 0 || ++count > 100000) throw new IOException("切片缺少时长或数量过多");
                    File file = localFile(root, line);
                    group.segments.add(new Segment(file, key, key == null ? null : iv(explicitIv, Math.addExact(sequence, count - 1)), duration));
                    playlist.durationUs = Math.addExact(playlist.durationUs, duration);
                    playlist.segmentCount++;
                    duration = -1;
                } else if (line.contains("URI=")) throw new IOException("不支持的 HLS 外部资源标签");
            }
        }
        if (!ended || count == 0) throw new IOException("只支持已完成且含切片的 HLS 下载");
        if (!group.segments.isEmpty()) playlist.groups.add(group);
        return playlist;
    }

    private static final class OutputTrack {
        final int id;
        long samples, firstTime = Long.MAX_VALUE;
        OutputTrack(int id) { this.id = id; }
    }
    private static String formatDifference(Format a, Format b) {
        List<String> changes = new ArrayList<>();
        if (!Objects.equals(a.sampleMimeType, b.sampleMimeType)) changes.add("编码 " + a.sampleMimeType + " → " + b.sampleMimeType);
        if (a.width != b.width || a.height != b.height) changes.add("分辨率 " + a.width + "×" + a.height + " → " + b.width + "×" + b.height);
        if (a.sampleRate != b.sampleRate) changes.add("采样率 " + a.sampleRate + " → " + b.sampleRate + " Hz");
        if (a.channelCount != b.channelCount) changes.add("声道数 " + a.channelCount + " → " + b.channelCount);
        if (!Objects.equals(a.colorInfo, b.colorInfo)) changes.add("色彩参数");
        boolean initializationChanged = a.initializationData.size() != b.initializationData.size();
        for (int i = 0; !initializationChanged && i < a.initializationData.size(); i++) {
            initializationChanged = !Arrays.equals(a.initializationData.get(i), b.initializationData.get(i));
        }
        if (initializationChanged) changes.add("编码初始化数据");
        return String.join("、", changes);
    }
    private static final class Sample {
        final Track track;
        final byte[] data;
        final long time;
        final int flags;
        Sample(Track track, byte[] data, long time, int flags) { this.track = track; this.data = data; this.time = time; this.flags = flags; }
    }
    private static final class Session {
        final Mp4Muxer muxer;
        final BooleanSupplier cancelled;
        OutputTrack video, audio;
        final DoubleConsumer progress;
        final long totalDurationUs;
        long lastProgressNanos;
        double lastProgress = -1;
        Session(Mp4Muxer muxer, BooleanSupplier cancelled, DoubleConsumer progress, long totalDurationUs) {
            this.muxer = muxer;
            this.cancelled = cancelled;
            this.progress = progress;
            this.totalDurationUs = totalDurationUs;
        }
        void reportProgress(long positionUs) {
            double value = Math.max(0, Math.min(0.99, (double) positionUs / totalDurationUs));
            long now = System.nanoTime();
            if (lastProgress >= 0 && value - lastProgress < 0.01
                    && now - lastProgressNanos < 75_000_000L) return;
            if (value < lastProgress) value = lastProgress;
            if (value == lastProgress && now - lastProgressNanos < 75_000_000L) return;
            lastProgress = value;
            lastProgressNanos = now;
            progress.accept(value);
        }
        OutputTrack output(int type, Format format) throws Exception {
            OutputTrack existing = type == C.TRACK_TYPE_VIDEO ? video : audio;
            if (existing != null) throw new IOException("不支持同组内的多条音轨或视频轨");
            String mime = format.sampleMimeType;
            if (type == C.TRACK_TYPE_VIDEO && !("video/avc".equals(mime) || "video/hevc".equals(mime))) throw new IOException("仅支持 H.264/H.265 视频");
            if (type == C.TRACK_TYPE_AUDIO && !"audio/mp4a-latm".equals(mime)) throw new IOException("仅支持 AAC 音频");
            existing = new OutputTrack(muxer.addTrack(format));
            if (type == C.TRACK_TYPE_VIDEO) video = existing; else audio = existing;
            return existing;
        }
        void extract(SegmentSequence input) throws Exception {
            GroupOutput out = new GroupOutput(this);
            List<ElementaryStreamReader> videoReaders = new ArrayList<>();
            DefaultTsPayloadReaderFactory defaults = new DefaultTsPayloadReaderFactory(0);
            TsPayloadReader.Factory factory = new TsPayloadReader.Factory() {
                public android.util.SparseArray<TsPayloadReader> createInitialPayloadReaders() { return defaults.createInitialPayloadReaders(); }
                public TsPayloadReader createPayloadReader(int type, TsPayloadReader.EsInfo info) {
                    ElementaryStreamReader reader = null;
                    if (type == TsExtractor.TS_STREAM_TYPE_H264) reader = new H264Reader(new SeiReader(Collections.emptyList(), "video/mp2t"), false, true, "video/mp2t");
                    if (type == TsExtractor.TS_STREAM_TYPE_H265) reader = new H265Reader(new SeiReader(Collections.emptyList(), "video/mp2t"), "video/mp2t");
                    if (reader == null) return defaults.createPayloadReader(type, info);
                    videoReaders.add(reader);
                    return new PesReader(reader);
                }
            };
            TsExtractor extractor = new TsExtractor(TsExtractor.MODE_HLS, new TimestampAdjuster(0), factory);
            extractor.init(out);
            try {
                DefaultExtractorInput data = new DefaultExtractorInput((b, o, n) -> {
                    checkCancelled(cancelled); return input.read(b, o, n);
                }, 0, C.LENGTH_UNSET);
                PositionHolder seek = new PositionHolder();
                int result;
                do {
                    checkCancelled(cancelled);
                    result = extractor.read(data, seek);
                    if (result == Extractor.RESULT_SEEK) throw new IOException("不支持切片随机跳转");
                } while (result != Extractor.RESULT_END_OF_INPUT);
                // The TS reader needs an explicit final access-unit flush to preserve the last frame.
                for (ElementaryStreamReader reader : videoReaders) reader.endOfInputReached();
                out.finish(input.durationUs);
            } finally { extractor.release(); }
        }
    }
    private static final class GroupOutput implements ExtractorOutput {
        final Session session;
        final Map<Integer, Track> tracks = new LinkedHashMap<>();
        final List<Sample> waiting = new ArrayList<>();
        int waitingBytes;
        boolean tracksEnded, started;
        long originUs;
        GroupOutput(Session session) { this.session = session; }
        public TrackOutput track(int id, int type) {
            if (type != C.TRACK_TYPE_VIDEO && type != C.TRACK_TYPE_AUDIO) return new DiscardingTrackOutput();
            Track known = tracks.get(id);
            if (known != null) return known;
            for (Track t : tracks.values()) if (t.type == type) throw new IllegalStateException("不支持多条同类型媒体轨道");
            if (started) throw new IllegalStateException("媒体轨道在输出开始后变化");
            Track track = new Track(this, type);
            tracks.put(id, track);
            return track;
        }
        public void endTracks() { tracksEnded = true; }
        public void seekMap(SeekMap map) {}
        void accept(Sample sample) throws Exception {
            checkCancelled(session.cancelled);
            if (!started) {
                if ((long) waitingBytes + sample.data.length > MAX_BUFFER) throw new IOException("等待轨道信息的样本过多");
                waiting.add(sample); waitingBytes += sample.data.length;
                maybeStart();
            } else emit(sample);
        }
        void maybeStart() throws Exception {
            if (started || !tracksEnded || tracks.isEmpty()) return;
            for (Track track : tracks.values()) {
                if (track.format == null) return;
                boolean hasSample = false;
                for (Sample sample : waiting) if (sample.track == track) { hasSample = true; break; }
                if (!hasSample) return;
            }
            originUs = Long.MAX_VALUE;
            for (Sample sample : waiting) originUs = Math.min(originUs, sample.time);
            if (originUs == Long.MAX_VALUE) return;
            started = true;
            for (Sample sample : waiting) emit(sample);
            waiting.clear(); waitingBytes = 0;
        }
        void emit(Sample sample) throws Exception {
            long timestamp = Math.subtractExact(sample.time, originUs);
            // Preserve presentation order, including B-frame reordering; do not force monotonic PTS.
            int flags = sample.flags & C.BUFFER_FLAG_KEY_FRAME;
            session.muxer.writeSampleData(sample.track.output.id, ByteBuffer.wrap(sample.data), new BufferInfo(timestamp, sample.data.length, flags));
            OutputTrack output = sample.track.output;
            output.samples++;
            output.firstTime = Math.min(output.firstTime, timestamp);
            session.reportProgress(timestamp);
        }
        void finish(long durationUs) throws Exception {
            for (Track track : tracks.values()) track.flushVideoSample();
            maybeStart();
            if (!started || tracks.values().stream().noneMatch(t -> t.type == C.TRACK_TYPE_VIDEO)) throw new IOException("无法提取完整视频轨道");
            long endUs = 0;
            for (Track track : tracks.values()) {
                if (track.used != 0 || track.count == 0) throw new IOException("媒体存在未完成或空的音视频样本");
                long lastDuration = track.type == C.TRACK_TYPE_AUDIO
                        ? Math.round(1024_000_000.0 / track.format.sampleRate)
                        : track.secondMaxTime == Long.MIN_VALUE ? 0 : track.maxTime - track.secondMaxTime;
                if (lastDuration <= 0) throw new IOException("无法确定末尾样本时长");
                long trackEnd = track.maxTime - originUs + lastDuration;
                endUs = Math.max(endUs, trackEnd);
            }
            if (Math.abs(endUs - durationUs) > Math.max(1_000_000L, durationUs / 100)) throw new IOException("切片时长或时间戳不连续，无法保证完整合并");
        }
    }
    private static final class AvcUnits {
        final boolean hasVcl;
        final byte[] nonAudData;
        AvcUnits(boolean hasVcl, byte[] nonAudData) { this.hasVcl = hasVcl; this.nonAudData = nonAudData; }
    }
    private static AvcUnits avcUnits(byte[] sample) throws IOException {
        List<Integer> starts = new ArrayList<>();
        for (int i = 0; i + 3 < sample.length; i++) {
            if (sample[i] == 0 && sample[i + 1] == 0 && sample[i + 2] == 1) {
                starts.add(i > 0 && sample[i - 1] == 0 ? i - 1 : i);
                i += 2;
            }
        }
        if (starts.isEmpty()) throw new IOException("H.264 样本缺少 Annex-B NAL 边界");
        ByteArrayOutputStream nonAud = new ByteArrayOutputStream();
        boolean vcl = false;
        for (int i = 0; i < starts.size(); i++) {
            int start = starts.get(i);
            int end = i + 1 < starts.size() ? starts.get(i + 1) : sample.length;
            int header = start + (sample[start + 2] == 1 ? 3 : 4);
            if (header >= end) throw new IOException("H.264 NAL 单元被截断");
            int type = sample[header] & 31;
            if (type == 0 || (sample[header] & 0x80) != 0) throw new IOException("H.264 NAL 头无效");
            if (type >= 1 && type <= 5) vcl = true;
            if (type == 19 || type == 20 || type == 21) throw new IOException("不支持扩展 H.264 图像类型");
            if (type != 9) nonAud.write(sample, i == 0 ? 0 : start, end - (i == 0 ? 0 : start));
        }
        return new AvcUnits(vcl, nonAud.toByteArray());
    }
    private static byte[] concatenate(byte[] first, byte[] second) throws IOException {
        if ((long) first.length + second.length > MAX_BUFFER) throw new IOException("音视频样本和前缀超过16MiB安全上限");
        byte[] combined = Arrays.copyOf(first, first.length + second.length);
        System.arraycopy(second, 0, combined, first.length, second.length);
        return combined;
    }

    private static final class Track implements TrackOutput {
        final GroupOutput owner;
        final int type;
        Format format;
        OutputTrack output;
        byte[] pending = new byte[65536];
        int used;
        byte[] avcPrefix = new byte[0];
        Sample heldAvcSample;
        long count, maxTime = Long.MIN_VALUE, secondMaxTime = Long.MIN_VALUE;
        Track(GroupOutput owner, int type) { this.owner = owner; this.type = type; }
        void capacity(int length) {
            if (length < 0 || length > MAX_BUFFER) throw new IllegalStateException("音视频样本超过16MiB安全上限");
            if (length > pending.length) pending = Arrays.copyOf(pending, Math.min(MAX_BUFFER, Math.max(length, pending.length * 2)));
        }
        public void format(Format f) {
            try {
                if (format != null) {
                    String difference = formatDifference(format, f);
                    if (!difference.isEmpty()) throw new IOException("非独立切片内" + (type == C.TRACK_TYPE_VIDEO ? "视频" : "音频")
                            + "参数变化（" + difference + "），无法无损合并；原 HLS 已保留");
                }
                if (format == null) { format = f; output = owner.session.output(type, f); }
                owner.maybeStart();
            } catch (Exception e) { throw new IllegalStateException(e.getMessage(), e); }
        }
        public int sampleData(DataReader reader, int length, boolean allowEnd, int part) throws IOException {
            if (part != SAMPLE_DATA_PART_MAIN) throw new IOException("不支持加密样本附加信息");
            checkCancelled(owner.session.cancelled);
            capacity(Math.addExact(used, length));
            int read = reader.read(pending, used, length);
            if (read < 0) { if (!allowEnd) throw new EOFException("音视频样本截断"); return C.RESULT_END_OF_INPUT; }
            used += read; return read;
        }
        public void sampleData(ParsableByteArray data, int length, int part) {
            if (part != SAMPLE_DATA_PART_MAIN) throw new IllegalStateException("不支持加密样本附加信息");
            capacity(Math.addExact(used, length)); data.readBytes(pending, used, length); used += length;
        }
        void flushVideoSample() throws Exception {
            if (format == null || !"video/avc".equals(format.sampleMimeType)) return;
            if (used > 0) {
                AvcUnits units = avcUnits(Arrays.copyOf(pending, used));
                if (units.hasVcl) throw new IOException("H.264 末尾存在未提交的图像样本");
                avcPrefix = concatenate(avcPrefix, units.nonAudData);
                used = 0;
            }
            if (heldAvcSample == null) {
                if (avcPrefix.length > 0) throw new IOException("H.264 只有参数包，没有完整图像样本");
                return;
            }
            Sample last = heldAvcSample;
            heldAvcSample = null;
            if (avcPrefix.length > 0) {
                last = new Sample(this, concatenate(last.data, avcPrefix), last.time, last.flags);
                avcPrefix = new byte[0];
            }
            owner.accept(last);
        }
        public void sampleMetadata(long time, int flags, int size, int offset, CryptoData crypto) {
            try {
                if (crypto != null || size <= 0 || offset < 0) throw new IOException("无效或加密的媒体样本");
                int end = used - offset, begin = end - size;
                String bounds = "begin=" + begin + ", end=" + end + ", used=" + used + ", size=" + size + ", offset=" + offset;
                if (end < 0 || begin < 0 || end > used) throw new IOException("音视频样本边界不完整：" + bounds);
                boolean avc = format != null && "video/avc".equals(format.sampleMimeType);
                if (begin > 0) {
                    if (!avc) throw new IOException("非 H.264 样本存在未归属前缀：" + bounds);
                    AvcUnits prefix;
                    try {
                        prefix = avcUnits(Arrays.copyOf(pending, begin));
                    } catch (IOException e) {
                        throw new IOException("H.264 样本前缀无效：" + bounds, e);
                    }
                    if (prefix.hasVcl) throw new IOException("H.264 未归属前缀含图像数据：" + bounds);
                    avcPrefix = concatenate(avcPrefix, prefix.nonAudData);
                }
                byte[] sample = Arrays.copyOfRange(pending, begin, end);
                System.arraycopy(pending, end, pending, 0, offset);
                used = offset;
                if (avc) {
                    AvcUnits units = avcUnits(sample);
                    if (!units.hasVcl) {
                        // AUD-only metadata is not a picture; preserve all other prefix NAL units.
                        avcPrefix = concatenate(avcPrefix, units.nonAudData);
                        return;
                    }
                }
                if (time == C.TIME_UNSET || format == null) throw new IOException("图像或音频样本缺少时间戳或格式");
                if (type == C.TRACK_TYPE_VIDEO && count == 0 && (flags & C.BUFFER_FLAG_KEY_FRAME) == 0) throw new IOException("视频组首帧不是关键帧");
                count++;
                if (time > maxTime) { secondMaxTime = maxTime; maxTime = time; }
                else if (time < maxTime && time > secondMaxTime) secondMaxTime = time;
                if (avc) {
                    if (heldAvcSample != null) owner.accept(heldAvcSample);
                    if (avcPrefix.length > 0) {
                        sample = concatenate(avcPrefix, sample);
                        avcPrefix = new byte[0];
                    }
                    heldAvcSample = new Sample(this, sample, time, flags);
                } else owner.accept(new Sample(this, sample, time, flags));
            } catch (Exception e) { throw new IllegalStateException(e.getMessage(), e); }
        }
    }
}
