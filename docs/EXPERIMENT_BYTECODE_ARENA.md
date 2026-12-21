# Experiment: compact bytecode/IR, disk arena and Platform seam

Branch `exp/bytecode-arena`, forked from Ink Browser `44df428`. This is a
measured prototype, not an integrated app rewrite. Everything targets the
current firmware only: **XTOS Licorice 26121904 (API 2.43)** documented in
`docs/HOST.md`. There are no legacy firmware branches (`ctx.data`,
`longtask`, `watchdog`, capability probing for absent APIs, etc.). Host calls
are still pcall-guarded and have runtime failure fallbacks.

## Recommendation

- **Adopt the compact IR + disk arena for cold storage, caches, checkpoints and
  streaming transfer; keep the existing flat-table JS VM for hot execution.**
  A packed JS bytecode stream is 3.95 bytes/instruction and stores the 19-script
  fixture corpus (37,965 instructions) in 150 KB instead of 1.85 MB of Lua
  tables (9.1% of table heap by host `lua_gc`). Re-decoding the packed bytes to
  tables is cheap enough to avoid source compilation on reloads, but a tiny
  direct Lua bytecode interpreter over packed bytes is **1.3–2.0x slower** than
  the current table VM. Direct packed execution only makes sense if a native
  host helper can run the bytecode loop, and that is impossible without a
  firmware native-extension/loader API.
- **A 64 KB chunk size is the practical minimum for streaming.** In QEMU
  (guest `icount` ms), reading 512 KB in 64 KB reads took 55 ms / 8 host calls
  vs 182 ms / 128 calls at 4 KB (**3.3x faster, 16x fewer calls**). Appends at
  64 KB were 59 ms vs 217 ms at 4 KB. Rewriting a growing 32 KB-step file
  wrote 2.25x the bytes and took 1.87x the time of the equivalent append
  stream. Package DATA reads were ~1.4x faster than SD reads at 4 KB and about
  the same for 64–128 KB calls; they are fine for immutable packaged assets,
  not a replacement for an appendable disk arena.
- **Use the disk arena for layout checkpoints/page models, compiled-script
  caches and other bounded append/checkpoint data, not for the live viewport.**
  The host's storage hierarchy is RAM/table (fast, heap-limited) > package DATA
  (read-only, whole-file read, small-file advantage) > SD `ctx.files` (~8–10
  MB/s in the emulator at 64 KB chunks, fixed ~1–2 ms/call overhead at 4–8 KB).
  The arena gives stable handles, append, delete tombstones, truncate and
  compaction, but each live byte still has to be decoded into Lua tables for
  the current hot paths.
- **Keep the Platform seam thin and current-firmware-only.** Removing
  feature-detection/legacy fallbacks cut the seam's stripped Lua 5.5/32
  bytecode from 5,054 B to 3,844 B (-23.9%), made 20k `Platform.new` calls
  19.6x faster (99.4 ms -> 5.1 ms), and reduced `package_read`/`json` call
  overhead by ~1.38x/~1.12x. Runtime pcall fallbacks remain where the native
  call can fail; legacy `ctx.data`/`longtask`/`watchdog` paths were removed.
- **Do not build a C compiler/libc or a C VM on this host.** The package code
  section is source-only, binary Lua chunks are rejected, and there is no
  FFI/Wasm/C execution API. A small build-time declarative UI/IR compiler that
  emits Lua source or packed DATA is worth considering only for static assets;
  it cannot run general web scripts (which arrive at runtime) and does not
  replace the lexer/compiler/VM hot paths without firmware support.

## Prototype files

| file | role |
|---|---|
| `src/js/bytecode_io.lua` | little-endian cursor, varint/svarint, compact numbers, chunked reader (64 KB read cap) |
| `src/js/bytecode.lua` | `IBC1` packed function-tree codec for the real JS compiler chunks (encode/decode/lossless round-trip) |
| `src/js/bytecode_meta.lua` | metadata-only parser for the direct bytecode interpreter (no code table materialization) |
| `src/js/bytecode_vm.lua` | tiny resumable interpreter for the arithmetic/control/call subset, runs directly from packed bytes at a byte-offset `pc` |
| `src/js/bytecode_store.lua` | sha256-verified `IBS1` blob container, native base64/raw, pure-Lua base64 runtime fallback |
| `src/platform.lua` | minimal current-firmware seam over verified `ctx.*` native helpers, pcall-guarded |
| `src/arena.lua`, `src/arena/chunks.lua` | chunked disk byte store + framed record arena with stable handles, tombstones, truncate, scan, compaction |

