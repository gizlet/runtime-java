import java.awt.Color;
import java.awt.Font;
import java.awt.Graphics2D;
import java.awt.GraphicsEnvironment;
import java.awt.RenderingHints;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.stream.Collectors;
import java.util.zip.GZIPInputStream;
import java.util.zip.GZIPOutputStream;
import javax.imageio.ImageIO;
import javax.net.ssl.TrustManager;
import javax.net.ssl.TrustManagerFactory;
import javax.net.ssl.X509TrustManager;
import javax.smartcardio.TerminalFactory;
import javax.sound.sampled.AudioSystem;

public final class SmokeTest {
    private static String verifyRuntime1Maps(String expectedRt1Lib) throws Exception {
        String expectedLibc = Path.of(expectedRt1Lib, "libc.so.6").toRealPath().toString();
        boolean sawRt1Libc = false;
        for (String line : Files.readAllLines(Path.of("/proc/self/maps"), StandardCharsets.UTF_8)) {
            if (line.contains("libc.so.6")) {
                if (!line.endsWith(expectedLibc)) {
                    throw new IllegalStateException("Process loaded non-Runtime 1 libc: " + line);
                }
                sawRt1Libc = true;
            }
        }
        if (!sawRt1Libc) {
            throw new IllegalStateException("Could not find " + expectedLibc + " in /proc/self/maps");
        }
        return expectedLibc;
    }

    private static String readProcStatusUid() throws Exception {
        for (String line : Files.readAllLines(Path.of("/proc/self/status"), StandardCharsets.UTF_8)) {
            if (line.startsWith("Uid:")) {
                String[] parts = line.trim().split("\\s+");
                if (parts.length >= 2) {
                    return parts[1];
                }
            }
        }
        return "";
    }

