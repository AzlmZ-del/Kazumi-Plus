package com.example.kazumi;

import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import androidx.media3.muxer.Mp4Muxer;
import androidx.media3.muxer.SeekableMuxerOutput;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.io.RandomAccessFile;
import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BooleanSupplier;

public final class MultiConfigMp4Joiner {
    private static final long TIMESCALE = 90_000;
    private static final int MAX_MOOV = 256 * 1024 * 1024;
    private final RandomAccessFile file;
    private final BooleanSupplier cancelled;
    private final Map<String, Track> tracks = new LinkedHashMap<>();
    private long base;
    private long end;

    MultiConfigMp4Joiner(RandomAccessFile file, BooleanSupplier cancelled) {
        this.file = file;
        this.cancelled = cancelled;
    }

    // Media3 sees a fresh file, but its media bytes already occupy their final offsets.
    Mp4Muxer beginGroup() throws IOException {
        base = file.length();
        file.seek(base);
        SeekableMuxerOutput window = new SeekableMuxerOutput() {
            private boolean open = true;
            @Override public long getPosition() throws IOException { return file.getFilePointer() - base; }
            @Override public long getSize() throws IOException { return file.length() - base; }
            @Override public void setPosition(long position) throws IOException {
                if (position < 0) throw invalid("negative position");
                file.seek(add(base, position));
            }
            @Override public void truncate(long length) throws IOException {
                if (length < 0) throw invalid("negative length");
                if (length < getSize()) file.setLength(add(base, length));
            }
            @Override public int write(ByteBuffer data) throws IOException {
                check(cancelled);
                return file.getChannel().write(data);
            }
            @Override public boolean isOpen() { return open; }
            @Override public void close() { open = false; }
        };
        return new Mp4Muxer.Builder(window).setAttemptStreamableOutputEnabled(false).build();
    }

    void endGroup(long firstVideoUs, long videoSamples, long firstAudioUs, long audioSamples) throws IOException {
        check(cancelled);
        Movie movie = readMovie(file, base, cancelled);
        Map<String, InputTrack> inputs = new LinkedHashMap<>();
        long shift = 0;
        for (Box box : children(movie.moov, 8)) {
            if (!box.type.equals("trak")) continue;
            InputTrack input = readTrack(box, movie, cancelled);
            if (inputs.put(input.handler, input) != null) throw invalid("duplicate track");
            boolean video = input.handler.equals("vide");
            if (input.sizes.length != (video ? videoSamples : audioSamples)) throw invalid("missing samples");
            if (video && (input.syncSamples.isEmpty() || input.syncSamples.get(0) != 1L)) {
                throw invalid("group does not start with a sync frame");
            }
            input.first = scale(video ? firstVideoUs : firstAudioUs, TIMESCALE, 1_000_000);
            if (input.first < 0) throw invalid("negative sample origin");
            Track target = tracks.get(input.handler);
            if (target != null) shift = Math.max(shift, target.presentationEnd - input.first);
        }
        if (!inputs.containsKey("vide") || inputs.containsKey("soun") != (audioSamples > 0)
                || (!tracks.isEmpty() && !tracks.keySet().equals(inputs.keySet()))) throw invalid("group track set changed");
        for (InputTrack input : inputs.values()) append(input, add(shift, input.first));
        // Retain mdat in place. Replace subsequent ftyp headers with padding and reclaim each local moov.
        if (base != 0) {
            file.seek(base + 4);
            file.writeInt(fourcc("free"));
        }
        file.setLength(add(base, movie.moovOffset));
    }