Format details: 4-byte magic, recursive function records (flags, name,
params/vars/imports, optional rest/length, typed constants including nested
functions and regex), varint-indexed operands, compact integer/double numbers,
and fixed-width little-endian byte-offset jump targets so the packed stream is
self-describing and resumable at any instruction boundary. A chunked reader
decodes with 256-byte reads in tests and is independent of chunk size.

## Host measurements

Shared Linux host (other sessions were also running), Lua 5.5.1 64-bit and
Lua 5.5.1 `LUA_32BITS`. Timing uses `os.clock()` and is noisy on this shared
host; ratios and order of magnitude are the useful results. Heap is reported
from the real host-stub harness `host.lua_gc()` (Lua 5.4 via lupa), because
standalone Lua 5.5's `collectgarbage('count')` undercounts large strings created
by `table.concat`/`string.rep` (e.g. 150,032 B of packed strings counted as
~5 KB/3.7 KB on lua55/lua32; device `ctx.gc:count()` is also documented as
opaque in `HOST.md`). Table heap counts are still useful and agree in
magnitude.

Corpus: inline scripts from `fixtures/acid3.html`, `wikipedia-{portal,
article,search,desktop}.html` plus a generated 120-function script. 21
sources, 19 compile (2 unsupported-syntax failures in the existing compiler),
224,750 source bytes, 367 functions, 37,965 instructions, 55,244 flat code
elements, 5,314 constants (4,945 strings, 69,517 string bytes).

| metric | Lua 5.5 64-bit | Lua 5.5 `LUA_32BITS` |
|---|---:|---:|
| packed bytes | 150,032 | 149,997 |
| bytes / instruction | 3.95 | 3.95 |
| bytes / source byte | 0.668 | 0.667 |
| table heap delta (`collectgarbage`) | 1,217,918 B | 1,208,953 B |
| encode time (all) | 97.66 ms | 64.63 ms |
| decode time (all) | 86.17 ms | 83.12 ms |
| compile source time (all) | 223.89 ms | 148.90 ms |
| metadata-only parse (fib script) | 55.05 us | 49.47 us |
| lossless round-trip | 19/19 | 19/19 |

Host-stub harness `lua_gc` (Lua 5.4, exact heap accounting):

| held representation | heap delta |
|---|---:|
| compiled table chunks | 1,851,705 B |
| packed bytecode strings only (150,032 bytes payload) | 167,730 B |
| both | 2,035,163 B |
| packed / table | **9.06%** (~91% less) |

Decode cost per byte on this host is roughly 1.2–1.8x cheaper than source
compilation for the same corpus (150 KB packed in ~86 ms vs 225 KB source in
~224 ms lua55; ~83 ms vs ~149 ms lua32 in the final run); source recompilation on the device is
much slower (`docs/PERFORMANCE.md` measured ~72 us/source byte), but device
bytecode decode was not measured here.

Execution (10 interleaved runs per program; values are sums of 10 runs):

| program | steps | table VM | decoded table | direct packed `ByteVM` | `ByteVM` / table |
|---|---:|---:|---:|---:|---:|
| arith loop lua55 | 116,015 | 613.7 ms | 608.7 ms | 1,231.7 ms | 2.01x slower |
| fib14 lua55 | 15,243 | 153.5 ms | 150.9 ms | 196.3 ms | 1.28x slower |
| call loop lua55 | 87,018 | 671.6 ms | 666.6 ms | 987.1 ms | 1.47x slower |
| arith loop lua32 | 116,015 | 530.9 ms | 529.3 ms | 1,081.3 ms | 2.04x slower |
| fib14 lua32 | 15,243 | 139.6 ms | 137.2 ms | 182.2 ms | 1.31x slower |
| call loop lua32 | 87,018 | 639.4 ms | 657.7 ms | 962.8 ms | 1.51x slower |

Execution from a decoded table matches the existing table VM within noise
(~1.0x); the direct packed interpreter is 1.3–2.0x slower on this host. That
matches the intuition that byte-level fetch/operand decoding in Lua costs more
than array indexing, so packed IR should be the storage/transfer format, not
the hot dispatch format in Lua.

