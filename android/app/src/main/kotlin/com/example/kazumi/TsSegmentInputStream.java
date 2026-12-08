package com.example.kazumi;

import java.io.BufferedInputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.util.Arrays;
import java.util.function.BooleanSupplier;
import java.util.zip.CRC32;

/** Validates decrypted TS packets and removes a structurally verified PNG wrapper. */
final class TsSegmentInputStream extends InputStream {
    private static final int PACKET_SIZE = 188;
    private static final int MAX_PNG_BYTES = 4 * 1024 * 1024;
    private static final byte[] PNG_SIGNATURE = {(byte) 137, 80, 78, 71, 13, 10, 26, 10};
    private final InputStream source;
    private final BooleanSupplier cancelled;
    private final byte[] packet = new byte[PACKET_SIZE];
    private int position = PACKET_SIZE;
    private boolean ended;
    private boolean closed;
    private long packetCount;

    static InputStream open(InputStream decrypted, BooleanSupplier cancelled) throws IOException {
        TsSegmentInputStream stream = new TsSegmentInputStream(decrypted, cancelled);
        try {
            stream.initialize();
            return stream;
        } catch (IOException | RuntimeException error) {
            try { stream.close(); } catch (IOException closeError) { error.addSuppressed(closeError); }
            throw error;
        }
    }

    private TsSegmentInputStream(InputStream source, BooleanSupplier cancelled) {
        this.source = new BufferedInputStream(source, 128 * 1024);
        this.cancelled = cancelled;
    }

    private void check() throws IOException {
        if (closed) throw new IOException("切片读取流已关闭");
        if (cancelled.getAsBoolean() || Thread.currentThread().isInterrupted()) {
            throw new InterruptedIOException("转换已取消");
        }
    }

    private int readFully(byte[] buffer, int length) throws IOException {
        int total = 0;
        while (total < length) {
            check();
            int count = source.read(buffer, total, length - total);
            if (count < 0) break;
            if (count == 0) throw new IOException("切片读取未取得进展");
            total += count;
        }
        return total;
    }

    private void initialize() throws IOException {
        check();
        source.mark(PNG_SIGNATURE.length);
        byte[] signature = new byte[PNG_SIGNATURE.length];
        int count = readFully(signature, signature.length);
        source.reset();
        if (count == PNG_SIGNATURE.length && Arrays.equals(signature, PNG_SIGNATURE)) {
            skipPng();
        }
        if (!nextPacket()) throw new EOFException("切片没有 MPEG-TS 数据");
    }

    private static long uint32(byte[] data, int offset) {
        return ((long) (data[offset] & 255) << 24) | ((long) (data[offset + 1] & 255) << 16)
                | ((long) (data[offset + 2] & 255) << 8) | (data[offset + 3] & 255);
    }

    private void skipPng() throws IOException {
        byte[] header = new byte[8];
        if (readFully(header, 8) != 8) throw new EOFException("PNG 包装头被截断");
        long used = 8;
        boolean first = true, image = false;
        byte[] buffer = new byte[8192];
        byte[] checksum = new byte[4];
        while (true) {
            if (readFully(header, 8) != 8) throw new EOFException("PNG 包装缺少完整块或 IEND");
            long length = uint32(header, 0);
            used += 12 + length;
            if (used > MAX_PNG_BYTES) throw new IOException("PNG 包装超过4MiB安全上限");
            String type = new String(header, 4, 4, java.nio.charset.StandardCharsets.US_ASCII);
            for (int i = 4; i < 8; i++) {
                int c = header[i] & 255;
                if (!(c >= 'A' && c <= 'Z') && !(c >= 'a' && c <= 'z')) {
                    throw new IOException("PNG 包装块类型无效");
                }
            }
            if (first && (!type.equals("IHDR") || length != 13)) throw new IOException("PNG 包装缺少 IHDR");
            if (!first && type.equals("IHDR")) throw new IOException("PNG 包装包含重复 IHDR");
            if (type.equals("IEND") && (length != 0 || !image)) throw new IOException("PNG 包装 IEND 无效");
            CRC32 crc = new CRC32();
            crc.update(header, 4, 4);
            long remaining = length;
            while (remaining > 0) {
                int size = (int) Math.min(buffer.length, remaining);
                if (readFully(buffer, size) != size) throw new EOFException("PNG 包装块被截断");
                crc.update(buffer, 0, size);
                remaining -= size;
            }
            if (readFully(checksum, 4) != 4) throw new EOFException("PNG 包装校验值被截断");
            if (crc.getValue() != uint32(checksum, 0)) throw new IOException("PNG 包装 CRC 校验失败");
            if (type.equals("IDAT") && length > 0) image = true;
            if (type.equals("IEND")) return;
            first = false;
        }
    }

    private boolean nextPacket() throws IOException {
        if (ended) return false;
        int size = readFully(packet, PACKET_SIZE);
        if (size == 0) { ended = true; return false; }
        if (size != PACKET_SIZE) throw new EOFException("MPEG-TS 切片末尾包被截断");
        int control = (packet[3] >>> 4) & 3;
        if ((packet[0] & 255) != 0x47 || (packet[1] & 0x80) != 0 || control == 0) {
            throw new IOException("MPEG-TS 包同步或头部无效，包序号 " + packetCount);
        }
        if ((packet[3] & 0xc0) != 0) throw new IOException("MPEG-TS 包仍有未处理的加密");
        if ((control & 2) != 0) {
            int length = packet[4] & 255;
            if ((control == 2 && length != 183) || (control == 3 && length > 182)) {
                throw new IOException("MPEG-TS 自适应字段长度无效");
            }
        }
        packetCount++;
        position = 0;
        return true;
    }

    @Override public int read() throws IOException {
        check();
        if (position == PACKET_SIZE && !nextPacket()) return -1;
        return packet[position++] & 255;
    }

    @Override public int read(byte[] data, int offset, int length) throws IOException {
        if (offset < 0 || length < 0 || offset > data.length - length) throw new IndexOutOfBoundsException();
        check();
        if (length == 0) return 0;
        if (position == PACKET_SIZE && !nextPacket()) return -1;
        int count = Math.min(length, PACKET_SIZE - position);
        System.arraycopy(packet, position, data, offset, count);
        position += count;
        return count;
    }

    @Override public void close() throws IOException {
        if (!closed) { closed = true; source.close(); }
    }
}