    private void append(InputTrack parsed, long desiredOrigin) throws IOException {
        Track target = tracks.get(parsed.handler);
        if (target == null) {
            target = new Track(parsed, tracks.size() + 1);
            target.start = desiredOrigin;
            tracks.put(parsed.handler, target);
        }
        if (!target.codecFamily.equals(parsed.codecFamily)) throw new IOException("断点前后编码类型不同，无法无损合并");
        if (parsed.entries.size() != 1) throw invalid("unexpected group descriptions");
        byte[] entry = parsed.entries.get(0);
        int index = 0;
        while (index < target.entries.size() && !Arrays.equals(entry, target.entries.get(index))) index++;
        if (index == target.entries.size()) target.entries.add(entry);
        target.width = Math.max(target.width, parsed.width);
        target.height = Math.max(target.height, parsed.height);
        long gap = desiredOrigin - target.start - target.decodeDuration;
        if (gap < 0 || gap > TIMESCALE) throw invalid("inconsistent track timing");
        if (gap != 0) {
            target.stts.extendLast(gap);
            target.decodeDuration += gap;
        }
        long inputDts = 0;
        long minPts = Long.MAX_VALUE;
        for (int i = 0; i < parsed.sizes.length; i++) {
            minPts = Math.min(minPts, add(inputDts, parsed.composition[i]));
            inputDts = add(inputDts, parsed.durations[i]);
        }
        inputDts = 0;
        long sampleBase = target.sampleCount;
        for (int i = 0; i < parsed.sizes.length; i++) {
            if ((i & 4095) == 0) check(cancelled);
            long nextDts = add(inputDts, parsed.durations[i]);
            long delta = scale(nextDts, TIMESCALE, parsed.timescale) - scale(inputDts, TIMESCALE, parsed.timescale);
            if (delta <= 0 || delta > 0xffffffffL || parsed.sizes[i] == 0) throw invalid("invalid sample");
            long pts = add(desiredOrigin, scale(add(inputDts, parsed.composition[i]) - minPts,
                    TIMESCALE, parsed.timescale));
            // Track start belongs in the edit list, not in the decoder's reordering offset.
            long offset = pts - target.start - target.decodeDuration;
            if (offset < Integer.MIN_VALUE || offset > Integer.MAX_VALUE) throw invalid("composition offset overflow");
            target.stts.add(delta);
            target.ctts.add(offset);
            target.decodeDuration = add(target.decodeDuration, delta);
            target.last = Math.max(target.last, pts);
            target.sizes.add(parsed.sizes[i]);
            target.sampleCount++;
            inputDts = nextDts;
        }
        target.presentationEnd = add(target.start, target.decodeDuration);
        if (target.last >= target.presentationEnd) throw invalid("invalid presentation duration");
        end = Math.max(end, target.presentationEnd);
        for (long sync : parsed.syncSamples) target.syncSamples.add(add(sampleBase, sync));
        for (InputChunk chunk : parsed.chunks) {
            target.chunks.add(new InputChunk(add(base, chunk.offset), chunk.length, chunk.samples, index + 1));
        }
    }

    LocalHlsRemuxer.Result finish(long expectedUs) throws IOException {
        check(cancelled);
        long durationUs = scale(end, 1_000_000, TIMESCALE);
        if (Math.abs(durationUs - expectedUs) > Math.max(1_000_000L, expectedUs / 100)) {
            throw new IOException("合并后媒体时长与播放列表不一致");
        }
        byte[] moov = makeMoov(tracks, end, cancelled);
        file.seek(file.length());
        file.write(moov);
        file.getFD().sync();
        Movie movie = readMovie(file, 0, cancelled);
        int verified = 0;
        for (Box trak : children(movie.moov, 8)) {
            if (!trak.type.equals("trak")) continue;
            InputTrack parsed = readTrack(trak, movie, cancelled);
            Track expected = tracks.get(parsed.handler);
            if (expected == null || parsed.sizes.length != expected.sampleCount
                    || parsed.entries.size() != expected.entries.size()
                    || parsed.chunks.size() != expected.chunks.size()
                    || !parsed.syncSamples.equals(expected.syncSamples)
                    || !expected.stts.matches(parsed.durations)
                    || !expected.ctts.matches(parsed.composition)) throw invalid("output index verification");
            for (int i = 0; i < parsed.entries.size(); i++) {
                if (!Arrays.equals(parsed.entries.get(i), expected.entries.get(i))) throw invalid("output sample description verification");
            }
            for (int i = 0; i < parsed.sizes.length; i++) {
                if ((i & 4095) == 0) check(cancelled);
                if (parsed.sizes[i] != expected.sizes.get(i)) throw invalid("output sample size verification");
            }
            for (int i = 0; i < parsed.chunks.size(); i++) {
                InputChunk actual = parsed.chunks.get(i);
                InputChunk wanted = expected.chunks.get(i);
                if (actual.offset != wanted.offset || actual.length != wanted.length
                        || actual.samples != wanted.samples || actual.description != wanted.description) {
                    throw invalid("output chunk verification");
                }
            }
            verified++;
        }
        if (verified != tracks.size()) throw invalid("output track verification");
        return new LocalHlsRemuxer.Result(durationUs, summary("vide"), summary("soun"));
    }