Streaming/resume tests cover: chunked decode with bounded 256-byte reads;
resuming `ByteVM.step` in 13-step slices with the same result as one run;
truncated/trailing/bad-magic/unknown-opcode rejection; chunk-read failure
rejection. Tests pass on Lua 5.4 (lupa), Lua 5.5 and `LUA_32BITS`.

## QEMU storage hierarchy probe

Ran in x4pro-emu with XTOS Licorice 26121904, network-patched flash
`/tmp/opencode/flash-net.bin`, unique instance name `arena-store-probe`,
workdir `/tmp/opencode/bytecode-arena-qemu`, `--icount shift=2,sleep=off
--fast-epd`. Process stopped and instance directory removed afterward. All
numbers are **guest ms** (instruction-scaled), not device wall-clock time.
The probe wrote `probe.log`; raw log is reproducible with
`tools/probe_storage.py` and `tools/probe_storage_app.lua`.

### `ctx.files` chunk sizes (512 KiB = 524,288 bytes per row)

| operation | 4 KB | 8 KB | 16 KB | 32 KB | 64 KB |
|---|---:|---:|---:|---:|---:|
| write (replace, total ms / calls) | 269 / 128 | 162 / 64 | 106 / 32 | 78 / 16 | 64 / 8 |
| read at offset 0 (total ms / calls) | 182 / 128 | 116 / 64 | 83 / 32 | 63 / 16 | 55 / 8 |
| sequential stream read (total ms / calls) | 187 / 128 | 119 / 64 | 82 / 32 | 65 / 16 | 53 / 8 |
| append (total ms / calls) | 217 / 128 | 131 / 64 | 90 / 32 | 69 / 16 | 59 / 8 |

Also measured: write 128 KB = 55 ms / 4 calls; write 256 KB = 54 ms / 2
calls. Read/write throughput at 64 KB is ~8–10 MB/s guest; at 4 KB it is
~2–3 MB/s guest with ~1.4–2.1 ms per call. Append of 512 KB at 64 KB is 59 ms vs 64 ms for
rewriting 512 KB with 8 x 64 KB writes; at smaller sizes the append advantage
is larger (the 4 KB append row is 217 ms vs 269 ms for replace). Rewriting a growing file in 8
32 KB steps wrote 1,179,648 bytes in 129 ms vs 524,288 appended bytes at 32 KB
in 69 ms (2.25x write amplification, 1.87x time). Removing a 128 KB file took
1 ms.

### Package DATA vs SD

512 KiB total per row, whole-file `ctx.package:read`:

| requested package file | actual size | calls | total ms |
|---|---:|---:|---:|
| `p4k.txt` | 4,096 B | 128 | 128 |
| `p16k.txt` | 16,384 B | 32 | 72 |
| `p64k.txt` | 65,536 B | 8 | 53 |
| `p128k.txt` | 131,072 B | 4 | 53 |

Package DATA has no 64 KB chunk penalty and is ~1.4x faster than SD at 4 KB
(1.0 ms vs 1.4 ms per call), but at 64–128 KB it converges to the same
~9.7 MB/s guest throughput as the 64 KB SD stream. Keep immutable package data
in DATA; keep mutable checkpoints/bytecode caches in the SD arena.

### Native helper timings (guest ms)

| helper | workload | total | per call |
|---|---:|---:|---:|
| `ctx.hash:sha256` | 65,536 B x 8 | 5 ms | 0.63 ms (~105 MB/s) |
| `ctx.hash:crc32` | 65,536 B x 8 | 22 ms | 2.75 ms (~24 MB/s) |
| `ctx.base64:encode` | 65,536 B -> 87,384 B x 8 | 35 ms | 4.38 ms (~15 MB/s input) |
| `ctx.base64:decode` | 87,384 B -> 65,536 B x 8 | 89 ms | 11.13 ms (~5.9 MB/s output) |
| `ctx.zlib:decompress` | 277 B -> 74,000 B x 8 | 52 ms | 6.5 ms |

`ctx.gc:count()` went from 42,004 before to 516,454 after the probe (opaque
counter; not a reliable byte count, as documented in `HOST.md`).

### File-operation budget per page / bytecode stream

Using measured 64 KB stream rate (~9.7 MB/s guest; 32 KB ~7.9 MB/s; 16 KB
~6.2 MB/s; 4 KB ~2.8 MB/s):

- 420 KB Wikipedia page: `ceil(430080/65536)=7` reads (~45 ms), 32 KB = 14
  reads (~55 ms), 16 KB = 27 reads (~70 ms), 8 KB = 53 reads, 4 KB = 105 reads
  (~155 ms).
