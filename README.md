# zstd.st

[zstd](https://facebook.github.io/zstd) 1.6.0 for Pharo 12, 13, 14 and 15 (64-bit), run in C by the `ZstdPlugin` of the VM ([massimo-nocentini/pharo-vm](https://github.com/massimo-nocentini/pharo-vm), `plugins/ZstdPlugin`, `plugins/AsyncJobsPlugin`). A large input is compressed or decompressed by jobs on the VM's pool of threads while the image keeps running.

The plugin contains zstd itself (compression, decompression and zstd's own worker threads natively; compression and decompression without workers on WebAssembly). There is no FFI and no zstd in Smalltalk: without the plugin every entry signals `ZstdUnavailable`. Pharo's `GZipWriteStream` and `GZipReadStream` are left alone.

## Requirements

- Pharo 12, 13, 14 or 15, 64-bit;
- a VM with the `ZstdPlugin` whose `primitiveStreamTake` takes a count and the `AsyncJobsPlugin`: the VMs of massimo-nocentini/pharo-vm's `pharo-12` since its Phase 2 (`pharo-12-zstd` 93cfc5394 and later), natively and on WebAssembly;
- the group `Async` of [vm-plugins-primitives.st](https://github.com/massimo-nocentini/vm-plugins-primitives.st) (the packages `VM-Plugins-Services` and `AsyncJobs`: the image's half of the asynchronous jobs), which the baseline loads.

## Loading

```smalltalk
Metacello new
	baseline: 'Zstd';
	repository: 'github://massimo-nocentini/zstd.st:master/src';
	load.
```

or `repository: 'tonel:///path/to/zstd.st/src'` for a local clone; to take vm-plugins-primitives.st from a local clone too, load its group `Async` from there and lock it first:

```smalltalk
Metacello new baseline: 'VMPluginsPrimitives'; repository: 'tonel:///path/to/vm-plugins-primitives.st/src'; load: #( 'Async' ).
Metacello new baseline: 'VMPluginsPrimitives'; repository: 'tonel:///path/to/vm-plugins-primitives.st/src'; lock.
```

The groups are `Core` (the package `Zstd`), `Tests` (`Zstd-Tests`), `Benchmarks` (`Zstd-Benchmarks`, not loaded by default) and `default` (`Core` and `Tests`).

## Compressing and decompressing

```smalltalk
compressed := Zstd compress: bytes.                         "level 3, zstd's default"
compressed := Zstd compress: bytes level: 19.
compressed := Zstd compress: bytes level: 3 workers: 4.     "zstd's own threads too"
bytes := Zstd decompress: compressed maxSize: 100 * 1024 * 1024.
bytes zstdCompressed. bytes zstdCompressedLevel: 9. compressed zstdDecompressedMaxSize: 1 << 30.
```

- `compress:...` makes one zstd frame with the input's size and a checksum. Its argument is a ByteArray or a ByteString (a ByteSymbol or an instance of a subclass of ByteArray is copied first). Levels go from `Zstd minLevel` to `Zstd maxLevel` (22).
- `decompress:maxSize:` decompresses every frame of its input, one after the other. The cap is mandatory: a few kilobytes may expand to gigabytes, and beyond the cap `ZstdLimitExceeded` is signalled after at most one byte more of work.
- An input of at most 256 KiB is compressed by one synchronous call of the plugin. A decompression is synchronous too when its input is at most 256 KiB and its frames declare at most 1 MiB.
- Anything larger is cut into chunks of 1 MiB, each worked on by one job of a zstd stream (three submitted ahead). Natively these jobs run on the VM's pool of threads: **the caller waits, the image does not**. Other processes, the UI among them, run meanwhile.
- The output of the jobs stays in C memory until the end, then it is answered as one ByteArray. That ByteArray is allocated once and filled 256 KiB at a time, so that no single call holds the VM thread long. Past 64 MiB of output, the output is moved into the image as it comes, so that the plugin's budget of held memory (2 GiB natively, 256 MiB on WebAssembly) is not reached.
- `workers:` (0 by default, at most `Zstd maxWorkers`: min(4, CPUs) natively, 0 on WebAssembly) lets zstd compress with that many threads of its own. The frames differ from those made without workers; both decompress to the same bytes.

### Jobs the caller holds

```smalltalk
job := Zstd compressAsync: bytes level: 3.
job whenDone: [ :finished | finished result ... ].     "or: job wait"
job := Zstd decompressAsync: compressed maxSize: 1 << 30.
```

Each of these answers an `AsyncJob` (package `AsyncJobs`) whose result is the ByteArray. The whole input is copied into C memory at once, and the whole output stays there until the result is collected: unlike the synchronous forms, nothing is moved into the image past 64 MiB, so the output of an async form counts in full in the plugin's budget of held C memory (2 GiB natively, 256 MiB on WebAssembly, `Zstd info at: #budget`, shared by every stream): a `decompressAsync:maxSize:` whose output passes what is left of it fails with -2002 (the budget), whatever its `maxSize`. Use `decompress:maxSize:` or a `ZstdReadStream` for outputs that large. A failure is an `AsyncJobFailed` whose `code` is the plugin's; a stream broken by an earlier failure reports -2005 with the first failure in its text. The stream is freed when the result is collected or the job fails. When the job is dropped without its result, the stream is freed once the image collects the job (`ZstdStreamFinalizer`).

### Streams

```smalltalk
(ZstdWriteStream on: aBinaryWriteStream)
	level: 3; workers: 0; checksum: true; pledgedSize: -1;
	nextPutAll: bytes;
	close.
(ZstdReadStream on: aBinaryReadStream maxSize: 1 << 30) upToEnd.
```

- `ZstdWriteStream` gathers its input into chunks of 1 MiB, each compressed by a job, with at most two in flight. The output of a job is written to the target by the writing process when the job ends. `close` ends the frame, writes the rest and frees the stream; the target is not closed. A failure before the stream started (an invalid level or worker count) leaves the writer open, so its settings can be corrected; a failure after closes it.
- `ZstdReadStream` reads its source 1 MiB at a time, each chunk decompressed by a job, with at most two in flight. It takes the output 256 KiB at a time into one buffer of its own. It understands `next`, `next:` (a count above 4 MiB is read in pieces: a huge count on a short stream allocates what the frames hold), `readInto:startingAt:count:` (into a ByteArray the reader owns: nothing is allocated), `skip:`, `upToEnd`, `atEnd` and `close`, and `windowLogMax:` (10 .. 27) caps the window that a frame may ask for. An input that ends inside a frame signals the `ZstdError` -2004. Once read to its end, a reader answers the end in any later session of the image too.
- For outputs of tens of megabytes, `readInto:startingAt:count:` keeps the image the most responsive. A one-shot answer (`decompress:maxSize:`, `upToEnd`) is one ByteArray of the whole size, and allocating it holds the VM thread (9-23 ms for 47 MB here) and can start a collection of old space.

### The budget of held C memory

Everything the plugin holds in C (inputs not yet worked on, outputs not yet taken, zstd's contexts) counts against one budget shared by every stream: 2 GiB natively, 256 MiB on WebAssembly (`Zstd info at: #budget`, `#heldBytes`). A submit or a step beyond it fails with -2002. A compressor with `workers:` reserves zstd's estimate of its context, once per worker and once for itself, for the pledged size when it is known.

That estimate is short of what zstd's multithreaded compressor really holds at the low levels: at level 3 with 1 to 4 workers a compressor holds 43-98 MB while 7-18 MB are counted (zstd 1.6.0 has no estimate for it). So with `workers:` the plugin can hold more C memory than `#heldBytes` says; size compressions with workers that run at once by the real figures. This is documented and left for later (decision D6 of pharo-vm's Phase 2); WebAssembly has no workers.

## Lifecycle

- The forms that wait for their jobs (`compress:...` and `decompress:maxSize:` above the synchronous sizes, `ZstdWriteStream>>#close`, the reads of `ZstdReadStream`) clean up when their caller unwinds or is terminated: they cancel and discard their jobs and free their stream, so they leave no job behind. The jobs of the `...Async:` forms belong to whoever holds them.
- A stream belongs to the session it was opened in. After a restart of the image it signals `ZstdStale`; open it again. A synchronous `compress:...` or `decompress:maxSize:` that was waiting for its jobs when the image was saved signals `ZstdStale` too when the image starts again. The `AsyncJob` of the `...Async:` forms belongs to its caller and signals AsyncJobs' `AsyncJobStale` then, as it signals `AsyncJobFailed` for its other failures.
- A process forked to compress or decompress, which nothing else references, is not collected while it waits for its jobs: AsyncJobs holds a job while a process waits for it (vm-plugins-primitives.st phase2 4b4ede2 or later).
- `AsyncJobs threads: 0` (slice mode) runs the jobs on the VM thread, 20 ms at a time, in a process at `Processor userBackgroundPriority`. The results are the same; the image then does the work in its own time.

## Errors

`ZstdError` is the root. Its `code` is the plugin's negative code when the error comes from zstd or from the data: -1001 .. -1999 are zstd's (-1000 minus its `ZSTD_ErrorCode`: -1020 corrupted data, -1022 a wrong checksum, ...), and -2001 .. are the plugin's (-2001 an output above the cap, -2002 the budget of held C memory, -2003 no C memory, -2004 an input that ends inside a frame, -2005 a stream broken by an earlier failure). `messageText` is the plugin's name of the code (`Zstd errorTextFor:`). The code is nil for an error of the image's side, such as a bad argument. The subclasses are `ZstdLimitExceeded` (-2001), `ZstdUnavailable` (no plugin) and `ZstdStale` (an earlier session), so `on: ZstdError` catches every error of the synchronous forms and of the streams, including a job cancelled under them (the `ZstdPlugin` unloaded while they wait) and a submit past the plugin's budget of held C memory (which counts zstd's contexts too). A failure of a job the caller holds is an `AsyncJobFailed` with the same codes (and `AsyncJobStale` after a restart).

## WebAssembly

The plugin is built into the WebAssembly VMs, without zstd's workers (`Zstd maxWorkers` is 0, and `workers:` is clamped). The VM runs the steps of the jobs between its slices, so the image keeps running there too. A wait inside an FFI callback signals `VMWaitInCallback`, because no step runs until the callback returns.

## Tests

`Zstd-Tests`: 33 tests in `ZstdTest`. They cover the round trips at levels 1, 3, 9 and 19 with 0 and 4 workers, below and above 256 KiB, on the pool and in slice mode; ByteStrings, empty inputs and several frames; the caps (synchronous, by the jobs, a 64 MiB bomb, the streams); corrupt and truncated inputs; the async forms and their failures; the streams; terminated callers that leave no job queued or running and no stream open; a forked caller that survives full garbage collections while it waits; jobs made stale by a simulated restart (`AsyncJobs startUp: true`), which signal `ZstdStale`, and a read stream's end after a restart; the plugin unloaded while a job runs or a read stream is open; a submit with bad arguments, refused without waiting for the stream's jobs; a refusal by the budget with its code (-2002) when zstd's workers are asked for; and the unavailable plugin.

- With the plugin 32 pass and `testUnavailableWithoutPlugin` skips, on Pharo 12, 13, 14 and 15 (about 12 s); on a VM with one CPU (`Zstd maxWorkers` 1) `testBudgetRefusesWorkersWithItsCode` skips too (31 pass). Measured on 2026-12-07 on the integrated Phase 2 VM of pharo-vm: on one CPU with Pharo 12, 13, 14 and 15, on four CPUs with Pharo 15.
- `scripts/restart.st`, run twice on a copy of an image with Zstd, checks a real save and restart while jobs run: the waiting synchronous calls, the streams and the `AsyncJob` (see its header).
- Without it 2 run (`testUnavailable` hides the plugin, `testUnavailableWithoutPlugin` needs a VM without it) and the others skip themselves.
- In pharo-vm, `plugins/ZstdPlugin/tests/run-st-tests.sh <vm-dir> <image>` loads the packages and runs them (`ZSTD_EXPECT_PLUGIN=no` for a VM without the plugin).

## Benchmarks

`ZstdBenchmark` (package `Zstd-Benchmarks`) holds the measurements of the gate G-A of the asynchronous jobs, and `scripts/gate-ga.st` runs them on the 46.8 MB `.sources` of Pharo 15 (see its header). It measures a 1 ms ticker during a compression, a CPU-bound loop beside it, the round trips of the jobs, the calls that hold the VM thread, the decompressions, 4 workers, and `GZipWriteStream`. The full table is in pharo-vm's `plugins/ZstdPlugin/README.md`.

On 2026-12-06 the native VM of pharo-vm pharo-12-zstd ran them on Pharo 15, Linux x86_64 (Xeon Gold 6238R, 5 idle cores of one NUMA node, three runs each):

- Level 3 of the 46.8 MB takes 189-191 ms by the jobs; the plugin's zstd alone in C takes 171-192 ms. It leaves a 1 ms ticker one priority above the caller at 95-100 % of its idle rate, against 17-23 % with `AsyncJobs threads: 0`.
- A 200 ms Smalltalk loop beside it is 1.04-1.05x slower, and the compression is not slower. With `threads: 0` the compression takes twice as long.
- The VM thread works 19.5-21 ms in all (no call longer than 1.5 ms).
- With 4 workers it takes 74-80 ms, the ticker at 91-96 %.
- Decompressing it: 92-99 ms one-shot (ticker 84-87 %), 92-99 ms with `upToEnd` (87-91 %), 53-54 ms read 1 MiB at a time with `readInto:startingAt:count:` (97-100 %).
- `GZipWriteStream` takes 19.8 s on Pharo 15 and 1.9 s on Pharo 12 through the native ZipPlugin.

The gate passed M1, M2, M3's compression time and round trip, M4 and M6, and missed two measures, which the user accepted on 2026-12-06:

- **M3 pipelined: 5.6-7.4 µs per job against at most 3 µs** with 10,000 jobs in flight. The submit primitive takes 2.4-3.3 µs, and the image's `AsyncJobs` about 3 µs more (the `AsyncJob`, its registration, its delivery): 0.15 % of a zstd job of 1 MiB.
- **M5: a one-shot decompression of the 47 MB answer keeps the ticker at 84-91 % after M1-M4, and at 40-43 % cold** (against at least 90 %): allocating the answer grows old space and runs a global GC on the VM thread, and under the VM's GC policy (pharo-vm `docs/GC.md`) a global GC gives that space back, so every one-shot call after one is cold. Reading the stream with `readInto:startingAt:count:` into one buffer keeps the ticker at 97-100 %: do so for outputs of tens of megabytes.

## Licence

MIT (`LICENSE`). zstd itself (BSD-3-Clause, the BSD option of its dual licence) lives in the VM.
