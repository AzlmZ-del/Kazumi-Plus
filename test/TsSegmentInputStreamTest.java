package com.example.kazumi;

import java.io.*;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.zip.CRC32;
import javax.crypto.*;
import javax.crypto.spec.*;

/** Standalone production-stream regression; no Android runtime or network required. */
public final class TsSegmentInputStreamTest {
    private static int checks;
    private static byte[] packets(int count) {
        byte[] result = new byte[count * 188];
        for (int i = 0; i < count; i++) {
            Arrays.fill(result, i * 188, (i + 1) * 188, (byte) (i + 1));
            result[i * 188] = 0x47;
            result[i * 188 + 1] = 0;
            result[i * 188 + 2] = 0x20;
            result[i * 188 + 3] = (byte) (0x10 | (i & 15));
        }
        return result;
    }
    private static byte[] join(byte[] a, byte[] b) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream(); out.write(a); out.write(b); return out.toByteArray();
    }
    private static void chunk(DataOutputStream out, String name, byte[] data) throws IOException {
        byte[] type = name.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        out.writeInt(data.length); out.write(type); out.write(data);
        CRC32 crc = new CRC32(); crc.update(type); crc.update(data); out.writeInt((int) crc.getValue());
    }
    private static byte[] png() throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(bytes);
        out.write(new byte[]{(byte)137,80,78,71,13,10,26,10});
        chunk(out, "IHDR", new byte[]{0,0,0,1,0,0,0,1,8,6,0,0,0});
        // Deliberate TS-looking bytes inside a PNG chunk must not become the payload.
        chunk(out, "IDAT", packets(6)); chunk(out, "IEND", new byte[0]);
        return bytes.toByteArray();
    }
    private static byte[] read(InputStream source) throws IOException {
        try (InputStream stream = TsSegmentInputStream.open(source, () -> false)) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[257]; int n;
            if (stream.read(buffer, 0, 0) != 0) throw new AssertionError("zero length");
            while ((n = stream.read(buffer, 0, buffer.length)) >= 0) out.write(buffer, 0, n);
            return out.toByteArray();
        }
    }
    private static void good(String name, byte[] input, byte[] expected) throws Exception {
        if (!Arrays.equals(read(new ByteArrayInputStream(input)), expected)) throw new AssertionError(name);
        checks++; System.out.println("PASS " + name);
    }
    private static void bad(String name, byte[] input) throws Exception {
        try { read(new ByteArrayInputStream(input)); throw new AssertionError(name); }
        catch (IOException expected) { checks++; System.out.println("PASS reject " + name); }
    }
    private static byte[] crypt(byte[] data, int mode) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
        cipher.init(mode, new SecretKeySpec(new byte[16], "AES"), new IvParameterSpec(new byte[16]));
        return cipher.doFinal(data);
    }
    public static void main(String[] args) throws Exception {
        byte[] ts = packets(20), wrapper = png();
        good("ordinary TS byte identity", ts, ts);
        good("single complete packet", packets(1), packets(1));
        good("PNG then TS at structural IEND", join(wrapper, ts), ts);
        good("per-segment wrappers", join(read(new ByteArrayInputStream(join(wrapper, ts))),
                read(new ByteArrayInputStream(join(wrapper, ts)))), join(ts, ts));
        byte[] adapted = ts.clone(); adapted[3] = 0x30; adapted[4] = 0;
        good("valid adaptation with payload", adapted, adapted);
        byte[] adaptationOnly = packets(1); adaptationOnly[3] = 0x20; adaptationOnly[4] = (byte)183;
        good("adaptation only packet", adaptationOnly, adaptationOnly);
        for (byte[] plain : new byte[][]{ts, join(wrapper, ts)}) {
            byte[] encrypted = crypt(plain, Cipher.ENCRYPT_MODE);
            Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
            cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(new byte[16], "AES"), new IvParameterSpec(new byte[16]));
            if (!Arrays.equals(read(new CipherInputStream(new ByteArrayInputStream(encrypted), cipher)), ts)) throw new AssertionError("AES identity");
            checks++; System.out.println("PASS AES before TS normalization");
        }
        bad("empty", new byte[0]); bad("HTML", "<html>error</html>".getBytes());
        bad("arbitrary prefix", join(new byte[]{1,2,3}, ts));
        bad("PNG without TS", wrapper); bad("partial signature", Arrays.copyOf(wrapper, 7));
        byte[] invalidCrc = join(wrapper, ts); invalidCrc[29] ^= 1; bad("PNG checksum", invalidCrc);
        bad("truncated PNG", Arrays.copyOf(wrapper, wrapper.length - 2));
        byte[] oversized = wrapper.clone(); oversized[8] = 0x7f; bad("oversized PNG chunk", oversized);
        bad("truncated TS", Arrays.copyOf(ts, ts.length - 1));
        bad("trailing junk", join(ts, new byte[]{1}));
        byte[] corrupt = ts.clone(); corrupt[12 * 188] = 0; bad("late synchronization loss", corrupt);
        corrupt = ts.clone(); corrupt[1] = (byte)0x80; bad("transport error indicator", corrupt);
        corrupt = ts.clone(); corrupt[3] = 0; bad("reserved adaptation control", corrupt);
        corrupt = ts.clone(); corrupt[3] = (byte)0x90; bad("unhandled TS scrambling", corrupt);
        corrupt = ts.clone(); corrupt[3] = 0x30; corrupt[4] = (byte)183; bad("adaptation overflow", corrupt);
        corrupt = ts.clone(); corrupt[3] = 0x20; corrupt[4] = 0; bad("short adaptation only", corrupt);
        AtomicInteger reads = new AtomicInteger();
        try (InputStream stream = TsSegmentInputStream.open(new ByteArrayInputStream(ts), () -> reads.incrementAndGet() > 5)) {
            while (stream.read() >= 0) {}
            throw new AssertionError("cancel");
        } catch (InterruptedIOException expected) { checks++; System.out.println("PASS cancellation"); }
        final boolean[] closed = {false};
        InputStream invalid = new ByteArrayInputStream(new byte[]{1}) { public void close() { closed[0] = true; } };
        try { TsSegmentInputStream.open(invalid, () -> false); throw new AssertionError("invalid"); } catch (IOException expected) {}
        if (!closed[0]) throw new AssertionError("error close");
        checks++; System.out.println("PASS initialization failure closes source");
        byte[] encrypted = crypt(ts, Cipher.ENCRYPT_MODE); encrypted[encrypted.length - 1] ^= 1;
        Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
        cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(new byte[16], "AES"), new IvParameterSpec(new byte[16]));
        try { read(new CipherInputStream(new ByteArrayInputStream(encrypted), cipher)); throw new AssertionError("padding"); }
        catch (IOException expected) { checks++; System.out.println("PASS invalid AES padding"); }
        if (args.length == 2) {
            byte[] input = Files.readAllBytes(Paths.get(args[0]));
            byte[] expected = Files.readAllBytes(Paths.get(args[1]));
            good("captured source segment", input, expected);
        }
        System.out.println("PASS total=" + checks);
    }
}