    private long[] summary(String handler) throws IOException {
        Track track = tracks.get(handler);
        return track == null ? null : new long[]{track.sampleCount, scale(track.start, 1_000_000, TIMESCALE),
                scale(track.last, 1_000_000, TIMESCALE)};
    }

    private static Movie readMovie(RandomAccessFile file, long base, BooleanSupplier cancelled) throws IOException {
        Movie movie = new Movie();
        long length = file.length() - base;
        long position = 0;
        while (position < length) {
            check(cancelled);
            if (length - position < 8) throw invalid("top-level box header");
            file.seek(add(base, position));
            long size = file.readInt() & 0xffffffffL;
            String type = type(file.readInt());
            if (position == 0 && !type.equals("ftyp")) throw invalid("missing ftyp");
            int header = 8;
            if (size == 1) { if (length - position < 16) throw invalid("extended box"); size = file.readLong(); header = 16; }
            else if (size == 0) size = length - position;
            if (size < header || size > length - position) throw invalid("top-level box boundary");
            if (type.equals("moof")) throw invalid("fragmented MP4");
            if (type.equals("moov")) {
                if (movie.moov != null || size - header > MAX_MOOV || size != length - position) throw invalid("moov layout");
                movie.moovOffset = position;
                byte[] raw = new byte[(int) (size - header)];
                file.readFully(raw);
                movie.moov = box("moov", raw);
            } else if (type.equals("mdat")) movie.media.add(new long[]{position + header, position + size});
            position += size;
        }
        if (movie.moov == null || movie.media.isEmpty()) throw invalid("missing moov/mdat");
        Box mvhd = required(children(movie.moov, 8), "mvhd");
        int version = version(mvhd);
        movie.timescale = uint(mvhd.data, version == 1 ? 28 : 20);
        if (movie.timescale == 0) throw invalid("movie timescale");
        return movie;
    }