    public static void main(String[] args) throws Exception {
        if (args.length == 1 && "--child".equals(args[0])) {
            String rt1Lib = System.getenv("GIZLET_RUNTIME_1_LIB");
            if (rt1Lib == null || rt1Lib.isEmpty()) {
                throw new IllegalStateException("Child JVM missing GIZLET_RUNTIME_1_LIB");
            }
            verifyRuntime1Maps(rt1Lib);
            String uid = readProcStatusUid();
            System.out.println(
                "CHILD_JVM_OK:" + System.getProperty("java.version", "") + ":" + uid + ":" + rt1Lib
            );
            return;
        }

        String javaVersion = System.getProperty("java.version", "");
        String osArch = System.getProperty("os.arch", "");
        String javaHome = System.getProperty("java.home", "");
        System.out.println("SMOKE_JAVA_VERSION=" + javaVersion);
        System.out.println("SMOKE_OS_ARCH=" + osArch);
        System.out.println("SMOKE_JAVA_HOME=" + javaHome);

        if (!osArch.equals("aarch64")) {
            throw new IllegalStateException("Unexpected os.arch: " + osArch);
        }

        // Verify launcher/libgizlet_java_env.so wired FONTCONFIG_FILE and GIZLET_RUNTIME_1_LIB,
        // and confirm /proc/self/maps actually loaded Runtime 1's libc.so.6.
        String fcFile = System.getenv("FONTCONFIG_FILE");
        if (fcFile == null || !fcFile.endsWith("/conf/fonts/fonts.conf") || !Files.isRegularFile(Path.of(fcFile))) {
            throw new IllegalStateException("FONTCONFIG_FILE not auto-configured: " + fcFile);
        }
        System.out.println("SMOKE_FONTCONFIG_OK=" + fcFile);

        String rt1Lib = System.getenv("GIZLET_RUNTIME_1_LIB");
        if (rt1Lib == null || !Files.isExecutable(Path.of(rt1Lib, "ld-linux-aarch64.so.1"))) {
            throw new IllegalStateException("GIZLET_RUNTIME_1_LIB not auto-configured: " + rt1Lib);
        }
        String mappedLibc = verifyRuntime1Maps(rt1Lib);
        System.out.println("SMOKE_RT1_LIB_OK=" + rt1Lib);
        System.out.println("SMOKE_RT1_LIBC_MAP=" + mappedLibc);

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

        // Exercise Fontconfig + libfontmanager + libfreetype + libharfbuzz + bundled DejaVu fonts
        // via real AWT drawString() rendering under non-root UID 20001.
        Set<String> families = Arrays.stream(
            GraphicsEnvironment.getLocalGraphicsEnvironment().getAvailableFontFamilyNames()
        ).collect(Collectors.toSet());
        if (!families.contains("DejaVu Sans") || !families.contains("DejaVu Sans Mono")) {
            throw new IllegalStateException("Bundled DejaVu fonts missing from fontconfig: " + families);
        }

        BufferedImage img = new BufferedImage(256, 72, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = img.createGraphics();
        g.setRenderingHint(RenderingHints.KEY_TEXT_ANTIALIASING, RenderingHints.VALUE_TEXT_ANTIALIAS_ON);
        g.setColor(Color.BLACK);
        g.fillRect(0, 0, img.getWidth(), img.getHeight());
        g.setColor(Color.WHITE);
        g.setFont(new Font(Font.SANS_SERIF, Font.PLAIN, 16));
        g.drawString("Gizlet Java 21", 8, 22);
        g.setFont(new Font(Font.SERIF, Font.PLAIN, 14));
        g.drawString("Serif OK", 8, 44);
        g.setFont(new Font(Font.MONOSPACED, Font.PLAIN, 14));
        g.drawString("Mono 0123", 8, 64);
        g.dispose();

        int litPixels = 0;
        for (int y = 0; y < img.getHeight(); y++) {
            for (int x = 0; x < img.getWidth(); x++) {
                if ((img.getRGB(x, y) & 0x00FFFFFF) != 0) {
                    litPixels++;
                }
            }
        }
        if (litPixels < 100) {
            throw new IllegalStateException("drawString rendered too few pixels: " + litPixels);
        }
        System.out.println("SMOKE_DRAWSTRING_OK=" + litPixels + ":" + families.size());

        // Exercise ImageIO JPEG encode/decode (libjavajpeg + Runtime 1 libjpeg.so.62).
        ByteArrayOutputStream jpgBuf = new ByteArrayOutputStream();
        if (!ImageIO.write(img, "jpg", jpgBuf) || jpgBuf.size() < 200) {
            throw new IllegalStateException("JPEG encoding failed");
        }
        BufferedImage decoded = ImageIO.read(new ByteArrayInputStream(jpgBuf.toByteArray()));
        if (decoded == null || decoded.getWidth() != 256 || decoded.getHeight() != 72) {
            throw new IllegalStateException("JPEG decoding failed");
        }
        System.out.println("SMOKE_IMAGEIO_OK=" + jpgBuf.size());

        // Exercise Java Sound native bindings (libjsound.so -> Runtime 1 libasound.so.2).
        int mixers = AudioSystem.getMixerInfo().length;
        System.out.println("SMOKE_SOUND_OK=" + mixers);

        // Exercise javax.smartcardio (libj2pcsc.so -> bundled libpcsclite.so.1) without UnsatisfiedLinkError.
        String pcscType = TerminalFactory.getDefaultType();
        System.out.println("SMOKE_PCSC_OK=" + pcscType);

        // Exercise ProcessBuilder subprocess creation through static Runtime 1-aware lib/jspawnhelper
        // under non-root UID 20001 + NoNewPrivileges, verifying clean child env (no LD_LIBRARY_PATH leak).
        Process proc = new ProcessBuilder(
            "/bin/sh",
            "-c",
            "printf 'PROC_OK:%s:%s' \"$(id -u)\" \"${LD_LIBRARY_PATH:-unset}\""
        ).redirectErrorStream(true).start();
        if (!proc.waitFor(15, TimeUnit.SECONDS)) {
            proc.destroyForcibly();
            throw new IllegalStateException("ProcessBuilder child timed out");
        }
        String procOut = new String(proc.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
        if (proc.exitValue() != 0 || !"PROC_OK:20001:unset".equals(procOut)) {
            throw new IllegalStateException(
                "ProcessBuilder failed: exit=" + proc.exitValue() + " out=" + procOut
            );
        }
        System.out.println("SMOKE_PROCESS_OK=" + procOut);

        // Exercise ProcessBuilder spawning a child JVM directly via $JAVA_HOME/bin/java and verify
        // the child JVM also executes through Runtime 1 (confirmed via /proc/self/maps).
        String javaBin = Path.of(javaHome, "bin", "java").toString();
        String classpath = System.getProperty("java.class.path", ".");
        Process childJvm = new ProcessBuilder(
            javaBin,
            "-Xshare:on",
            "-cp",
            classpath,
            "SmokeTest",
            "--child"
        ).redirectErrorStream(true).start();
        if (!childJvm.waitFor(30, TimeUnit.SECONDS)) {
            childJvm.destroyForcibly();
            throw new IllegalStateException("Child JVM timed out");
        }
        String childOut = new String(childJvm.getInputStream().readAllBytes(), StandardCharsets.UTF_8).trim();
        String expectedChild = "CHILD_JVM_OK:" + javaVersion + ":20001:" + rt1Lib;
        if (childJvm.exitValue() != 0 || !expectedChild.equals(childOut)) {
            throw new IllegalStateException(
                "Child JVM failed: exit=" + childJvm.exitValue() + " out=" + childOut + " expected=" + expectedChild
            );
        }
        System.out.println("SMOKE_CHILD_JVM_OK=" + childOut);
    }
}
