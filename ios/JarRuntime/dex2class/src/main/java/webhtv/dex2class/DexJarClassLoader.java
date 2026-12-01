package webhtv.dex2class;

import java.io.IOException;
import java.net.URL;
import java.util.zip.ZipFile;

/**
 * Loads the classes of one DEX JAR through a {@link DexClassStore}. Parent first, like Android's
 * DexClassLoader under FongMi: classes the compat layer provides (Spider, android.*) win over copies
 * bundled in the JAR. Use one loader per JAR so sites never share static state.
 */
public final class DexJarClassLoader extends ClassLoader {

    private final DexClassStore store;

    public DexJarClassLoader(DexClassStore store, ClassLoader parent) {
        super(parent);
        this.store = store;
    }

    public DexClassStore store() {
        return store;
    }

    @Override
    protected Class<?> findClass(String name) throws ClassNotFoundException {
        byte[] b;
        try {
            b = store.classBytes(name);
        } catch (IOException | RuntimeException e) {
            throw new ClassNotFoundException(name, e);
        }
        if (b == null) throw new ClassNotFoundException(name);
        return defineClass(name, b, 0, b.length);
    }

    /** Non-class entries of the JAR (assets some spiders read with getResourceAsStream). */
    @Override
    protected URL findResource(String name) {
        try (ZipFile zip = new ZipFile(store.jar().toFile())) {
            if (zip.getEntry(name) == null) return null;
            return new URL("jar:" + store.jar().toUri() + "!/" + name);
        } catch (IOException e) {
            return null;
        }
    }
}