    private static InputTrack readTrack(Box trak, Movie movie, BooleanSupplier cancelled) throws IOException {
        List<Box> trackBoxes = children(trak.data, 8);
        Box tkhd = required(trackBoxes, "tkhd");
        List<Box> media = children(required(trackBoxes, "mdia").data, 8);
        Box mdhd = required(media, "mdhd");
        Box hdlr = required(media, "hdlr");
        require(hdlr.data, 16, 4);
        String handler = type(intAt(hdlr.data, 16));
        if (!handler.equals("vide") && !handler.equals("soun")) throw invalid("unsupported track " + handler);
        InputTrack result = new InputTrack();
        result.handler = handler;
        result.hdlr = hdlr.data;
        int mdVersion = version(mdhd);
        result.timescale = uint(mdhd.data, mdVersion == 1 ? 28 : 20);
        if (result.timescale == 0) throw invalid("media timescale");
        result.language = ushort(mdhd.data, mdVersion == 1 ? 40 : 28);
        int tkVersion = version(tkhd);
        int matrixOffset = tkVersion == 1 ? 60 : 48;
        require(tkhd.data, matrixOffset, 44);
        result.matrix = Arrays.copyOfRange(tkhd.data, matrixOffset, matrixOffset + 36);
        result.width = intAt(tkhd.data, matrixOffset + 36);
        result.height = intAt(tkhd.data, matrixOffset + 40);
        Box edts = optional(trackBoxes, "edts");
        if (edts != null) validateEdits(required(children(edts.data, 8), "elst"));
        List<Box> minf = children(required(media, "minf").data, 8);
        result.mediaHeader = required(minf, handler.equals("vide") ? "vmhd" : "smhd").data;
        List<Box> stbl = children(required(minf, "stbl").data, 8);
        for (Box box : stbl) {
            if (box.type.equals("senc") || box.type.equals("saiz") || box.type.equals("saio")) throw invalid("encrypted media");
        }
        Box stsd = required(stbl, "stsd");
        long entryCount = uint(stsd.data, 12);
        List<Box> entries = children(stsd.data, 16);
        if (entryCount != entries.size() || entryCount == 0) throw invalid("stsd entries");
        for (Box entry : entries) {
            boolean allowed = handler.equals("soun") ? entry.type.equals("mp4a")
                    : entry.type.equals("avc1") || entry.type.equals("avc3") || entry.type.equals("hvc1") || entry.type.equals("hev1");
            if (!allowed || ushort(entry.data, 14) != 1) throw invalid("unsupported sample entry " + entry.type);
            String family = handler.equals("soun") ? "aac" : entry.type.startsWith("avc") ? "avc" : "hevc";
            if (result.codecFamily != null && !result.codecFamily.equals(family)) throw invalid("mixed sample entry codec families");
            result.codecFamily = family;
            result.entries.add(entry.data);
        }
        Box stsz = required(stbl, "stsz");
        long fixedSize = uint(stsz.data, 12);
        int samples = count(stsz.data, 16, fixedSize == 0 ? 4 : 0);
        if (samples == 0) throw invalid("empty track");
        result.sizes = new long[samples];
        for (int i = 0; i < samples; i++) {
            result.sizes[i] = fixedSize == 0 ? uint(stsz.data, 20 + i * 4) : fixedSize;
        }
        result.durations = expand(required(stbl, "stts"), samples, false, cancelled);
        Box ctts = optional(stbl, "ctts");
        result.composition = ctts == null ? new long[samples] : expand(ctts, samples, version(ctts) == 1, cancelled);
        Box stss = optional(stbl, "stss");
        if (stss == null) {
            for (int i = 1; i <= samples; i++) result.syncSamples.add((long) i);
        } else {
            int count = count(stss.data, 12, 4);
            long previous = 0;
            for (int i = 0; i < count; i++) {
                long sample = uint(stss.data, 16 + i * 4);
                if (sample <= previous || sample > samples) throw invalid("sync sample index");
                result.syncSamples.add(sample); previous = sample;
            }
        }
        Box offsets = optional(stbl, "co64");
        boolean wide = offsets != null;
        if (offsets == null) offsets = required(stbl, "stco");
        int chunkCount = count(offsets.data, 12, wide ? 8 : 4);
        Box stsc = required(stbl, "stsc");
        int mappings = count(stsc.data, 12, 12);
        if (mappings == 0 || chunkCount == 0 || uint(stsc.data, 16) != 1) throw invalid("chunk mapping");
        int mapping = 0;
        int sample = 0;
        int mediaIndex = 0;
        long previousFirst = 0;
        for (int i = 0; i < mappings; i++) {
            long start = uint(stsc.data, 16 + i * 12);
            if (start <= previousFirst || start > chunkCount) throw invalid("stsc first chunk");
            previousFirst = start;
        }
        for (int i = 0; i < chunkCount; i++) {
            if ((i & 4095) == 0) check(cancelled);
            if (mapping + 1 < mappings && uint(stsc.data, 16 + (mapping + 1) * 12) == i + 1L) mapping++;
            long perChunk = uint(stsc.data, 20 + mapping * 12);
            long description = uint(stsc.data, 24 + mapping * 12);
            if (perChunk == 0 || perChunk > samples - sample || description == 0 || description > entryCount) throw invalid("stsc sample/description index");
            long offset = wide ? longAt(offsets.data, 16 + i * 8) : uint(offsets.data, 16 + i * 4);
            long size = 0;
            for (int j = 0; j < perChunk; j++) size = add(size, result.sizes[sample++]);
            while (mediaIndex < movie.media.size() && offset >= movie.media.get(mediaIndex)[1]) mediaIndex++;
            if (mediaIndex == movie.media.size()) throw invalid("chunk past mdat");
            long[] range = movie.media.get(mediaIndex);
            if (offset < range[0] || size > range[1] - offset) throw invalid("chunk outside mdat");
            result.chunks.add(new InputChunk(offset, size, perChunk, (int) description));
        }
        if (sample != samples) throw invalid("incomplete chunk mapping");
        return result;
    }

