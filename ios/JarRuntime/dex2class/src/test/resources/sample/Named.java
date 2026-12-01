package sample;

/** Interface with a default method: kept as-is in DEX 037+, desugared for older min-api. */
public interface Named {
    default String name() {
        return "demo-" + getClass().getSimpleName();
    }
}
