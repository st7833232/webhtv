package webhtv.dex2class;

import com.android.tools.r8.D8;
import com.android.tools.r8.D8Command;
import com.android.tools.r8.JdkClassFileProvider;
import com.android.tools.r8.OutputMode;

import javax.tools.JavaCompiler;
import javax.tools.ToolProvider;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/** Builds the self-owned sample (src/test/resources/sample) as JVM classes and as a DEX JAR. */
final class SampleJar {
    static final String[] SOURCES = {"Spider", "Named", "DemoSpider", "Helper", "Unused"};
    static final String ASSET = "assets/hello.txt";
    static final String ASSET_TEXT = "你好 asset";

    final Path classes;
    final Path jar;

    private SampleJar(Path classes, Path jar) {
        this.classes = classes;
        this.jar = jar;
    }

    /** @param minApi 21 gives DEX 035 (V1_6 output), 26 gives DEX 038 (V1_8 output with frames). */
    static SampleJar build(Path work, int minApi) throws Exception {
        Path src = Files.createDirectories(work.resolve("src/sample"));
        List<String> args = new ArrayList<>();
        Path classes = Files.createDirectories(work.resolve("classes"));
        args.add("-d");
        args.add(classes.toString());
        args.add("--release");
        args.add("8");
        args.add("-encoding");
        args.add("UTF-8");
        for (String s : SOURCES) {
            Path p = src.resolve(s + ".java");
            try (InputStream in = SampleJar.class.getResourceAsStream("/sample/" + s + ".java")) {
                Files.copy(in, p);
            }
            args.add(p.toString());
        }
        JavaCompiler javac = ToolProvider.getSystemJavaCompiler();
        if (javac.run(null, null, null, args.toArray(new String[0])) != 0) throw new IllegalStateException("javac");
        Files.createDirectories(classes.resolve(ASSET).getParent());
        Files.write(classes.resolve(ASSET), ASSET_TEXT.getBytes(StandardCharsets.UTF_8));

        Path dexDir = Files.createDirectories(work.resolve("dex"));
        List<Path> classFiles;
        try (Stream<Path> s = Files.walk(classes)) {
            classFiles = s.filter(p -> p.toString().endsWith(".class")).collect(Collectors.toList());
        }
        // Test-only: the JDK provider stays open until the test JVM exits.
        D8.run(D8Command.builder()
                .addProgramFiles(classFiles)
                .addLibraryResourceProvider(JdkClassFileProvider.fromSystemJdk())
                .setMinApiLevel(minApi)
                .setOutput(dexDir, OutputMode.DexIndexed)
                .build());

        Path jar = work.resolve("sample.jar");
        try (OutputStream os = Files.newOutputStream(jar); ZipOutputStream zip = new ZipOutputStream(os)) {
            zip.putNextEntry(new ZipEntry("classes.dex"));
            zip.write(Files.readAllBytes(dexDir.resolve("classes.dex")));
            zip.putNextEntry(new ZipEntry(ASSET));
            zip.write(ASSET_TEXT.getBytes(StandardCharsets.UTF_8));
        }
        return new SampleJar(classes, jar);
    }

    static byte[] dexHeader(Path jar) throws IOException {
        try (java.util.zip.ZipFile z = new java.util.zip.ZipFile(jar.toFile());
             InputStream in = z.getInputStream(z.getEntry("classes.dex"))) {
            byte[] b = new byte[8];
            if (in.read(b) != 8) throw new IOException("short dex");
            return b;
        }
    }
}