    private static void validateEdits(Box elst) throws IOException {
        int version = version(elst);
        int stride = version == 1 ? 20 : 12;
        int count = count(elst.data, 12, stride);
        boolean media = false;
        for (int i = 0; i < count; i++) {
            int offset = 16 + i * stride;
            long mediaTime = version == 1 ? longAt(elst.data, offset + 8) : intAt(elst.data, offset + 4);
            if (intAt(elst.data, offset + stride - 4) != 0x00010000 || mediaTime < -1
                    || media || (mediaTime == -1 && i != 0)) throw invalid("unsupported edit list");
            if (mediaTime >= 0) media = true;
        }
        if (!media) throw invalid("missing media edit");
    }

    private static long[] expand(Box box, int samples, boolean signed,
                                  BooleanSupplier cancelled) throws IOException {
        int entries = count(box.data, 12, 8);
        long[] values = new long[samples];
        int sample = 0;
        for (int i = 0; i < entries; i++) {
            if ((i & 4095) == 0) check(cancelled);
            long count = uint(box.data, 16 + i * 8);
            long value = signed ? intAt(box.data, 20 + i * 8) : uint(box.data, 20 + i * 8);
            if (count == 0 || count > samples - sample || (box.type.equals("stts") && value == 0)) throw invalid("time table run");
            Arrays.fill(values, sample, sample + (int) count, value);
            sample += (int) count;
        }
        if (sample != samples) throw invalid("time table sample count");
        return values;
    }

    private static byte[] makeMoov(Map<String, Track> tracks, long timeline,
                                   BooleanSupplier cancelled) throws IOException {
        long duration = timeline;
        for (Track track : tracks.values()) duration = Math.max(duration, track.presentationEnd);
        final long movieDuration = duration;
        List<byte[]> contents = new ArrayList<>();
        contents.add(box("mvhd", bytes(out -> {
            out.writeInt(0x01000000); out.writeLong(0); out.writeLong(0);
            out.writeInt((int) TIMESCALE); out.writeLong(movieDuration);
            out.writeInt(0x00010000); out.writeShort(0x0100); out.write(new byte[10]);
            out.write(identityMatrix()); out.write(new byte[24]); out.writeInt(tracks.size() + 1);
        })));
        for (Track track : tracks.values()) {
            check(cancelled);
            contents.add(makeTrack(track, track.presentationEnd, cancelled));
        }
        return box("moov", concat(contents));
    }

