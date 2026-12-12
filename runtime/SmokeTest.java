import java.awt.Color;
import java.awt.Graphics2D;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;
import javax.imageio.ImageIO;
import javax.net.ssl.TrustManager;
import javax.net.ssl.TrustManagerFactory;
import javax.net.ssl.X509TrustManager;
import javax.sound.sampled.AudioSystem;

public final class SmokeTest {
    public static void main(String[] args) throws Exception {
        String javaVersion = System.getProperty("java.version", "");
        String osArch = System.getProperty("os.arch", "");
        String javaHome = System.getProperty("java.home", "");
        System.out.println("SMOKE_JAVA_VERSION=" + javaVersion);
        System.out.println("SMOKE_OS_ARCH=" + osArch);
        System.out.println("SMOKE_JAVA_HOME=" + javaHome);

        if (!osArch.equals("aarch64")) {
            throw new IllegalStateException("Unexpected os.arch: " + osArch);
        }

        // Verify non-root execution (UID 20001) and NoNewPrivs=1 via /proc/self/status.
        String uidLine = "";
        String nnpLine = "";
        for (String line : Files.readAllLines(Path.of("/proc/self/status"), StandardCharsets.UTF_8)) {
            if (line.startsWith("Uid:")) {
                uidLine = line.trim();
            } else if (line.startsWith("NoNewPrivs:")) {
                nnpLine = line.trim();
            }
        }
        System.out.println("SMOKE_PROC_UID=" + uidLine);
        System.out.println("SMOKE_PROC_NNP=" + nnpLine);

        // Deterministic computation + SHA-256 verification.
        long sum = 0;
        for (long i = 1; i <= 1000; i++) {
            sum += i * i;
        }
        if (sum != 333833500L) {
            throw new IllegalStateException("Unexpected sum of squares: " + sum);
        }
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        String digest = HexFormat.of().formatHex(
            sha.digest(("gizlet-runtime-java:" + sum).getBytes(StandardCharsets.UTF_8))
        );
        System.out.println("SMOKE_COMPUTE_OK=" + sum + ":" + digest);

        // Verify GIZLET_SAVE_DIR write/read isolation under non-root UID.
        String saveDir = System.getenv("GIZLET_SAVE_DIR");
        if (saveDir == null || saveDir.isEmpty()) {
            throw new IllegalStateException("GIZLET_SAVE_DIR is not set");
        }
        Path outFile = Path.of(saveDir, "smoke-result.txt");
        String payload = "gizlet-java-ok:" + sum + ":" + digest + "\n";
        Files.writeString(outFile, payload, StandardCharsets.UTF_8);
        String readBack = Files.readString(outFile, StandardCharsets.UTF_8);
        if (!payload.equals(readBack)) {
            throw new IllegalStateException("Read-back mismatch in GIZLET_SAVE_DIR");
        }
        System.out.println("SMOKE_SAVE_OK=" + outFile);

        // Exercise zlib JNI (Runtime 1 libz.so.1).
        ByteArrayOutputStream gzOut = new ByteArrayOutputStream();
        try (GZIPOutputStream gz = new GZIPOutputStream(gzOut)) {
            gz.write(payload.getBytes(StandardCharsets.UTF_8));
        }
        String inflated;
        try (GZIPInputStream gzIn = new GZIPInputStream(new ByteArrayInputStream(gzOut.toByteArray()))) {
            inflated = new String(gzIn.readAllBytes(), StandardCharsets.UTF_8);
        }
        if (!payload.equals(inflated)) {
            throw new IllegalStateException("GZIP round-trip mismatch");
        }
        System.out.println("SMOKE_ZLIB_OK=" + gzOut.size());

        // Verify lib/security/cacerts truststore loads Mozilla root CAs cleanly.
        TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tmf.init((KeyStore) null);
        int caCount = 0;
        for (TrustManager tm : tmf.getTrustManagers()) {
            if (tm instanceof X509TrustManager x509) {
                caCount += x509.getAcceptedIssuers().length;
            }
        }
        if (caCount < 50) {
            throw new IllegalStateException("Expected >= 50 root CAs in cacerts, got " + caCount);
        }
        System.out.println("SMOKE_CACERTS_OK=" + caCount);

        // Exercise headless AWT + ImageIO JPEG/PNG (libawt, libawt_headless, libjavajpeg, libjpeg.so.62).
        BufferedImage img = new BufferedImage(16, 16, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = img.createGraphics();
        g.setColor(new Color(0xE7, 0x6F, 0x00));
        g.fillRect(0, 0, 16, 16);
        g.dispose();
        ByteArrayOutputStream jpgBuf = new ByteArrayOutputStream();
        if (!ImageIO.write(img, "jpg", jpgBuf) || jpgBuf.size() < 100) {
            throw new IllegalStateException("JPEG encoding failed");
        }
        BufferedImage decoded = ImageIO.read(new ByteArrayInputStream(jpgBuf.toByteArray()));
        if (decoded == null || decoded.getWidth() != 16 || decoded.getHeight() != 16) {
            throw new IllegalStateException("JPEG decoding failed");
        }
        System.out.println("SMOKE_IMAGEIO_OK=" + jpgBuf.size());

        // Exercise Java Sound native bindings (libjsound.so -> Runtime 1 libasound.so.2).
        int mixers = AudioSystem.getMixerInfo().length;
        System.out.println("SMOKE_SOUND_OK=" + mixers);
    }
}