- 150 KB packed bytecode: 3 reads (~16 ms) at 64 KB, 5 at 32 KB (~20 ms), 10
  at 16 KB (~25 ms), 38 at 4 KB (~55 ms). If packaged as base64 DATA text
  (~200 KB): one package read (~20 ms at the 128 KB call rate), ~25 ms native
  base64 decode, ~1.5 ms native sha256 verification, plus Lua decode to tables
  (host decode was 49–86 ms; device decode not measured).
- 300 KB layout checkpoint: 5 chunk files at 64 KB (~35–40 ms to write/read
  sequentially, one initial write plus 4 appends if built in memory, or 5
  writes if replacing a checkpoint). A 4 KB record-per-line append design
  would pay ~1.4–1.7 ms per call and should be buffered to 64 KB chunks.

## Platform seam and native C helpers

`src/platform.lua` directly wraps only the verified 26121904 helpers:
`ctx.json decode/encode`, `ctx.base64/hex/url`, `ctx.zlib:decompress`,
`ctx.hash:sha256/crc32`, `ctx.gc`, `ctx.budget`, `ctx.perf`, `ctx.package:read`,
and `ctx.files` with the 64 KB read / 256 KB write caps and `pcall` guards.
There is deliberately **no** `ctx.data` fallback, no `longtask`/`watchdog`
shim, and no per-instance capability table. Runtime fallbacks are kept:
`Platform:checksum` falls back to pure-Lua CRC32 if `ctx.hash:crc32` errors;
`BytecodeStore` omits a SHA-256 digest if the hash call fails and falls back to
pure-Lua base64 if the native codec call fails; `BytecodeStore.open` rejects a
digest it cannot verify; arena/chunk methods return errors on host I/O failure
and the app path can degrade/skip the cache.

Measured benefit of dropping legacy/compat branches (comparison against a
6,005 B feature-detected seam in `/tmp`; current seam is 4,616 B source,
197 lines):

| metric | current-firmware seam | legacy feature-detected seam |
|---|---:|---:|
| stripped Lua 5.5 / lua32 bytecode | **3,844 B** | 5,054 B (-23.9% current) |
| 20k `Platform.new` calls | **5.07 ms** | 99.36 ms (~19.6x slower) |
| 20k `package_read` calls | **11.35 ms** | 15.69 ms (~1.38x slower) |
| 20k `json_decode` calls | **13.50 ms** | 15.14 ms (~1.12x slower) |

The seam's `files_read`/`files_write`/`checksum`/`sha256` paths are tested for
host errors and bounds; `BytecodeStore` tests verify native base64/sha256 are
used when present, checksum mismatches are rejected, and pure-Lua base64 works
as a runtime fallback. `Arena` tests verify 64 KB chunk enforcement, stable
handles across reopen/compaction, tombstones, truncate boundary checks,
compaction temp-file cleanup and file-capacity rejection; bytecode stored,
compacted and loaded through the arena round-trips.

### What could move to C vs what cannot

- Already C host helpers: file I/O (`ctx.files`), package DATA reads, hashes,
  base64/hex/url, zlib inflate, JSON, crypto, image decode/transform, font
  metrics, drawing/layers, GC/budget/perf.
- Keep in Lua: JS lexer/compiler and VM hot loop (current table VM), bytecode
  encode/decode orchestration, arena record index/compaction logic, app MVVM
  and streaming pipeline. On-device bytecode/IR decode is a Lua loop over a
  compact string; the host does not expose a native bytecode decoder.
- Impossible without firmware changes: a C VM/interpreter, our own
  `malloc`/`free` replacing the Lua allocator, or loading a custom binary
  compiler output as native code. Verified in prior firmware probes: entry and
  `require` loaders reject binary Lua chunks (`mode is 't'`), package code is
  source-only, there is no `load`/`loadstring`/`ffi`/`dlopen`/Wasm, and
  `ctx.nn` is a fixed-function inference API, not general compute. Our
  "own heap" therefore has to be a storage arena over `ctx.files` plus Lua
  tables/strings for the live working set.
- A build-time compiler from a small declarative UI/IR DSL to Lua or packed
  DATA is worth it only for static app data: it can avoid runtime parsing and
  shrink DATA/code, and our `IBS1`/base64/sha256 path proves DATA -> native
  decode -> IR works. It is not a route to faster web JS (page scripts arrive
  at runtime), and a C compiler/libc is not justified: there is no native
  execution target, the code section is source-only and streamed per file, and
  the 1 MB heap is far below a libc runtime. If a build-time packer is added,
  limit it to static rule tables, locale/icon assets and maybe precompiled JS
  caches for repeated scripts.

