package com.wanyue.cloud.modules.drive.share;

import org.springframework.stereotype.Component;
import org.springframework.web.servlet.mvc.method.annotation.SseEmitter;

import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;

@Component
public class ShareEventHub {
    private static final int MAX_CONNECTIONS_PER_USER = 5;
    private final Map<Long, List<SseEmitter>> emittersByUser = new ConcurrentHashMap<>();

    public SseEmitter subscribe(long userId) {
        SseEmitter emitter = new SseEmitter(30 * 60 * 1000L);
        List<SseEmitter> evicted = new java.util.ArrayList<>();
        emittersByUser.compute(userId, (k, existing) -> {
            List<SseEmitter> list = existing == null ? new CopyOnWriteArrayList<>() : existing;
            while (list.size() >= MAX_CONNECTIONS_PER_USER) {
                evicted.add(list.remove(0));
            }
            list.add(emitter);
            return list;
        });
        for (SseEmitter old : evicted) {
            try { old.complete(); } catch (Exception ignored) {}
        }
        Runnable cleanup = () -> removeEmitter(userId, emitter);
        emitter.onCompletion(cleanup);
        emitter.onTimeout(() -> {
            cleanup.run();
            try { emitter.complete(); } catch (Exception ignored) {}
        });
        emitter.onError(ex -> cleanup.run());
        try {
            emitter.send(SseEmitter.event().name("connected").data(Map.of("ok", true)));
        } catch (IOException | IllegalStateException e) {
            cleanup.run();
        }
        return emitter;
    }

    public void notifyAccessChanged(long userId, String reason, String resourceId) {
        var list = emittersByUser.get(userId);
        if (list == null || list.isEmpty()) return;
        var payload = Map.of("reason", reason, "resourceId", resourceId, "timestamp", System.currentTimeMillis());
        for (SseEmitter emitter : list) {
            try {
                emitter.send(SseEmitter.event().name("access-changed").data(payload));
            } catch (IOException | IllegalStateException e) {
                removeEmitter(userId, emitter);
            }
        }
    }

    public void closeUser(long userId) {
        var list = emittersByUser.remove(userId);
        if (list == null) return;
        for (SseEmitter emitter : list) {
            try { emitter.complete(); } catch (Exception ignored) {}
        }
    }

    private void removeEmitter(long userId, SseEmitter emitter) {
        emittersByUser.computeIfPresent(userId, (k, list) -> {
            list.remove(emitter);
            return list.isEmpty() ? null : list;
        });
    }
}
