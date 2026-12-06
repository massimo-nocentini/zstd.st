"gate-ga.st - the measurements of gate G-A (pharo-vm plugins/ZstdPlugin/README.md, the Phase 2 specification 3.7)
on an image with Zstd and Zstd-Benchmarks loaded (ZSTD_GROUPS='Core Tests Benchmarks' of
plugins/ZstdPlugin/tests/run-st-tests.sh leaves one), with the 46.8 MB .sources of Pharo 15:

	ZSTD_GATE_SOURCES=<file> ZSTD_GATE_MODE=threads|slices ZSTD_GATE_PARTS='M1 M2 M3 M4 M5 M6' \
	taskset -c <cores> pharo --headless Zstd.image --no-default-preferences st gate-ga.st

ZSTD_GATE_MODE threads (the pool, min(4, CPUs) threads) or slices (AsyncJobs threads: 0, the image's
stepper runs the steps on the VM thread); ZSTD_GATE_RUNS (3) runs of each; ZSTD_GATE_PARTS among
IDLE (always), M1 (ticker during a level-3 compression), M2 (a CPU-bound loop of about 200 ms solo
during the compression, which runs one priority above), M3 (the compression alone, and the round
trips of jobs), M4 (the calls that hold the VM thread), M5 (decompression, one-shot, ZstdReadStream upToEnd and
ZstdReadStream readInto:startingAt:count: 1 MiB at a time into one buffer, with the ticker), M6 (level 3 with 4 zstd workers, with the ticker), M7 (GZipWriteStream). Every
result is a line 'RESULT <part> <mode> <name> <values...>'. Ends with Smalltalk quitPrimitive (never
saves).

M5 depends on what ran before it in the image: its first one-shot decompression allocates the 47 MB
answer in an old space that has not held one yet, which grows old space and runs a global GC on the
VM thread (about 100 ms), and holds the ticker far lower than the runs after it (41-43 % against
84-91 % on pharo-12-zstd 681ca0d55); after M1-M4 old space has grown already and the first run looks
like the others.  So run M5 alone too (ZSTD_GATE_PARTS=M5), in a fresh launch, for its cold first
run: each part prints its runs in order, the first one first."

| environment out lineEnd sources mode runs parts result report idle iterations compressed say |
environment := OSEnvironment current.
out := Stdio stdout.
lineEnd := OSPlatform current lineEnding.
say := [ :string | out nextPutAll: string; nextPutAll: lineEnd; flush ].
report := [ :part :name :values |
	out nextPutAll: 'RESULT '; nextPutAll: part; nextPutAll: ' '; nextPutAll: mode; nextPutAll: ' '; nextPutAll: name.
	values do: [ :each | out nextPutAll: ' '; nextPutAll: (each isFloat ifTrue: [ (each roundTo: 0.01) printString ] ifFalse: [ each printString ]) ].
	out nextPutAll: lineEnd; flush ].
