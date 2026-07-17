import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.LongSupplier;

final class DashboardJsonCache {
    @FunctionalInterface
    interface ThrowingSupplier<T> {
        T get() throws Exception;
    }

    private static final class CachedJson {
        private final String body;
        private final long expiresAt;
        private final long version;

        private CachedJson(String body, long expiresAt, long version) {
            this.body = body;
            this.expiresAt = expiresAt;
            this.version = version;
        }
    }

    private final Map<String, CachedJson> entries = new ConcurrentHashMap<>();
    private final Map<String, Object> locks = new ConcurrentHashMap<>();

    String getIfFresh(String cacheKey, long version, long now) {
        CachedJson cached = entries.get(cacheKey);
        if (cached != null && cached.expiresAt >= now && cached.version == version) {
            return cached.body;
        }
        return null;
    }

    String getIfPresent(String cacheKey, long version) {
        CachedJson cached = entries.get(cacheKey);
        if (cached != null && cached.version == version) {
            return cached.body;
        }
        return null;
    }

    String getCachedJson(
        String cacheKey,
        long ttlMs,
        LongSupplier versionSupplier,
        ThrowingSupplier<String> loader
    ) throws Exception {
        long now = System.currentTimeMillis();
        long version = versionSupplier != null ? versionSupplier.getAsLong() : 0L;
        String freshBody = getIfFresh(cacheKey, version, now);
        if (freshBody != null) {
            return freshBody;
        }

        Object lock = locks.computeIfAbsent(cacheKey, ignored -> new Object());
        synchronized (lock) {
            now = System.currentTimeMillis();
            version = versionSupplier != null ? versionSupplier.getAsLong() : 0L;
            freshBody = getIfFresh(cacheKey, version, now);
            if (freshBody != null) {
                return freshBody;
            }

            String body = loader.get();
            put(cacheKey, body, now + ttlMs, version);
            return body;
        }
    }

    void put(String cacheKey, String body, long expiresAt, long version) {
        entries.put(cacheKey, new CachedJson(body, expiresAt, version));
    }

    void invalidate(String... cacheKeys) {
        for (String cacheKey : cacheKeys) {
            invalidateEntry(cacheKey);
        }
    }

    void invalidatePrefix(String prefix) {
        List<String> keysToRemove = new ArrayList<>();
        for (String cacheKey : entries.keySet()) {
            if (cacheKey.startsWith(prefix)) {
                keysToRemove.add(cacheKey);
            }
        }
        for (String cacheKey : keysToRemove) {
            invalidateEntry(cacheKey);
        }
    }

    private void invalidateEntry(String cacheKey) {
        entries.remove(cacheKey);
        locks.remove(cacheKey);
    }
}
