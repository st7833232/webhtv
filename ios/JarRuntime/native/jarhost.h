// W-338: C bridge between the app and the embedded JVM (OpenJDK Zero, statically linked).
// Every function is called from the app's single JVM worker thread.
#ifndef WEBHTV_JARHOST_H
#define WEBHTV_JARHOST_H

/// Answers one HTTP request from Java: JSON in, malloc'd JSON out (the bridge frees it).
typedef char *(*webhtv_jvm_http_fn)(const char *request);

void webhtv_jvm_set_http(webhtv_jvm_http_fn fn);

/// Starts the JVM once. `javaHome` holds lib/modules; `classPath` is ':'-separated.
/// Returns 0 on success, otherwise writes a malloc'd reason to *error.
int webhtv_jvm_start(const char *javaHome, const char *classPath, const char *tmpDir, long heapMegabytes, char **error);

/// webhtv.jarhost.Host.request(json). Returns malloc'd JSON; caller frees with free().
char *webhtv_jvm_request(const char *json);

#endif
