# openjdk-ios-zero.patch

Taken unchanged from 影匣 Yingxia (jo32/tvbox-silicon, GPL-3.0-only),
`Runtime/AppleRuntime/patches/openjdk-apple-zero.patch` at
`7cdb62091f2d1ae20920b4aa9924f1ed365e2e89`. It patches OpenJDK (GPL-2.0 with the Classpath
Exception) at `openjdk/mobile` `c1ed06aaef34c8dccf71e236d1ffa20918a77cfb`.

What it does, all for Zero on iOS:

- the code cache is reserved without execute permission (`memoryReserver.cpp`) — Zero never
  generates machine code, and iOS refuses writable+executable memory;
- no `pthread_jit_write_protect_np` W^X switching (`macros.hpp`, `thread.inline.hpp`,
  `os_bsd_zero.cpp`);
- no process creation: `ProcessImpl` throws, `childproc*` compile to nothing, the launcher never
  re-execs, `os::fork_and_exec` is compiled out;
- no Mach exception-port replacement under Zero (`signals_posix.cpp`).