[
sources := (environment at: 'ZSTD_GATE_SOURCES') asFileReference binaryReadStreamDo: [ :stream | stream upToEnd ].
mode := environment at: 'ZSTD_GATE_MODE' ifAbsent: [ 'threads' ].
runs := (environment at: 'ZSTD_GATE_RUNS' ifAbsent: [ '3' ]) asInteger.
parts := (environment at: 'ZSTD_GATE_PARTS' ifAbsent: [ 'M1 M2 M3 M4 M5 M6' ]) substrings: ' '.
say value: 'gate-ga: ' , SystemVersion current printString , ', ' , sources size printString , ' bytes, mode ' , mode , ', runs ' , runs printString.
mode = 'slices'
	ifTrue: [ AsyncJobs threads: 0 ]
	ifFalse: [ AsyncJobs threads: nil ].
say value: 'gate-ga: AsyncJobs ' , (AsyncJobs info at: #mode) printString , ' threads ' , AsyncJobs threads printString , ', Zstd maxWorkers ' , Zstd maxWorkers printString.
"warm up: the code, the pool, zstd's contexts, old space"
compressed := Zstd compress: sources level: 3.
(Zstd decompress: compressed maxSize: sources size) = sources ifFalse: [ say value: 'gate-ga: ROUND TRIP FAILED'. Smalltalk exitFailure ].
Smalltalk garbageCollect.

idle := (1 to: runs) collect: [ :i | (ZstdBenchmark idleTicks: 400) at: #ticksPer400ms ].
report value: 'IDLE' value: 'ticksPer400ms' value: idle.

(parts includes: 'M1') ifTrue: [
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark compressWithTicker: sources level: 3 workers: 0 ].
	report value: 'M1' value: 'ms' value: (result collect: [ :each | each at: #ms ]).
	report value: 'M1' value: 'ticksPer400ms' value: (result collect: [ :each | each at: #ticksPer400ms ]).
	report value: 'M1' value: 'outputSize' value: { result first at: #outputSize } ].

(parts includes: 'M2') ifTrue: [
	iterations := ZstdBenchmark busyIterationsFor: 200.
	report value: 'M2' value: 'loopSoloMs' value: ((1 to: runs) collect: [ :i |
		| t | Smalltalk garbageCollect. t := Time microsecondClockValue. ZstdBenchmark busyLoop: iterations. Time microsecondClockValue - t / 1000.0 ]).
	report value: 'M2' value: 'compressSoloMs' value: ((1 to: runs) collect: [ :i |
		| t | Smalltalk garbageCollect. t := Time microsecondClockValue. Zstd compress: sources level: 3. Time microsecondClockValue - t / 1000.0 ]).
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark concurrent: sources level: 3 workers: 0 iterations: iterations ].
	report value: 'M2' value: 'loopConcurrentMs' value: (result collect: [ :each | each at: #loopMs ]).
	report value: 'M2' value: 'compressConcurrentMs' value: (result collect: [ :each | each at: #compressMs ]) ].

(parts includes: 'M3') ifTrue: [
	report value: 'M3' value: 'compressMs' value: ((1 to: runs) collect: [ :i |
		| t | Smalltalk garbageCollect. t := Time microsecondClockValue. Zstd compress: sources level: 3. Time microsecondClockValue - t / 1000.0 ]).
	report value: 'M3' value: 'probeRoundTripMedianUs' value: ((1 to: runs) collect: [ :i | ZstdBenchmark probeRoundTrip: 2000 ]).
	report value: 'M3' value: 'probePipelinedUsPerJob' value: ((1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark probePipelined: 10000 ]).
	report value: 'M3' value: 'zstdRoundTripMedianUs' value: ((1 to: runs) collect: [ :i | ZstdBenchmark zstdRoundTrip: 2000 ]).
	report value: 'M3' value: 'zstdPipelinedUsPerJob' value: ((1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark zstdPipelined: 10000 ]) ].

(parts includes: 'M4') ifTrue: [
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark pausesOf: [ Zstd compress: sources level: 3 ] ].
	#( #pauses #pauseSumMicroseconds #longestPauseMicroseconds #vmThreadMicroseconds #wallMicroseconds ) do: [ :key |
		report value: 'M4' value: key value: (result collect: [ :each | each at: key ]) ].
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark pausesOf: [ Zstd decompress: compressed maxSize: sources size ] ].
	#( #pauses #pauseSumMicroseconds #longestPauseMicroseconds #vmThreadMicroseconds #wallMicroseconds ) do: [ :key |
		report value: 'M4' value: 'decompress-' , key value: (result collect: [ :each | each at: key ]) ] ].

(parts includes: 'M5') ifTrue: [
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark decompressWithTicker: compressed maxSize: sources size ].
	report value: 'M5' value: 'oneShotMs' value: (result collect: [ :each | each at: #ms ]).
	report value: 'M5' value: 'oneShotTicksPer400ms' value: (result collect: [ :each | each at: #ticksPer400ms ]).
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark readStreamWithTicker: compressed maxSize: sources size ].
	report value: 'M5' value: 'readStreamMs' value: (result collect: [ :each | each at: #ms ]).
	report value: 'M5' value: 'readStreamTicksPer400ms' value: (result collect: [ :each | each at: #ticksPer400ms ]).
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark readStreamPiecesWithTicker: compressed maxSize: sources size ].
	(result allSatisfy: [ :each | (each at: #outputSize) = sources size ]) ifFalse: [ say value: 'gate-ga: M5 pieces: WRONG SIZE' ].
	report value: 'M5' value: 'readStreamPiecesMs' value: (result collect: [ :each | each at: #ms ]).
	report value: 'M5' value: 'readStreamPiecesTicksPer400ms' value: (result collect: [ :each | each at: #ticksPer400ms ]) ].

(parts includes: 'M6') ifTrue: [
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark compressWithTicker: sources level: 3 workers: 4 ].
	report value: 'M6' value: 'workers4Ms' value: (result collect: [ :each | each at: #ms ]).
	report value: 'M6' value: 'workers4TicksPer400ms' value: (result collect: [ :each | each at: #ticksPer400ms ]).
	report value: 'M6' value: 'workers4OutputSize' value: { result first at: #outputSize } ].

(parts includes: 'M7') ifTrue: [
	say value: 'gate-ga: ZipPlugin loaded: ' , ((Smalltalk vm listLoadedModules anySatisfy: [ :each | each beginsWith: 'ZipPlugin' ]) printString).
	result := (1 to: runs) collect: [ :i | Smalltalk garbageCollect. ZstdBenchmark gzip: sources ].
	say value: 'gate-ga: ZipPlugin loaded after: ' , ((Smalltalk vm listLoadedModules anySatisfy: [ :each | each beginsWith: 'ZipPlugin' ]) printString).
	report value: 'M7' value: 'gzipMs' value: (result collect: [ :each | each at: #ms ]).
	report value: 'M7' value: 'gzipOutputSize' value: { result first at: #outputSize } ].
say value: 'gate-ga: done' ]
	on: Error
	do: [ :error | say value: 'gate-ga: ERROR ' , error description. Smalltalk exitFailure ].
Smalltalk quitPrimitive