    private static byte[] makeTrack(Track track, long movieDuration,
                                    BooleanSupplier cancelled) throws IOException {
        byte[] tkhd = box("tkhd", bytes(out -> {
            out.writeInt(0x01000007); out.writeLong(0); out.writeLong(0);
            out.writeInt(track.id); out.writeInt(0); out.writeLong(movieDuration);
            out.writeLong(0); out.writeShort(0); out.writeShort(0);
            out.writeShort(track.handler.equals("soun") ? 0x0100 : 0); out.writeShort(0);
            out.write(track.matrix); out.writeInt(track.width); out.writeInt(track.height);
        }));
        byte[] mdhd = box("mdhd", bytes(out -> {
            out.writeInt(0x01000000); out.writeLong(0); out.writeLong(0);
            out.writeInt((int) TIMESCALE); out.writeLong(track.decodeDuration);
            out.writeShort(track.language); out.writeShort(0);
        }));
        List<byte[]> tables = new ArrayList<>();
        tables.add(box("stsd", bytes(out -> {
            out.writeInt(0); out.writeInt(track.entries.size());
            for (byte[] entry : track.entries) out.write(entry);
        })));
        tables.add(track.stts.box("stts", 0));
        tables.add(track.ctts.box("ctts", 0x01000000));
        tables.add(box("stsz", bytes(out -> {
            out.writeInt(0); out.writeInt(0); out.writeInt((int) track.sampleCount);
            for (int i = 0; i < track.sizes.size(); i++) {
                if ((i & 4095) == 0) check(cancelled);
                out.writeInt((int) track.sizes.get(i).longValue());
            }
        })));
        tables.add(box("stsc", bytes(out -> {
            int runs = 0; long previousSamples = -1; int previousDescription = -1;
            for (InputChunk chunk : track.chunks) {
                if (chunk.samples != previousSamples || chunk.description != previousDescription) runs++;
                previousSamples = chunk.samples; previousDescription = chunk.description;
            }
            out.writeInt(0); out.writeInt(runs);
            previousSamples = -1; previousDescription = -1;
            for (int i = 0; i < track.chunks.size(); i++) {
                if ((i & 4095) == 0) check(cancelled);
                InputChunk chunk = track.chunks.get(i);
                if (chunk.samples != previousSamples || chunk.description != previousDescription) {
                    out.writeInt(i + 1); out.writeInt((int) chunk.samples); out.writeInt(chunk.description);
                }
                previousSamples = chunk.samples; previousDescription = chunk.description;
            }
        })));
        tables.add(box("co64", bytes(out -> {
            out.writeInt(0); out.writeInt(track.chunks.size());
            for (int i = 0; i < track.chunks.size(); i++) {
                if ((i & 4095) == 0) check(cancelled);
                out.writeLong(track.chunks.get(i).offset);
            }
        })));
        if (track.syncSamples.size() != track.sampleCount) tables.add(box("stss", bytes(out -> {
            out.writeInt(0); out.writeInt(track.syncSamples.size());
            for (long sample : track.syncSamples) out.writeInt((int) sample);
        })));
        byte[] url = box("url ", bytes(out -> out.writeInt(1)));
        byte[] dref = box("dref", bytes(out -> { out.writeInt(0); out.writeInt(1); out.write(url); }));
        byte[] minf = box("minf", concat(Arrays.asList(track.mediaHeader, box("dinf", dref), box("stbl", concat(tables)))));
        byte[] edits = track.start == 0 ? new byte[0] : box("edts", box("elst", bytes(out -> {
            out.writeInt(0x01000000); out.writeInt(2);
            out.writeLong(track.start); out.writeLong(-1); out.writeInt(0x00010000);
            out.writeLong(track.decodeDuration); out.writeLong(0); out.writeInt(0x00010000);
        })));
        return box("trak", concat(Arrays.asList(tkhd, edits, box("mdia", concat(Arrays.asList(mdhd, track.hdlr, minf))))));
    }