## App integration follow-up

The packed `IBC1` codec now backs a bounded persistent compiled-script cache in
`src/js/bytecode_cache.lua` (lazy `build/lazy_bytecode.lua`): entries are keyed
by content hash with the native `ctx.hash:sha256` helper and a CRC32/Adler32
runtime fallback, carry the `IJC1` format/version marker and payload checksum,
persist under `ctx.files` (`jscache.idx` + `jsc_*.bin`), and are capped at 8
entries / 512 KB total / 256 KB each with LRU eviction. Hits decode packed
bytecode into the existing flat-table VM chunk instead of recompiling source;
corrupt/mismatched entries and indexes are removed and fall back to source
compilation. The cache uses `ctx.files` directly rather than the standalone
`Arena`/`Platform` modules, keeping the lazy script path smaller.

External scripts/modules compile from their saved temp file through a bounded
64 KB window lexer (`Lexer.from_reader` / `VM.compile_stream`) and a chunked
content hash. External windows-1252/iso-8859-1 and UTF-8-with-BOM sources are
stream-transcoded in 32 KB/64 KB chunks to a second temp file before hashing,
so charset decoding no longer materializes the whole source string. Inline
script text and data-URI scripts are spilled to bounded temp files, have their
DOM/decoded text released, and compile from the streamed file path as well;
temp files are cleaned on success/failure/cancel. The lexer scans template
chunks in runs instead of per-character string tables, and compiler functions
append hoisted prologues in place and reuse their function table as the final
chunk. Cache index entries can carry hashed URL + HTTP ETag/Last-Modified +
raw-size metadata so validator-backed cache hits skip reading/hashing the
external temp file. Remaining limits are that inline/data-URI text still uses a
whole string before spilling, the compiler still materializes identifier/string
token values and the flat-table chunk required by the hot VM, and cache hits
without an HTTP validator still scan/hash the source temp. Host-stub/package
tests cover the streaming charset paths, validator metadata, cache
hit/persistence, corruption fallback, caps and streaming boundaries; device
cache timing remains unverified.

## Caveats and unverified items

- QEMU numbers are guest `icount` milliseconds from the emulator, not
  wall-clock SD card measurements on hardware; device timing remains
  unverified. The probe was not run against a real reader.
- The storage probe measures `ctx.files` primitives directly; `Arena` on the
  real device/QEMU (compaction, truncate, reopen scan) was exercised only by
  unit tests with fake files enforcing the host 64 KB/256 KB caps.
- Bytecode decode/compile/execution on the device and inside the actual host
  harness's sandboxed UI app was not measured. Host harness heap used Lua 5.4
  via lupa (`host.lua_gc`); standalone Lua 5.5/32 timing is on the shared
  development host and noisy. Real device `ctx.gc:count()` undercounts held
  strings in ways that make Lua string heap measurement unreliable.
- `Platform` assumes the current firmware's verified helpers exist. If a
  helper is missing or throws at runtime it degrades/returns an error; it does
  not provide older-firmware compatibility by design.
- Side finding while building the host benchmark: the existing JS compiler's
  root function-hoisting prologue shifts code but does not adjust directly
  emitted `for`-loop jump operands (e.g. a function declaration followed by a
  `for` loop in the same script mis-executes in the current VM). It is out of
  scope for this experiment and was not changed here; the benchmark's call
  loop uses a function expression to avoid it. Worth a separate regression
  test/fix.

## Tests and commands

- `tools/bench_bytecode.lua` — run with `tools/bin/lua5.5` and `tools/bin/lua32`.
- `tools/bench_bytecode_host.py` — host-stub harness `lua_gc` heap probe.
- `tools/probe_storage.py` + `tools/probe_storage_app.lua` — QEMU storage/native
  probe (unique name `arena-store-probe`, cleaned up).
- New tests: `tests/test_bytecode.lua` (2,518 checks), `tests/test_arena.lua`
  (63 checks), `tests/test_platform.lua` (61 checks).
- `make check` passed: StyLua, Selene (0 errors/warnings), unit tests on Lua
  5.4/lua55/lua32 (15,284 passed, 0 failed), UI suite (103 tests, OK).