    private static byte[] identityMatrix() throws IOException {
        return bytes(out -> {
            out.writeInt(0x00010000); out.writeInt(0); out.writeInt(0);
            out.writeInt(0); out.writeInt(0x00010000); out.writeInt(0);
            out.writeInt(0); out.writeInt(0); out.writeInt(0x40000000);
        });
    }

    private interface Writer { void write(DataOutputStream out) throws IOException; }
    private static byte[] bytes(Writer writer) throws IOException {
        ByteArrayOutputStream buffer = new ByteArrayOutputStream();
        try (DataOutputStream out = new DataOutputStream(buffer)) { writer.write(out); }
        return buffer.toByteArray();
    }
    private static byte[] box(String type, byte[] payload) throws IOException {
        if (payload.length > Integer.MAX_VALUE - 8) throw invalid("metadata too large");
        return bytes(out -> { out.writeInt(payload.length + 8); out.writeInt(fourcc(type)); out.write(payload); });
    }
    private static byte[] concat(List<byte[]> arrays) throws IOException {
        return bytes(out -> { for (byte[] array : arrays) out.write(array); });
    }
    private static List<Box> children(byte[] data, int start) throws IOException {
        List<Box> boxes = new ArrayList<>();
        int position = start;
        while (position < data.length) {
            require(data, position, 8);
            long size = uint(data, position);
            String type = type(intAt(data, position + 4));
            int header = 8;
            if (size == 1) { size = longAt(data, position + 8); header = 16; }
            else if (size == 0) size = data.length - position;
            if (size < header || size > data.length - position) throw invalid("child box boundary");
            byte[] normalized = box(type, Arrays.copyOfRange(data, position + header, position + (int) size));
            boxes.add(new Box(type, normalized));
            position += (int) size;
        }
        return boxes;
    }
    private static Box required(List<Box> boxes, String type) throws IOException {
        Box found = optional(boxes, type);
        if (found == null) throw invalid("missing " + type);
        return found;
    }
    private static Box optional(List<Box> boxes, String type) throws IOException {
        Box result = null;
        for (Box box : boxes) if (box.type.equals(type)) {
            if (result != null) throw invalid("duplicate " + type);
            result = box;
        }
        return result;
    }
    private static int version(Box box) throws IOException {
        require(box.data, 8, 4);
        int version = box.data[8] & 255;
        if (version > 1) throw invalid("unsupported " + box.type + " version");
        return version;
    }
    private static int count(byte[] data, int offset, int stride) throws IOException {
        long value = uint(data, offset);
        if (value > Integer.MAX_VALUE || (stride != 0 && value > (data.length - offset - 4L) / stride)) throw invalid("table length");
        if (stride == 0 && value > MAX_MOOV / 8) throw invalid("sample count");
        return (int) value;
    }
    private static void require(byte[] data, int offset, int length) throws IOException {
        if (offset < 0 || length < 0 || offset > data.length - length) throw invalid("truncated box");
    }
    private static int intAt(byte[] data, int offset) throws IOException {
        require(data, offset, 4);
        return ByteBuffer.wrap(data, offset, 4).order(ByteOrder.BIG_ENDIAN).getInt();
    }
    private static long uint(byte[] data, int offset) throws IOException { return intAt(data, offset) & 0xffffffffL; }
    private static int ushort(byte[] data, int offset) throws IOException {
        require(data, offset, 2); return (data[offset] & 255) * 256 + (data[offset + 1] & 255);
    }
    private static long longAt(byte[] data, int offset) throws IOException {
        require(data, offset, 8); return ByteBuffer.wrap(data, offset, 8).order(ByteOrder.BIG_ENDIAN).getLong();
    }
    private static int fourcc(String text) { return ByteBuffer.wrap(text.getBytes(StandardCharsets.ISO_8859_1)).getInt(); }
    private static String type(int value) {
        return new String(new byte[]{(byte) (value >>> 24), (byte) (value >>> 16), (byte) (value >>> 8), (byte) value}, StandardCharsets.ISO_8859_1);
    }
    private static long scale(long value, long numerator, long denominator) throws IOException {
        try {
            return Math.multiplyExact(value, numerator) / denominator;
        } catch (ArithmeticException overflow) {
            BigInteger result = BigInteger.valueOf(value).multiply(BigInteger.valueOf(numerator)).divide(BigInteger.valueOf(denominator));
            if (result.bitLength() > 63) throw invalid("timestamp overflow");
            return result.longValue();
        }
    }
    private static long add(long left, long right) throws IOException {
        try { return Math.addExact(left, right); }
        catch (ArithmeticException overflow) { throw invalid("size/timestamp overflow"); }
    }
    private static IOException invalid(String reason) { return new IOException("Cannot losslessly join MP4: " + reason); }
    private static void check(BooleanSupplier cancelled) throws InterruptedIOException {
        if (cancelled.getAsBoolean() || Thread.currentThread().isInterrupted()) throw new InterruptedIOException("MP4 join cancelled");
    }
    private static final class Box {
        final String type; final byte[] data;
        Box(String type, byte[] data) { this.type = type; this.data = data; }
    }
    private static final class Movie {
        byte[] moov; long timescale, moovOffset; final List<long[]> media = new ArrayList<>();
    }
    private static final class InputTrack {
        String handler, codecFamily; byte[] hdlr, matrix, mediaHeader;
        long timescale, first; int language, width, height;
        long[] sizes, durations, composition;
        final List<byte[]> entries = new ArrayList<>();
        final List<Long> syncSamples = new ArrayList<>();
        final List<InputChunk> chunks = new ArrayList<>();
    }
    private static final class InputChunk {
        final long offset, length, samples; final int description;
        InputChunk(long offset, long length, long samples, int description) {
            this.offset = offset; this.length = length; this.samples = samples; this.description = description;
        }
    }
    private static final class Runs {
        final List<long[]> runs = new ArrayList<>();
        void extendLast(long gap) throws IOException {
            long[] last = runs.get(runs.size() - 1);
            long duration = MultiConfigMp4Joiner.add(last[1], gap);
            if (duration > 0xffffffffL) throw invalid("sample duration overflow");
            if (--last[0] == 0) runs.remove(runs.size() - 1);
            add(duration);
        }
        void add(long value) {
            long[] last = runs.isEmpty() ? null : runs.get(runs.size() - 1);
            if (last != null && last[1] == value && last[0] < 0xffffffffL) last[0]++;
            else runs.add(new long[]{1, value});
        }
        boolean matches(long[] values) {
            int sample = 0;
            for (long[] run : runs) {
                for (long i = 0; i < run[0]; i++) {
                    if (sample == values.length || values[sample++] != run[1]) return false;
                }
            }
            return sample == values.length;
        }
        byte[] box(String type, int flags) throws IOException {
            return MultiConfigMp4Joiner.box(type, bytes(out -> {
                out.writeInt(flags); out.writeInt(runs.size());
                for (long[] run : runs) { out.writeInt((int) run[0]); out.writeInt((int) run[1]); }
            }));
        }
    }
    private static final class Track {
        final String handler, codecFamily; final int id, language; final byte[] hdlr, matrix, mediaHeader;
        int width, height; long sampleCount, decodeDuration, presentationEnd, start, last;
        final List<byte[]> entries = new ArrayList<>();
        final List<Long> sizes = new ArrayList<>(), syncSamples = new ArrayList<>();
        final List<InputChunk> chunks = new ArrayList<>();
        final Runs stts = new Runs(), ctts = new Runs();
        Track(InputTrack source, int id) {
            handler = source.handler; codecFamily = source.codecFamily; this.id = id; language = source.language;
            hdlr = source.hdlr; matrix = source.matrix; mediaHeader = source.mediaHeader;
            width = source.width; height = source.height;
        }
    }
}
